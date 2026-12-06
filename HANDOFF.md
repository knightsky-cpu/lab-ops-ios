# Lab Ops iOS: handoff

Written 2026-12-06, when the first build session was archived. This file is enough to continue from the repository alone. Everything that matters is in `PLAN.md`; this file points into it.

## 1. What is built and verified

**The app.** A SwiftUI app (iOS 27, Swift 6 with complete concurrency checking, iPhone only) that shows the lab operations dashboard in native tabs. Each tab is a `WKWebView` on its own dashboard route. All decisions D1–D13 are approved by the owner.

| Area | State | Where |
|---|---|---|
| Five native tabs | Machines, Pipeline, Graph, Terminal, More. More holds Accounts & Usage and Conversations (web screens) and Settings (native). | `LabOps/RootView.swift` |
| Routing | Each web tab loads `<base>/view/<name>` (`machines`, `pipeline`, `graph`, `terminal`, `accounts`, `conversations`), with `k=<key>` added only if a key is set. A base address that names a page (ends in a file name, such as `option-d-tree-ring.html`) is shown on every tab, for layout checks. | `LabOps/ServerConfig.swift` (`DashboardRoute`, `requestURL(for:)`, `isSinglePage`) |
| Link handling | A same-origin link to another view switches tabs and keeps its path and query. Other origins, `target=_blank` and `mailto:`/`tel:` links open outside the app. No JavaScript bridge. | `LabOps/WebViewDelegate.swift`, `NavigationPolicy` |
| One web view per screen | `AppModel` owns one `WebPane` per route. A pane loads on first view, then keeps its state across tab switches, folds and rotations. All panes share one website data store. | `LabOps/AppModel.swift`, `LabOps/WebPane.swift` |
| Behaviour | Pull to refresh; reload on return only after more than 30 s away or a failed load (hidden tabs reload when next shown); offline, untrusted-certificate and rejected (401/403/404) screens; Settings by two-finger long press, the More tab, a Home-screen quick action or ⌘,; ⌘R reloads. | `PLAN.md` §3, §11 |
| Keychain | The address and the optional key are stored on this device only, never synced. | `LabOps/KeychainStore.swift` |
| Duo side bar | iOS itself places the native `TabView` in the Duo's side system bar: folded portrait (right), folded landscape (left), unfolded landscape (right). Unfolded portrait uses the standard bottom tab bar. Verified in the real app; no page reloads on fold, unfold or rotation. | `PLAN.md` §11 (spike table and five-tab results) |
| Safe areas | Default: the web view stays inside the safe area. The *Page handles safe areas* setting switches to edge-to-edge with `env(safe-area-inset-*)` passed through per edge. Measured in all six postures. | `PLAN.md` §4, §10 |
| Tests | 39 Swift Testing tests (address checks, request URLs, routes, link policy, load-failure mapping, return rule, Keychain). All pass on the Duo and iPhone 18 Pro simulators. | `LabOpsTests/` |

**Build and signing.**
- Automatic signing. The committed `Config/Base.xcconfig` holds a placeholder bundle ID and ends with `#include? "Signing.local.xcconfig"`.
- The real team and bundle ID live only in `Config/Signing.local.xcconfig`, which is gitignored. It exists on the owner's Mac; never commit it, and never write team or certificate IDs into tracked files.
- `Config/Debug.xcconfig` uses `Config/Debug-Info.plist`, which adds the Settings quick action and `NSAllowsLocalNetworking`, so Debug builds can load `http://localhost`.
- `Config/Release.xcconfig` uses `Config/Info.plist`, which has the quick action only: no ATS exceptions, HTTPS only. Release also leaves out the debug probe page.
- A Release device build (`generic/platform=iOS`) signs automatically with the team's existing wildcard profile, with no change on the developer portal.

