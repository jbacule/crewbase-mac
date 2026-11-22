# Crewbase Relay

The relay that lets Crewbase Mobile reach your Mac from anywhere (PRD 7.20). It runs on your own Cloudflare account: a Worker plus one Durable Object per paired Mac. It forwards end-to-end encrypted frames and never sees chat content.

## Deploy

```bash
cd relay
npm install
npx wrangler login
npx wrangler deploy
```

Wrangler prints the URL, e.g. `https://crewbase-relay.<your-subdomain>.workers.dev`. Paste it into Crewbase › Settings › Mobile › Relay and click Save.

## Push Notifications (Optional)

Create an APNs key in the Apple Developer account (Certificates, Identifiers & Profiles › Keys, with Apple Push Notifications service), then:

```bash
npx wrangler secret put APNS_KEY_P8     # paste the .p8 file's contents
npx wrangler secret put APNS_KEY_ID     # the key's ID
npx wrangler secret put APNS_TEAM_ID    # your team ID
```

Pushes carry generic text only ("Builder needs your OK"), never message content.

## Develop

`npm run dev` serves the relay on `http://localhost:8787`. The Swift integration test runs against it:

```bash
cd Packages/CrewbaseMobileKit
CREWBASE_RELAY_URL=http://localhost:8787 swift test
```
