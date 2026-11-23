# Stable and Dev Environments

Crewbase has two environments so you can build and try changes without touching the Crewbase you use every day.

| | Stable | Crewbase Dev |
|---|---|---|
| Built by | `scripts/release.sh` (Release) | Xcode Run / `xcodebuild … -configuration Debug` |
| Mac app | `/Applications/Crewbase.app`, `app.crewbase.mac` | `build/…/Debug/Crewbase Dev.app`, `app.crewbase.mac.dev`, amber DEV icon |
| iPhone/iPad app | TestFlight, `app.crewbase.ios` | Xcode Run, `app.crewbase.ios.dev`, named "Crewbase Dev" |
| Data | `~/Library/Application Support/Crewbase/` | `~/Library/Application Support/Crewbase Dev/` |
| Agent folders | `~/Crewbase/` | `~/Crewbase Dev/` |
| Keychain service | `app.crewbase.mac` (and `…gmail-access-tokens`) | `app.crewbase.mac.dev` (and `…dev.gmail-access-tokens`) |
| Relay | `crewbase-relay.jbacule.workers.dev` | `crewbase-relay-dev.jbacule.workers.dev` |
| Pairing links | `crewbase://pair?d=…` | `crewbase-dev://pair?d=…` |
| Notifications | `app.crewbase.mac.command-request`, `…computer-request` | `app.crewbase.mac.dev.…` |

Both can run at the same time. A Dev phone pairs only with Crewbase Dev, and the TestFlight app only with stable.

## How It Works

The build sets `CREWBASE_ENVIRONMENT` (`stable` for Release, `dev` for Debug) in `project.yml`, and the Info.plist key `CrewbaseEnvironment` carries it into the app. `AppEnvironment.current` (CrewbaseCore) reads it and drives the data folders (`AppPaths.standard`), Keychain services, notification names and folder labels. On iOS, `PairingOffer.appScheme` reads the same key. A build without the key is stable, as are the tests.

## Start Dev with Your Data

```bash
scripts/dev-seed.sh            # first time
scripts/dev-seed.sh --force    # refresh from stable (keeps the old Dev copy)
```

It copies agents, spaces, channels, memories, chats and the `~/Crewbase` agent folders into Dev, then:
- removes app connections (Gmail, Slack, Jira, GitHub, …), since their tokens stay in stable's Keychain;
- removes paired phones and points Dev at the dev relay;
- clears global shortcuts so Dev doesn't fight stable for them.

Claude and Codex CLI accounts are shared, not copied. Dev agents run with your existing sign-ins, and Dev can't delete those folders.

Quit Crewbase Dev before seeding. Stable can keep running.

## Things to Know

- **Repos are shared.** A coding agent's project folder is the real repo, in both environments. Dev coding chats can create branches, worktrees and PRs like stable ones.
- **Connected apps in Dev** start empty. Connect test accounts there if you need them. The Google OAuth client works for Dev too: same Client ID and Secret, and you sign in again.
- **Global shortcuts and the Agent Dock hotkey:** whichever app registers a key first owns it. Stable usually starts first at login.
- **Push notifications** on the dev relay need the APNs secrets set with `npx wrangler secret put <NAME> --env dev`.
- **Dev relay deploy:** `npx wrangler deploy --env dev` from `relay/`.

## Website

The site in `site/` (Astro) has one environment: `crewbase.jbacule.com`, the Worker `crewbase-site` on the personal Cloudflare account. Its script `worker/index.js` serves release DMGs from the R2 bucket `crewbase-releases` at `/download/latest` and `/download/<version>`; `wrangler dev` uses a local copy of the bucket. Preview locally with `npm run build && npx wrangler dev --port 8788`, then deploy with `npm run build && CLOUDFLARE_ACCOUNT_ID=021f71e88e1a2621cdd50892de519c20 npx wrangler deploy` from `site/`. After deploying, curl `/`, `/privacy/`, `/terms/`, `/download/`, `/latest.json`, `/download/latest` (404 until the first release) and an unknown path (404).

Crewbase Dev doesn't run the daily update check; Settings › General › Check for Updates still works there. Google's OAuth Branding page uses `/`, `/privacy/` and `/terms/`.
