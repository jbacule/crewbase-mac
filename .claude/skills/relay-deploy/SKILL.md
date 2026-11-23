---
name: relay-deploy
description: Run the Crewbase mobile relay locally or deploy it to Cloudflare with wrangler, including APNs secrets. Use when changing relay/src/index.js, testing the relay, or asked to deploy or update the relay.
---

# Relay: Develop and Deploy

The relay is a plain-JS Cloudflare Worker (`relay/src/index.js`) with one Durable Object (`Room`) per paired Mac, configured in `relay/wrangler.toml`. The production deployment is `https://crewbase-relay.jbacule.workers.dev`. It forwards encrypted frames only; never add logging of frame bodies.

## Run Locally

```sh
cd relay
npm install
npm run dev          # wrangler dev --port 8787
```

Then run the Swift integration tests against it (run the server in the background first):

```sh
cd Packages/CrewbaseMobileKit
CREWBASE_RELAY_URL=http://localhost:8787 swift test --filter Relay
```

`npm test` points at `relay/test/relay.test.mjs`, which doesn't exist; use the Swift tests above.

## Deploy

Deploying changes the relay every paired phone uses, so ask the user before running it.

1. Check the user is signed in: `npx wrangler whoami`. If not, ask the user to run `npx wrangler login` themselves (it opens a browser sign-in). Never run `wrangler login` or `logout`.
2. Deploy:

   ```sh
   cd relay
   npx wrangler deploy
   ```

3. Wrangler prints the Worker URL. If it is a new URL, the user pastes it into Crewbase › Settings › Mobile › Relay and clicks Save.

A new Durable Object class or a change to an existing one needs a new `[[migrations]]` entry with a new tag in `wrangler.toml`; never edit the existing `v1` migration.

## Push Notification Secrets

APNs needs three secrets. The user enters the values at wrangler's prompt; Claude never reads, prints or stores them, and never reads `relay/.dev.vars`:

```sh
cd relay
npx wrangler secret put APNS_KEY_P8     # contents of the .p8 key
npx wrangler secret put APNS_KEY_ID
npx wrangler secret put APNS_TEAM_ID
```

`npx wrangler secret list` shows which are set (names only). `APNS_TOPIC` is a plain var in `wrangler.toml` (`app.crewbase.ios`; `app.crewbase.ios.dev` for the dev relay). The dev relay (`crewbase-relay-dev`) deploys with `npx wrangler deploy --env dev`, and its secrets take `--env dev` too.
