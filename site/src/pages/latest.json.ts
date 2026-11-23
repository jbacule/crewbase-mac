// The update feed at /latest.json, built from src/data/release.json (the one place the version lives).
// Phase 19 fills in downloadUrl, sha256 and size when a release is published.
import type { APIRoute } from 'astro';
import release from '../data/release.json';

export const GET: APIRoute = () =>
  new Response(
    JSON.stringify(
      {
        version: release.version,
        date: release.date,
        minimumSystemVersion: '14.0',
        downloadUrl: release.downloadUrl,
        sha256: release.sha256,
        notesUrl: `https://crewbase.jbacule.com/changelog/#v${release.version}`,
      },
      null,
      2,
    ) + '\n',
    { headers: { 'Content-Type': 'application/json' } },
  );