**Privacy rules for this repo (the owner's requirement).**
- No personal details or secrets ever land on GitHub: no names, emails, home paths, team or certificate IDs, IP or tailnet addresses, keys or tokens. This covers commit author lines as well as files.
- The repo-local git identity is the owner's GitHub username with GitHub's noreply email (`git config user.email` in this repo). Keep it.
- `.git/hooks/pre-push` (local, not versioned) scans outgoing commits, including author and committer lines, and blocks the push on a match. If the hook is missing on another machine, recreate it before pushing.
- Push only with the owner's OK.

## 2. Pending, and what each item waits on

| Item | Waits on | Notes |
|---|---|---|
| **Remove Conversations** (owner decision, 2026-12-06: the conversation picker is no longer a requirement) | Nothing; do it first when work resumes | Remove the More → Conversations item and the `conversations` route, and update the routing tests and the D11/D13 rows in `PLAN.md`. More keeps Accounts & Usage and Settings. |
| The dashboard's `/view/*` pages (P4a) | Codex building them in the dashboard repository (`agent-dashboard`, outside this repo), reviewed by the dashboard session | The app side is done. Contract: `PLAN.md` §8 item 5 and §11. Each page has no top navigation of its own and links between views with plain same-origin links. Then test every tab against the real pages. |
| Face ID device key for terminal step-up (D10) | The terminal phase, and experiment E35 in the dashboard proposal | Nothing is built. Design: `PLAN.md` §5, a Secure Enclave key, server-shown pairing code and one narrow "sign this challenge" handler (the only allowed bridge). |
| Pointing the app at the Delta's HTTPS name | The dashboard server's migration to the Delta (`tailscale serve`, never Funnel) | The owner types `https://<name>.ts.net/` in Settings. Then verify that ATS accepts the certificate with no exceptions (`PLAN.md` §7 item 4). Keep the address configurable; never hard-code it. |
| Physical-phone test | The owner | The owner runs from Xcode onto the iPhone Duo. Check the side bar, the keyboard and Tailscale-off behaviour on the device. |
| Home-screen "Settings" quick action | — | Declared and wired, but never exercised on the simulator. |
| TestFlight | The owner (App Store Connect record, Xcode Organizer upload) | Optional; `PLAN.md` §6. |

## 3. Simulator and local-only state

- **Simulator:** "iPhone Duo (Lab Ops)", iOS 27.2. It was created for this work because another session uses the stock "iPhone Duo" simulator; leave that one alone.
- **Current state:** closed (folded), portrait, light appearance. The on-screen keyboard is set to hidden (a test toggle; the Mac keyboard still types).
- **Restore:** to return it to this state with the simulator control tool:
  - `set_posture` closed;
  - `rotate` until the lit screen is 466×678;
  - `set_appearance` light.
- **Installed apps:** `com.example.labops.spike`, a throwaway tab-placement test app. Delete it whenever you like:

  ```bash
  xcrun simctl uninstall "iPhone Duo (Lab Ops)" com.example.labops.spike
  ```

  The installed Lab Ops Debug build's saved address points at a local test site that is no longer running. Change it in Settings, for example with Settings → Debug → "Use local prototype".
- **Local-only branch:** `local-backup-pre-scrub` holds the history from before the privacy rewrite, including the old author lines. **Never push it.** Delete it when the owner agrees:

  ```bash
  git branch -D local-backup-pre-scrub
  ```

- **Local build output:** in `./.build` (gitignored).

## 4. Decisions

All approved. Read the table in `PLAN.md` §9 (D1–D13), which also has the rationale; this is only an index.

- **D1–D9** (bundle ID, HTTPS-only Release, safe-area default, reload rule, Settings access, local signing file, App ID registration, name, server address): `PLAN.md` §9, with background in §2–§6.
- **D10** (Face ID device key): `PLAN.md` §5.
- **D11–D13** (five tabs, side-bar placement, one web view per route): `PLAN.md` §9 and §11.

## 5. How to resume

**Read first:** this file, then `PLAN.md` §11 (the current structure), §9 (decisions) and §8 (the contract with the dashboard). Then `LabOps/AppModel.swift`, `LabOps/WebPane.swift` and `LabOps/ServerConfig.swift`.

Build and test from the terminal. Simulator builds use ad-hoc signing, because the Keychain needs an entitlement that `CODE_SIGNING_ALLOWED=NO` builds lack.

Run the tests on the Duo simulator:

```bash
xcodebuild test -project LabOps.xcodeproj -scheme LabOps -destination 'platform=iOS Simulator,name=iPhone Duo (Lab Ops),OS=27.2' -derivedDataPath ./.build/DerivedData CODE_SIGN_IDENTITY=-
```

Build the Debug app for the Duo simulator:

```bash
xcodebuild build -project LabOps.xcodeproj -scheme LabOps -destination 'platform=iOS Simulator,name=iPhone Duo (Lab Ops),OS=27.2' -derivedDataPath ./.build/DerivedData CODE_SIGN_IDENTITY=-
```

Install and launch it (or use the simulator control tool's `launch` with this app path):

```bash
xcrun simctl install "iPhone Duo (Lab Ops)" .build/DerivedData/Build/Products/Debug-iphonesimulator/LabOps.app && xcrun simctl launch "iPhone Duo (Lab Ops)" "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' .build/DerivedData/Build/Products/Debug-iphonesimulator/LabOps.app/Info.plist)"
```

Check that the Release device build compiles and signs (local profiles only, nothing contacts Apple):

```bash
xcodebuild build -project LabOps.xcodeproj -scheme LabOps -configuration Release -destination 'generic/platform=iOS' -derivedDataPath ./.build/DerivedData-device
```

**Layout checks without the real dashboard:**
- In Settings → Debug, use "Use local prototype". It needs the workshop prototype served locally on port 8795.
- Or serve a folder containing `view/<name>/index.html` pages and set the address to `http://localhost:<port>/`.
- Settings → Debug → "Show safe-area probe" prints each `env()` inset.
- Never point the app at the old live server or handle its access key; the owner enters any key in Settings.
