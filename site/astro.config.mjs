// Crewbase website: a static Astro build in dist/, served by the `crewbase-site` Worker (wrangler.toml).
import { defineConfig } from 'astro/config';

export default defineConfig({
  site: 'https://crewbase.jbacule.com',
  trailingSlash: 'ignore',
  build: { format: 'directory' },
  devToolbar: { enabled: false },
});
