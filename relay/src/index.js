// Crewbase Mobile relay (PRD 7.20).
//
// One Durable Object per paired Mac ("room"). The Mac and each phone open outgoing WebSockets here and
// the room forwards encrypted frames between them. Frames are sealed end to end (X25519 + HKDF +
// ChaCha20-Poly1305); the relay sees room ids, device ids, a hash of each phone's token and ciphertext.
//
// Paths
//   GET /                                   health
//   WS  /v1/rooms/:room/mac                 Authorization: Bearer <mac secret>  (first connect claims the room)
//   WS  /v1/rooms/:room/device/:device      Authorization: Bearer <device token>
//   WS  /v1/rooms/:room/pair/:device?code=  one-time pairing socket while a code is open

const ID = /^[A-Za-z0-9_-]{8,64}$/;
const MAX_FRAME = 1024 * 1024;
const QUEUE_MAX = 200;
const QUEUE_TTL_MS = 10 * 60 * 1000;

export default {
  async fetch(request, env) {
    const url = new URL(request.url);
    if (url.pathname === "/" || url.pathname === "/health") {
      return new Response("Crewbase relay\n", { headers: { "content-type": "text/plain" } });
    }
    const m = url.pathname.match(/^\/v1\/rooms\/([^/]+)\/(mac|device|pair)(?:\/([^/]+))?$/);
    if (!m || !ID.test(m[1]) || (m[2] !== "mac" && !(m[3] && ID.test(m[3])))) {
      return new Response("Not found", { status: 404 });
    }
    if (request.headers.get("Upgrade") !== "websocket") {
      return new Response("Expected a WebSocket", { status: 426 });
    }
    const stub = env.ROOMS.get(env.ROOMS.idFromName(m[1]));
    return stub.fetch(request);
  },
};

async function sha256Hex(text) {
  const digest = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(text));
  return [...new Uint8Array(digest)].map((b) => b.toString(16).padStart(2, "0")).join("");
}

function bearer(request) {
  const header = request.headers.get("Authorization") || "";
  return header.startsWith("Bearer ") ? header.slice(7).trim() : "";
}

function safeEqual(a, b) {
  if (typeof a !== "string" || typeof b !== "string" || a.length !== b.length) return false;
  let diff = 0;
  for (let i = 0; i < a.length; i++) diff |= a.charCodeAt(i) ^ b.charCodeAt(i);
  return diff === 0;
}

function send(ws, obj) {
  try {
    ws.send(JSON.stringify(obj));
    return true;
  } catch {
    return false;
  }
}

export class Room {
  constructor(state, env) {
    this.state = state;
    this.env = env;
    this.storage = state.storage;
  }

  socketsWith(tag) {
    return this.state.getWebSockets(tag);
  }

  role(ws) {
    const tags = this.state.getTags(ws);
    for (const tag of tags) {
      if (tag === "mac") return { kind: "mac" };
      if (tag.startsWith("dev:")) return { kind: "device", device: tag.slice(4) };
      if (tag.startsWith("pair:")) return { kind: "pair", device: tag.slice(5) };
    }
    return { kind: "unknown" };
  }

  accept(tag) {
    const pair = new WebSocketPair();
    const [client, server] = Object.values(pair);
    this.state.acceptWebSocket(server, [tag]);
    return { client, server };
  }

  async fetch(request) {
    const url = new URL(request.url);
    const [, , , , kind, device] = url.pathname.split("/");

    if (kind === "mac") {
      const secret = bearer(request);
      if (secret.length < 32) return new Response("Missing secret", { status: 401 });
      const hash = await sha256Hex(secret);
      const stored = await this.storage.get("macHash");
      if (!stored) await this.storage.put("macHash", hash);
      else if (!safeEqual(stored, hash)) return new Response("Wrong secret", { status: 403 });
      for (const old of this.socketsWith("mac")) old.close(4001, "Replaced");
      const { client, server } = this.accept("mac");
      // Tell the Mac which phones are online right now.
      for (const ws of this.state.getWebSockets()) {
        const r = this.role(ws);
        if (r.kind === "device") {
          send(server, { t: "presence", device: r.device, online: true });
          send(ws, { t: "presence", online: true });
        }
      }
      return new Response(null, { status: 101, webSocket: client });
    }

    if (kind === "device") {
      const record = await this.storage.get("dev:" + device);
      const token = bearer(request);
      if (!record || !token || !safeEqual(record.tokenHash, await sha256Hex(token))) {
        return new Response("Not paired", { status: 403 });
      }
      for (const old of this.socketsWith("dev:" + device)) old.close(4001, "Replaced");
      const { client, server } = this.accept("dev:" + device);
      record.lastSeen = Date.now();
      await this.storage.put("dev:" + device, record);
      for (const mac of this.socketsWith("mac")) send(mac, { t: "presence", device, online: true });
      // Tell the phone whether its Mac is reachable right now.
      send(server, { t: "presence", online: this.socketsWith("mac").length > 0 });
      await this.flushQueue(device, server);
      return new Response(null, { status: 101, webSocket: client });
    }

    if (kind === "pair") {
      const open = await this.storage.get("pair");
      const code = url.searchParams.get("code") || "";
      if (!open || open.exp < Date.now() || !safeEqual(open.codeHash, await sha256Hex(code))) {
        return new Response("Code expired or wrong", { status: 403 });
      }
      if (this.socketsWith("mac").length === 0) return new Response("Mac offline", { status: 409 });
      for (const old of this.socketsWith("pair:" + device)) old.close(4001, "Replaced");
      const { client } = this.accept("pair:" + device);
      return new Response(null, { status: 101, webSocket: client });
    }

    return new Response("Not found", { status: 404 });
  }

