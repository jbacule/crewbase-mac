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

## One Crewbase Dev per Worktree

A Debug build made inside a Claude Code worktree (`.claude/worktrees/<name>/`) is its own Dev instance, so agents in different worktrees can each run their Dev build at the same time instead of waiting for one another:

| | Default Dev | Worktree Dev (`<name>`) |
|---|---|---|
| Bundle ID | `app.crewbase.mac.dev` | `app.crewbase.mac.dev.<name>` (so its own UserDefaults and notifications) |
| Menu bar name | Crewbase Dev | Crewbase Dev (`<name>`) |
| Data | `~/Library/Application Support/Crewbase Dev/` | `~/Library/Application Support/Crewbase Dev Instances/<name>/` |
| Agent folders | `~/Crewbase Dev/` | `~/Crewbase Dev Instances/<name>/` |
| Keychain service | `app.crewbase.mac.dev` | `app.crewbase.mac.dev.<name>` (its own relay room and pairing identity) |
| Distributed notifications | `app.crewbase.mac.dev.…` | `app.crewbase.mac.dev.<name>.…` |

The product is still `build/Build/Products/Debug/Crewbase Dev.app`, so launch commands don't change. `<name>` is the worktree folder's name, lowercased, with anything other than letters, digits and hyphens turned into a hyphen. The tool server and the permission hook run the same binary, so they find the same instance.

- Builds in the main checkout, and stable Release builds, are unchanged.
- Elsewhere (for example `../crewbase-mac-<name>`), add `CREWBASE_INSTANCE=<name>` to the `xcodebuild` line. `CREWBASE_INSTANCE=` (empty) builds the shared default Dev from a worktree.
- A new instance starts empty. Seed it from stable with `scripts/dev-seed.sh --instance <name>`; other Dev instances can keep running.
- Still shared: the webhook port (4317; the second app shows it as in use, and Settings › General › Webhooks picks another), global shortcuts (first app wins), and the `crewbase-dev://` link scheme.
- Remove an old instance by deleting its two folders and, if you want, its `app.crewbase.mac.dev.<name>` Keychain items.

How it works: project.yml sets `CREWBASE_INSTANCE` from `$(SRCROOT)` when its parent folder is `worktrees`, and the Info.plist key `CrewbaseInstance` carries it into the app, where `AppInstance.current` (CrewbaseCore) reads it.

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
