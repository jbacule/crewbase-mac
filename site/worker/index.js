// crewbase-site Worker: serves release DMGs from the R2 bucket `crewbase-releases` and hands every
// other request to the static Astro build (env.ASSETS). Only /download/* runs this script first
// (wrangler.toml run_worker_first); the Download page itself (/download/) stays a static asset.
//
//   /download/latest           the DMG named in /latest.json
//   /download/<version>        Crewbase-<version>.dmg, e.g. /download/0.2.0 (a leading "v" is fine)
//   /download/<version>.sha256 its SHA-256 file
//
// Objects live at the bucket root as Crewbase-<version>.dmg and Crewbase-<version>.dmg.sha256
// (scripts/publish-release.sh uploads them).

const VERSION = /^v?(\d+\.\d+\.\d+(?:-[0-9A-Za-z.-]+)?)$/;

export default {
  async fetch(request, env) {
    const url = new URL(request.url);
    const match = url.pathname.match(/^\/download\/([^/]+?)\/?$/);
    if (!match) return env.ASSETS.fetch(request);

    let name = decodeURIComponent(match[1]);
    let sha = false;
    if (name.endsWith('.sha256')) {
      sha = true;
      name = name.slice(0, -'.sha256'.length);
    }

    let version;
    if (name === 'latest') {
      version = await latestVersion(request, env);
      if (!version) return notFound(request, env);
    } else {
      const v = name.match(VERSION);
      if (!v) return env.ASSETS.fetch(request);
      version = v[1];
    }

    if (request.method !== 'GET' && request.method !== 'HEAD') {
      return new Response('Method Not Allowed', { status: 405, headers: { Allow: 'GET, HEAD' } });
    }

    const file = `Crewbase-${version}.dmg${sha ? '.sha256' : ''}`;
    const object =
      request.method === 'HEAD'
        ? await env.RELEASES.head(file)
        : await env.RELEASES.get(file, { range: request.headers, onlyIf: request.headers });
    if (!object) return notFound(request, env);

    const headers = new Headers();
    object.writeHttpMetadata(headers);
    headers.set('ETag', object.httpEtag);
    headers.set('Accept-Ranges', 'bytes');
    headers.set('Content-Type', sha ? 'text/plain; charset=utf-8' : 'application/x-apple-diskimage');
    headers.set('Content-Disposition', `${sha ? 'inline' : 'attachment'}; filename="${file}"`);
    headers.set('X-Content-Type-Options', 'nosniff');
    // Versioned files never change; /download/latest moves with each release.
    headers.set('Cache-Control', name === 'latest' ? 'no-cache' : 'public, max-age=31536000, immutable');

    if (request.method === 'HEAD') {
      headers.set('Content-Length', String(object.size));
      return new Response(null, { status: 200, headers });
    }
    // A failed If-* precondition gives an object without a body.
    if (!('body' in object) || !object.body) return new Response(null, { status: 304, headers });
    if (object.range && request.headers.has('range')) {
      const { offset = 0, length = object.size - offset } = object.range;
      headers.set('Content-Range', `bytes ${offset}-${offset + length - 1}/${object.size}`);
      headers.set('Content-Length', String(length));
      return new Response(object.body, { status: 206, headers });
    }
    headers.set('Content-Length', String(object.size));
    return new Response(object.body, { status: 200, headers });
  },
};

// The latest version is whatever the built /latest.json says, so the feed, the Download page and
// /download/latest always agree.
async function latestVersion(request, env) {
  const res = await env.ASSETS.fetch(new Request(new URL('/latest.json', request.url)));
  if (!res.ok) return null;
  try {
    const feed = await res.json();
    return feed.downloadUrl && typeof feed.version === 'string' && VERSION.test(feed.version)
      ? feed.version.replace(/^v/, '')
      : null;
  } catch {
    return null;
  }
}

async function notFound(request, env) {
  const page = await env.ASSETS.fetch(new Request(new URL('/404.html', request.url)));
  return new Response(request.method === 'HEAD' ? null : page.body, {
    status: 404,
    headers: { 'Content-Type': 'text/html; charset=utf-8' },
  });
}