  async webSocketMessage(ws, message) {
    if (typeof message !== "string") message = new TextDecoder().decode(message);
    if (message.length > MAX_FRAME) {
      send(ws, { t: "error", message: "Frame too large" });
      return;
    }
    let env;
    try {
      env = JSON.parse(message);
    } catch {
      send(ws, { t: "error", message: "Bad frame" });
      return;
    }
    const role = this.role(ws);
    if (env.t === "ping") {
      send(ws, { t: "pong" });
      return;
    }
    if (role.kind === "mac") return this.fromMac(ws, env);
    if (role.kind === "device") return this.fromDevice(ws, role.device, env);
    if (role.kind === "pair") return this.fromPairing(ws, role.device, env);
  }

  async fromMac(ws, env) {
    const device = typeof env.device === "string" && ID.test(env.device) ? env.device : null;
    switch (env.t) {
      case "msg": {
        if (!device || typeof env.b !== "string") return;
        const sockets = this.socketsWith("dev:" + device);
        if (sockets.length > 0 && send(sockets[0], { t: "msg", b: env.b })) return;
        await this.enqueue(device, env.b);
        return;
      }
      case "pairOpen": {
        if (typeof env.code !== "string" || typeof env.exp !== "number") return;
        await this.storage.put("pair", { codeHash: await sha256Hex(env.code), exp: env.exp });
        return;
      }
      case "allow": {
        if (!device || typeof env.token !== "string") return;
        const previous = (await this.storage.get("dev:" + device)) || {};
        await this.storage.put("dev:" + device, { ...previous, tokenHash: env.token, pairedAt: Date.now() });
        // A code works once.
        await this.storage.delete("pair");
        for (const p of this.socketsWith("pair:" + device)) {
          send(p, { t: "paired" });
          p.close(1000, "Paired");
        }
        return;
      }
      case "denied": {
        if (!device) return;
        for (const p of this.socketsWith("pair:" + device)) {
          send(p, { t: "denied" });
          p.close(1000, "Denied");
        }
        return;
      }
      case "revoke": {
        if (!device) return;
        await this.storage.delete("dev:" + device);
        await this.storage.delete("q:" + device);
        for (const d of this.socketsWith("dev:" + device)) d.close(4003, "Removed");
        return;
      }
      case "push": {
        if (!device) return;
        const record = await this.storage.get("dev:" + device);
        if (record?.apns) {
          this.state.waitUntil?.(this.push(device, record, env).catch((e) => console.log(`apns: failed ${e?.name || "error"}`)));
        }
        return;
      }
    }
  }

  async fromDevice(ws, device, env) {
    switch (env.t) {
      case "msg": {
        if (typeof env.b !== "string") return;
        const macs = this.socketsWith("mac");
        if (macs.length === 0 || !send(macs[0], { t: "msg", device, b: env.b })) {
          send(ws, { t: "error", message: "macOffline" });
        }
        return;
      }
      case "apns": {
        if (typeof env.token !== "string" || !/^[0-9a-f]{32,200}$/i.test(env.token)) return;
        const record = await this.storage.get("dev:" + device);
        if (!record) return;
        record.apns = env.token;
        record.env = env.env === "production" ? "production" : "sandbox";
        await this.storage.put("dev:" + device, record);
        return;
      }
    }
  }

  async fromPairing(ws, device, env) {
    if (env.t !== "pair" || typeof env.pub !== "string" || typeof env.b !== "string") return;
    const macs = this.socketsWith("mac");
    if (macs.length === 0) {
      send(ws, { t: "error", message: "macOffline" });
      return;
    }
    send(macs[0], { t: "pair", device, pub: env.pub, b: env.b });
  }

  async webSocketClose(ws) {
    const role = this.role(ws);
    if (role.kind === "mac") {
      if (this.socketsWith("mac").some((s) => s !== ws)) return;
      for (const s of this.state.getWebSockets()) {
        if (this.role(s).kind === "device") send(s, { t: "presence", online: false });
      }
      return;
    }
    if (role.kind !== "device") return;
    // Another socket for the same device may have replaced this one.
    const others = this.socketsWith("dev:" + role.device).filter((s) => s !== ws);
    if (others.length > 0) return;
    const record = await this.storage.get("dev:" + role.device);
    if (record) {
      record.lastSeen = Date.now();
      await this.storage.put("dev:" + role.device, record);
    }
    for (const mac of this.socketsWith("mac")) send(mac, { t: "presence", device: role.device, online: false });
  }

  async webSocketError(ws) {
    await this.webSocketClose(ws);
  }

  async enqueue(device, b) {
    const record = await this.storage.get("dev:" + device);
    if (!record) return;
    const now = Date.now();
    const queue = ((await this.storage.get("q:" + device)) || []).filter((f) => now - f.at < QUEUE_TTL_MS);
    queue.push({ b, at: now });
    await this.storage.put("q:" + device, queue.slice(-QUEUE_MAX));
  }

  async flushQueue(device, ws) {
    const now = Date.now();
    const queue = ((await this.storage.get("q:" + device)) || []).filter((f) => now - f.at < QUEUE_TTL_MS);
    await this.storage.delete("q:" + device);
    for (const f of queue) send(ws, { t: "msg", b: f.b });
  }

  // APNs: generic text only ("Builder needs your OK"); the Mac never sends message content here.
  // Logs carry only the APNs status and reason (never the token, title or body), for `wrangler tail`.
  async push(device, record, env) {
    const { APNS_KEY_P8, APNS_KEY_ID, APNS_TEAM_ID, APNS_TOPIC } = this.env;
    if (!APNS_KEY_P8 || !APNS_KEY_ID || !APNS_TEAM_ID) {
      console.log("apns: skipped, secrets not set");
      return;
    }
    const jwt = await this.apnsJWT(APNS_KEY_P8, APNS_KEY_ID, APNS_TEAM_ID);
    const title = String(env.title || "Crewbase").slice(0, 120);
    const body = String(env.body || "").slice(0, 200);
    const send = (apnsEnv) =>
      fetch(`https://${apnsEnv === "production" ? "api.push.apple.com" : "api.sandbox.push.apple.com"}/3/device/${record.apns}`, {
        method: "POST",
        headers: {
          authorization: `bearer ${jwt}`,
          "apns-topic": APNS_TOPIC || "app.crewbase.ios",
          "apns-push-type": "alert",
          "content-type": "application/json",
        },
        body: JSON.stringify({ aps: { alert: { title, body }, sound: "default" } }),
      });
    const reason = async (res) => (res.ok ? "" : ((await res.json().catch(() => ({}))).reason || ""));
    let apnsEnv = record.env === "production" ? "production" : "sandbox";
    let res = await send(apnsEnv);
    let why = await reason(res);
    // A token from the other APNs environment (a Release build run from Xcode, say): try the other host once.
    if (res.status === 400 && why === "BadDeviceToken") {
      apnsEnv = apnsEnv === "production" ? "sandbox" : "production";
      res = await send(apnsEnv);
      why = await reason(res);
      if (res.ok) {
        record.env = apnsEnv;
        await this.storage.put("dev:" + device, record);
      }
    }
    console.log(`apns: ${res.status} ${apnsEnv}${why ? " " + why : ""}`);
    if (res.status === 410 || (res.status === 400 && why === "BadDeviceToken")) {
      delete record.apns;
      await this.storage.put("dev:" + device, record);
    }
    if (res.status === 403 && why.endsWith("ProviderToken")) this.jwt = null;
  }

  async apnsJWT(p8, keyId, teamId) {
    const now = Math.floor(Date.now() / 1000);
    if (this.jwt && now - this.jwt.iat < 50 * 60) return this.jwt.token;
    const pem = p8.replace(/-----[^-]+-----/g, "").replace(/\s+/g, "");
    const der = Uint8Array.from(atob(pem), (c) => c.charCodeAt(0));
    const key = await crypto.subtle.importKey("pkcs8", der, { name: "ECDSA", namedCurve: "P-256" }, false, ["sign"]);
    const b64url = (bytes) => btoa(String.fromCharCode(...new Uint8Array(bytes))).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
    const enc = (obj) => b64url(new TextEncoder().encode(JSON.stringify(obj)));
    const unsigned = `${enc({ alg: "ES256", kid: keyId })}.${enc({ iss: teamId, iat: now })}`;
    const sig = await crypto.subtle.sign({ name: "ECDSA", hash: "SHA-256" }, key, new TextEncoder().encode(unsigned));
    const token = `${unsigned}.${b64url(sig)}`;
    this.jwt = { token, iat: now };
    return token;
  }
}
