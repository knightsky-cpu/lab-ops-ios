# Lab Ops iOS app shell: plan

Version 1.1, 2026-12-06, amended the same day: D10 is a native Face ID device key (section 5); amendment 2 adds five tabs (section 11, D11–D13). Status: **all decisions D1–D13 approved by the owner; the five-tab app is built and verified on the simulator (sections 10 and 11).**

Version 1.1 follows the owner's correction: the app's server is the **Delta** (always-on Ubuntu machine), reached by a **stable Tailscale HTTPS name** (`https://<name>.ts.net/`, still to be decided). The dashboard moves to the Delta before the app is pointed at any server. Moving the dashboard is another session's job. The Alpha's `http://<tailnet IP>:8790` server is not the app's target.

## 0. Goal and scope

A native Swift iOS app, **Lab Ops**, that shows the lab operations dashboard (an HTML/JS page) in a full-screen web view, built first for the **iPhone Duo** folded and unfolded, in portrait and landscape.

In scope: the app shell, its settings screen, its offline and error screens, signing for the owner's team, verification on the iPhone Duo simulator, and the production configuration for an HTTPS server on the Delta.

Out of scope: the server migration itself, any change to the dashboard page or server (requests go to the dashboard session through the owner, section 8), native features inside the page (no JavaScript bridge), and enabling passkeys (section 5 records what they will need).

## 1. What I found (step 1, read-only)

| Item | Finding | Source |
|---|---|---|
| Team | The owner's **individual** Apple Developer team. One team on this Mac; Xcode knows it; Apple Development and Developer ID identities are in the login keychain. The team ID is not written in this repository (Continuity rule, kept here too). | `security find-identity`, Xcode team list |
| Signing style | **Automatic**, `CODE_SIGN_STYLE = Automatic` in a committed `Config/Base.xcconfig`, which ends with `#include? "Signing.local.xcconfig"`. That local file is gitignored and holds the team and the real bundle ID. Simulator builds use `CODE_SIGNING_ALLOWED=NO`. | The owner's Continuity iOS app: its `Config/Base.xcconfig` and `PLAN.md` §3 |
| Bundle-ID prefix | Continuity commits only a placeholder (`com.example.continuitymobile`). The owner's real IDs use the owner's own reverse-DNS prefixes (one for an earlier iOS app, one for Mac apps). | Provisioning profiles in `~/Library/Developer/Xcode/UserData/Provisioning Profiles` |
| Provisioning | Xcode-managed team profiles: a wildcard iOS team profile and one for an earlier iOS app, valid to Nov 2027. No manual profiles. | Same |
| Distribution | The owner signs, archives and uploads in Xcode (Organizer) for device installs and TestFlight; agents never touch signing or the Apple account. No export-options file or upload script exists. Notarization applies to Mac apps only, not iOS. | Continuity `PLAN.md` §3, `AGENTS.md` |
| Continuity session | Has no record of a chosen prefix for new iOS apps, or of a TestFlight or App Store Connect setup beyond the owner working in Xcode. It confirmed that keeping the team and bundle ID in a gitignored local xcconfig matches Continuity. So D1 is the owner's choice, and TestFlight stays owner-in-Xcode. | Reply to my question |
| Toolchain | Xcode 27.2; simulator "iPhone Duo" (iOS 27.2) exists and is currently booted (possibly in use by the Continuity builder). | `xcodebuild -version`, `simctl` |
| Today's server (for reference) | `live.py` on the Alpha accepts a request only when the `Host` header is on its list **and** `?k=` matches the key; otherwise 404. The page re-sends `location.search` on its own `live.json`/`chat.json` fetches, so any access key must stay in the page URL. Whether the Delta server keeps `?k=` is not decided; the app supports it as optional. | `live.py` `do_GET`, `assets/template.html` |
| Page safe areas | Both the current template and the workshop prototype (`option-d-tree-ring.html`) declare `viewport-fit=cover` but **neither uses `env(safe-area-inset-*)` yet**. Edge-to-edge, their content would sit under the Duo's right-side system bar when folded. See D3. | grep of both pages |

## 2. Architecture

- **SwiftUI app, scene lifecycle.** `@main struct LabOpsApp: App` with one `WindowGroup`. No `UIApplicationDelegate` lifecycle code. iPhone only (`TARGETED_DEVICE_FAMILY = 1`), iOS 27.0 deployment target, Swift 6 with complete concurrency checking (same as Continuity).
- **Web view.** `DashboardWebView: UIViewRepresentable` wraps one `WKWebView`. It is created once and kept for the scene's life, so folding, unfolding and rotating never recreate or reload it. A `Coordinator` is its `WKNavigationDelegate` and `WKUIDelegate`. I considered the SwiftUI `WebView`/`WebPage` API and chose `WKWebView` because the shell needs direct control of the scroll view (inset behaviour, refresh control).
- **State.** A small `@Observable @MainActor` `DashboardModel`: `phase` (`.needsSetup`, `.loading`, `.ready`, `.unreachable(reason)`, `.rejected(status)`), the time of the last successful load, and `reload()`. Native overlays (setup, offline, rejected) sit above the web view, which stays alive underneath.
- **Settings screen** (SwiftUI `Form` in a sheet). There is no built-in default address; first launch opens Settings.
  - *Dashboard address*: the Delta's `https://<name>.ts.net/` once it exists. Validation: a host must be present, and no `k=` in the address. In Release builds the address must be `https`. Debug builds also accept `http://localhost:<port>` and offer a **"Local prototype"** preset (`http://localhost:8795/option-d-tree-ring.html`), for layout testing in the simulator only.
  - *Access key (optional)*: a `SecureField`, shown afterwards only as "Key saved". If set, the app adds it as `k=` when it builds the request URL. It is never displayed, logged or exported. Kept in case the Delta server still uses a key; it can be left empty if Tailscale identity or a later pairing replaces it.
  - *Page handles safe areas* toggle (D3), *Clear website data* (cookies and storage, for the later terminal pairing), and in Debug builds a *Safe-area probe* page (section 7).
- **Keychain.** `KeychainStore` stores the address and the key as two `kSecClassGenericPassword` items under service `<bundle id>.server`. They use `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly` and are not synchronizable: no iCloud Keychain, and no copy goes to another device. Nothing goes in `UserDefaults`, source, `Info.plist` or logs. Logging uses `os.Logger`, never interpolates the URL, and logs only the host, marked `.private`.
- **Cookies and storage.** `WKWebsiteDataStore.default()`: persistent and private to this app, separate from Safari and the PWA (proposal Part 2 §9). A later terminal pairing therefore survives relaunches.
- **App Transport Security.**
  - **Release (production, the Delta):** **no ATS exceptions at all.** Tailscale HTTPS names get publicly trusted certificates, which meet ATS defaults. HTTPS also makes the page a **secure context**, which `navigator.clipboard` and WebAuthn need.
  - **Debug only:** `NSAllowsLocalNetworking = YES`, so the simulator can load `http://localhost` (the prototype and local test pages). This is set in a Debug-only Info.plist fragment, so it never ships in a Release or TestFlight build. Decision D2.
- **Project.** A hand-written `LabOps.xcodeproj`: no generator is installed, and Continuity also hand-writes its project. It uses a synchronized folder group, so new Swift files need no project edits. Build output stays in `./.build`. `.gitignore`: `.build/`, `xcuserdata/`, `.DS_Store`, `Config/Signing.local.xcconfig`.

```
lab-ops-ios/
  PLAN.md  .gitignore
  Config/Base.xcconfig            committed: placeholder bundle ID, Automatic signing
  Config/Signing.local.xcconfig   gitignored: team + real bundle ID (D6)
  Config/Debug-Info.plist         Debug-only ATS local-networking key
  LabOps.xcodeproj
  LabOps/   LabOpsApp, RootView, DashboardWebView (+Coordinator), DashboardModel,
            SettingsView, ServerConfig (URL building, origin rules), KeychainStore,
            StatusOverlays (setup / offline / rejected), Debug/SafeAreaProbe.html
  LabOpsTests/   Swift Testing: ServerConfig, navigation policy, KeychainStore
```

## 3. Web view behaviour

| Behaviour | Design |
|---|---|
| **Pull to refresh** | `UIRefreshControl` on `webView.scrollView`, `alwaysBounceVertical = true`. Fires only when the page's outer scroll is at the top, so scrolling inside a page element (a future xterm.js pane) never triggers it. Ends when navigation finishes or fails. |
| **Reload on returning** | Watches SwiftUI `scenePhase`. On `.active` after `.background`, it reloads if the last load failed or the app was away longer than 30 s (D4). The dashboard polls for fresh data itself, so short trips keep page state. It also reloads in `webViewWebContentProcessDidTerminate`, because iOS kills background web content. |
| **Offline / "Tailscale is off"** | A failed main-frame load (`didFailProvisionalNavigation`) with `cannotConnectToHost`, `timedOut`, `cannotFindHost`, `notConnectedToInternet`, `networkConnectionLost` or `dnsLookupFailed` shows a native screen: "Can't reach the lab server. Is Tailscale on?", the host (never the key), **Retry** and **Settings**. A `.ts.net` name resolves only while Tailscale is connected, so "cannot find host" is the usual sign that Tailscale is off. `NWPathMonitor` retries automatically when the network path changes, for example when Tailscale connects. |
| **TLS failure** | A server-trust failure shows "The server's certificate isn't trusted" with **Settings**. Never bypassed, never "continue anyway". |
| **Rejected** | A main-frame 401, 403 or 404 (seen in `decidePolicyFor navigationResponse`) shows "The server rejected this address or key", with **Settings**. Today's `live.py` answers a wrong key or an unknown `Host` with 404. |
| **External links** | `decidePolicyFor navigationAction` sends these out of the app: a main-frame navigation to a different origin (scheme, host or port) than the configured server, `target=_blank` and `window.open` (`createWebViewWith` returns nil), and non-HTTP schemes (`mailto:`, `tel:`). They open through the scene (SwiftUI `openURL`, or the view's `UIWindowScene.open`), never `UIApplication.shared`. Same-origin navigation stays in the app. Subresource and iframe loads are not intercepted. |
| **No JavaScript bridge** | No `WKScriptMessageHandler`, no injected `WKUserScript`. The page cannot call native code. |
| **Keyboard** | WebKit handles the keyboard itself (visual viewport, focus scrolling). The web view is **not** pinned to `keyboardLayoutGuide`, which would shrink it a second time. Hardware keyboards reach the page untouched; the app adds only ⌘R (reload) and ⌘, (settings), which terminals do not use. The page sets text-entry behaviour for xterm.js (`autocapitalize="off"`, `autocorrect="off"`, `interactive-widget`). No private API, so the input accessory bar stays. |
| **Clipboard** | The system edit menu's copy and paste work everywhere. On the Delta's HTTPS origin the page is a secure context, so `navigator.clipboard.writeText()` works after a tap. `readText()` shows iOS's own paste prompt; the app adds nothing. Over Debug `http://localhost` they also work (localhost counts as secure). |
| **Look** | Dark colour scheme. The web view's background and under-page colour match the dashboard's dark background, so there is no white flash on load or rotation. |
| **Debugging** | `isInspectable = true` in Debug builds only, for Safari's Web Inspector. |

## 4. iPhone Duo support (`app-resizability` skill, all five tasks)

The skill's three prerequisites are met by construction:
- a launch screen, via `INFOPLIST_KEY_UILaunchScreen_Generation = YES` (iOS 27 rejects uploads without one, ITMS-90870);
- no `UIRequiresFullScreen`;
- the iPad orientation check does not apply, because the app is iPhone only.

iPhone orientations: portrait, landscape left, landscape right.

| Skill task | How the shell meets it |
|---|---|
| `UIScreen.main` | Never used. Sizes come from the view's own bounds and traits. |
| Interface orientation | Never read. No layout depends on orientation; the web view fills whatever the scene is. |
| Scene lifecycle | SwiftUI `App` + `WindowGroup`. Foreground and background come from `scenePhase`, not app-delegate callbacks. |
| Safe areas | See below. No inset is read in `init` or `viewDidLoad`, stored or averaged, and left and right are never assumed equal. |
| `userInterfaceIdiom` | Never used. The settings sheet and overlays lay out by available width only. |

**Safe areas and the Duo's right-side bar.** Folded (466×678 pt), the outer screen has a vertical system bar on the right, so its insets are asymmetric. Unfolded, the screen is 669×951 pt (portrait) or 951×669 pt (landscape). The *Page handles safe areas* setting (D3) chooses one of two modes:

- **Edge-to-edge (page handles insets).**
  - The web view ignores the safe area and fills the scene, with `webView.scrollView.contentInsetAdjustmentBehavior = .never`.
  - WebKit then passes the web view's own per-edge insets to the page as `env(safe-area-inset-top/right/bottom/left)`, and the scroll view adds none of its own. With `.automatic`, the page would get the insets twice, or not at all at the sides.
  - This departs on purpose from the skill's default for native scroll views (§7), because here the page is the consumer of the insets. The page must pad each edge with its own `env()` value.
- **Inside the safe area (the default until the page does that).** The web view sits inside the safe area (SwiftUI's default), so its own insets are zero and nothing hides under the bar. The bar areas show the dashboard's background colour.

Both modes re-lay out live. The web view stays the same instance across fold, unfold and rotation; SwiftUI resizes it, and WebKit updates the viewport and the `env()` values itself. Overlays use SwiftUI layout inside the safe area. No code stores an inset.

## 5. Production server: the Delta over Tailscale HTTPS

- **Address.** One setting, entered once the Delta's stable name exists (D9). Changing it later (for example to a dedicated Tailscale name) is a settings change, not a new build. The app trusts only that origin for in-app navigation.
- **Tailscale on the iPhone.** It must be connected; otherwise the `.ts.net` name does not resolve and the offline screen appears.
- **Cookies.** The app's website data store is its own. A pairing done in Safari or the PWA does not carry over.
- **Passkeys (later, not built now).** WebAuthn inside a `WKWebView` works only for a relying-party ID that the app lists in its Associated Domains entitlement (`webcredentials:<host>`), and the host must serve `/.well-known/apple-app-site-association`. **Risk [A]:** Apple normally fetches that file through its own CDN, from the public internet, and a tailnet-only `.ts.net` host is not reachable from there. Possible routes, to be checked when the terminal work starts:
  - (a) the associated-domain developer mode (`webcredentials:<host>?mode=developer`). It works only on development-signed builds, with the device's associated-domains developer setting on, so not in TestFlight.
  - (b) a relying-party domain whose association file Apple can fetch publicly, while the dashboard itself stays tailnet-only. That needs the owner's own domain.
  - (c) the terminal sign-in in Safari or the PWA instead of the app.
  - (d) **Chosen (D10): a native Face ID device key instead of in-app passkeys.** The dashboard proposal tracks it as D59(d), with experiment E35.

  Routes (a) and (b) are not used, so the app needs no Associated Domains capability, no public domain and no association file. Route (d) also works with the server on the Delta.
- **Terminal step-up with a device key (D10; terminal phase, nothing built now).**
  - **Key.** At first launch the app creates a non-exportable Secure Enclave key whose access control requires biometrics (Face ID).
  - **Pairing.** The key is paired once with the server, through a code shown on the server side. The server stores the device's public key.
  - **Step-up.** For a terminal step-up, the server or a machine's terminal agent sends a challenge. After Face ID, the app signs it through **one narrow web-view bridge**: a single message handler, "sign this challenge", which returns only the signature. Nothing else is exposed to the page. The agents verify the signature against the paired public key.
  - **Bridge rule.** That handler is the only exception to section 3's no-bridge rule. It accepts messages from the configured server origin only, and the server and the experiment E35 define its message format.
  - **Passkeys.** They stay for Safari and the PWA.
- **Host check.** The Delta server must accept its `.ts.net` name in its allowed-host list. That is server work (section 8).

## 6. Signing and distribution (matches Continuity)

- `Config/Base.xcconfig` (committed): `CODE_SIGN_STYLE = Automatic`, placeholder `PRODUCT_BUNDLE_IDENTIFIER = com.example.labops`, versions, `#include? "Signing.local.xcconfig"`.
- `Config/Signing.local.xcconfig` (gitignored): `DEVELOPMENT_TEAM` and the real bundle ID (D1). Who writes it: D6.
- **Simulator builds and tests:** `CODE_SIGNING_ALLOWED=NO`, by me, from the terminal.
- **Proof of team signing:** a device build for `generic/platform=iOS`, signed with the owner's Apple Development identity.
  - The first time, Xcode's automatic signing must register the new App ID and a team profile on the developer portal. That changes the owner's Apple account, so either the owner does it (opens the project in Xcode once, or runs it on the phone), or I run `xcodebuild -allowProvisioningUpdates` with the owner's yes (D7).
  - The team comes from the xcconfig, so Xcode should not write it into `project.pbxproj`. If it ever does, that change is not committed.
- **Device installs:** the owner runs from Xcode onto the iPhone Duo, as with Continuity. Optional: install from the terminal with `xcrun devicectl` if the phone is paired.
- **TestFlight (optional, later):** the owner creates the App Store Connect record and uploads from Xcode Organizer. It needs an app icon (I add a simple placeholder) and the launch screen (already present). Release builds carry no ATS exceptions.

## 7. Verification

1. **Unit tests** (Swift Testing), written before the code they test:
   - request-URL building: adds `k=` only when a key is set, and keeps an existing path and query;
   - address validation: Release rejects `http`, Debug accepts `http://localhost`, and an address that already holds `k=` is rejected;
   - same-origin versus external-link policy;
   - a Keychain round trip under a test service name.
2. **Build:** `xcodebuild build` and `test` for the iPhone Duo simulator, and the standard iPhone 18 Pro simulator as a control. Both run with `CODE_SIGNING_ALLOWED=NO`, output in `./.build`. A Release build is also checked to contain no ATS exception.
3. **Duo simulator walk-through** with the simulator control tool (and the `device-interaction` skill where useful). For each of the **closed, half-open and open** postures, in **portrait and landscape**, with screenshots:
   - the web view fills the scene: no letterboxing, no white bars;
   - folded, nothing sits under the right-side bar in inside-safe-area mode, and in edge-to-edge mode the probe page shows a non-zero right inset;
   - folding, unfolding and rotating re-lay out live **without a reload**: page state such as scroll position survives;
   - pull to refresh, the reload after returning from the background, an external link opening in Safari, the offline screen (a port nothing listens on), and the rejected screen (a local test server that answers 404).

   Pages: the workshop prototype at `http://localhost:8795/option-d-tree-ring.html` (layout only, no key), and the Debug **safe-area probe**, a bundled page that draws each `env()` edge and prints its value. I do not point the app at the Alpha's live server, and I never read, print or type its key.
4. **Against the Delta (once it exists):** the owner enters the `https://<name>.ts.net/` address, and the key if one is still used, in Settings, on the simulator and on the phone. That check confirms that ATS accepts the certificate with no exceptions and that the real dashboard loads. Until then it is listed as not yet verified.

## 8. For the dashboard / Delta session (through the owner)

1. Pad the page per edge with `env(safe-area-inset-top/right/bottom/left)`, in the template and in Option D. The app can then switch to edge-to-edge (D3).
2. Serve the dashboard on the Delta over Tailscale HTTPS (`tailscale serve`, never Funnel), with the `.ts.net` name in the server's allowed `Host` list. Tell the owner the final address for the app's Settings.
3. Decide whether the Delta server keeps the `?k=` key. The app works either way.
4. For the future terminal: inputs set `autocapitalize` and `autocorrect` off. For the terminal step-up, see section 5 (D10, the Face ID device key).
5. **Per-view routes (D13).** One focused page per tab, so no tab is one long page: `/view/machines`, `/view/pipeline`, `/view/graph`, `/view/terminal`, `/view/accounts`. (`/view/conversations` was dropped on 2026-12-06: the owner no longer needs the conversation picker.)
   - Each page drops its own top-level navigation, because the app draws the tabs.
   - Links between views are plain same-origin links; the app switches tabs for them.
   - The dashboard session builds these routes; this app does not.

## 9. Decisions for the owner

| # | Decision | Options | Recommendation |
|---|---|---|---|
| D1 | Bundle ID | the earlier iOS app's prefix + `.labops` / the Mac apps' prefix + `.labops` / other | **The earlier iOS app's prefix + `.labops`**. The real value lives only in the gitignored local xcconfig |
| D2 | Plain HTTP | (a) Release: HTTPS only, no ATS exceptions; Debug: localhost only; (b) also allow HTTP in Release as a fallback | **(a)**. The Delta is HTTPS from the start |
| D3 | Safe-area mode default | (a) inside the safe area until the page uses `env()`, then switch; (b) edge-to-edge now | **(a)**: nothing hides under the folded right bar today, and the toggle makes the later switch one tap |
| D4 | Reload on return | (a) only after 30 s away or a failed load; (b) every time | **(a)**: keeps page state (and a future terminal) on quick app switches |
| D5 | How to reach Settings with no visible app chrome | (a) Home-screen quick action, two-finger long press anywhere, and the offline/rejected screens; (b) a small floating gear button; (c) shake | **(a)**: no overlay on the dashboard. First launch opens Settings |
| D6 | Who writes `Config/Signing.local.xcconfig` (team + bundle ID, gitignored) | (a) I write it from the team Xcode already uses; (b) you write it (Continuity rule) | **(a)**: the team ID is not secret and the file never reaches git. Say (b) if you prefer Continuity's rule here too |
| D7 | First registration of the App ID on the developer portal | (a) you open the project in Xcode once (or run on the phone); (b) I run `xcodebuild -allowProvisioningUpdates` | **(a)**: it changes your Apple account; I then confirm a signed device build |
| D8 | Display name | "Lab Ops" / other | **"Lab Ops"** |
| D9 | Delta address | the Delta's MagicDNS name, or a dedicated fixed Tailscale name | **Yours to set later**: the app only needs it entered in Settings |
| D10 | Terminal step-up inside the app | routes (a)–(d) in section 5 | **(d) a native Face ID device key** (Secure Enclave, paired once by a server-shown code, one "sign this challenge" bridge), with passkeys staying in Safari and the PWA. The owner's decision, relayed by the dashboard session; proposal D59(d), experiment E35. Built in the terminal phase, nothing now |

| D11 | App structure | (a) one web view showing the whole dashboard (as built in section 10); (b) five native tabs, each a focused screen | **(b), the owner's decision** (section 11). More holds Accounts & Usage and Settings; Conversations was removed on 2026-12-06 (owner decision) |
| D12 | Where the tabs and controls sit on the folded Duo | (a) a native `TabView`, which iOS itself places in the right-side system bar (measured in section 11); (b) a custom trailing rail beside the bar; (c) force the standard bottom tab bar | **(a)**. The system does it with no custom code; (b) is not needed |
| D13 | Tab content | (a) one web view per tab, each on its own dashboard route; (b) native screens | **(a)** for Machines, Pipeline, Mission Graph, Terminal and Accounts. Settings stays native. Conversations (`/view/conversations`) was dropped on 2026-12-06 (owner decision). I will say first if a tab ever needs to go native |

## 11. Amendment 2: five tabs, one focused screen each (owner's decision, relayed by the dashboard session)

The owner wants no single crowded surface and no long scrolling. Each area gets its own screen:

| Tab | Content | Route |
|---|---|---|
| **Machines** | Machine resources and processes, with Overview, Network and Accounts & usage views chosen by the fragment (`#network`, `#accounts`); links to `/view/network` and `/view/accounts` open this tab on that view (owner decisions, 2026-12-08 and 2026-12-09) | `/view/machines` |
| **Pipeline** | Event bus and the Plan, Build, Review, Merge and Approval columns | `/view/pipeline` |
| **Mission Graph** | One screen with the Tree / Ring switch (Command Tree / Signal Matrix); each graph uses the full screen | `/view/graph` |
| **Terminal** | Terminal access (terminal phase; D10 step-up) | `/view/terminal` |
| **More** | Settings (native) only; Accounts & usage moved into the Machines tab on 2026-12-09 (owner decision). Conversations was dropped on 2026-12-06 (owner decision) | — |

**How the shell changes (after approval, and after D12):**
- **Tabs.** A native SwiftUI `TabView` built with the `Tab` API. Each web tab hosts its own `WKWebView`, created the first time the tab opens and then kept, so switching tabs keeps scroll position and terminal state.
- **Shared session.** All tabs share one website data store, so one cookie or pairing covers every tab.
- **Per-tab behaviour.** Each tab has its own pull to refresh and its own reload-on-return (D4); a hidden tab that went stale reloads when it is next shown. One offline or rejected screen covers whichever tab is visible.
- **Routes.** The request URL for each tab is the base address plus the tab's route, with `k=` added if a key is set. A same-origin link to another tab's route switches to that tab instead of loading it in place. Everything in section 3 still applies.
- **Settings access.** Settings moves into More. The two-finger long press and the Home-screen quick action stay (D5).
- **Before the routes exist.** Until the dashboard serves `/view/*`, Debug builds can point every tab at the prototype for layout checks.

**Spike for D12: can the tabs live in the Duo's right-side bar?**
- **What we know.** Safari puts its controls (back, reader, new tab, tab switcher) in that bar on the folded Duo. No documented API for third-party apps does this; only the visibility of `ToolbarPlacement.statusBar` is documented.
- **What I test.** A throwaway SwiftUI app outside this repository, on my own simulator "iPhone Duo (Lab Ops)", not the shared one:
  - a `TabView` built with `Tab`, both plain and with `.tabViewStyle(.sidebarAdaptable)`;
  - toolbar items in the main toolbar placements, plus `ToolbarPlacement.statusBar`;
  - closed, half-open and open postures, in portrait and landscape.
- **What I report.** Screenshots of where iOS puts the tabs and the toolbar items in each case. The simulator ends in the closed posture.
- **If iOS does not place them in the bar.** I propose fallbacks built from native controls and bring them to the owner before building one. The main one is a trailing vertical rail next to the system bar: safe-area aware, never overlapping it, shown only when the trailing edge carries a vertical bar inset.

**Spike result (2026-12-06): iOS puts a native `TabView` in the Duo's side bar by itself.**

Tested with a throwaway five-tab SwiftUI app (`Tab` API; toolbar items in `.topBarLeading`, `.topBarTrailing` and `.bottomBar`) on "iPhone Duo (Lab Ops)", iOS 27.2. Screenshots are in the shared notes folder, `lab-ops-duo-tabs-spike/`.

| Posture | Orientation | Tabs | Toolbar items | Content area |
|---|---|---|---|---|
| Closed | Portrait | **In the right-side system bar**, a vertical capsule below the clock | **In the bar too**, as separate buttons above the tabs (back, reload, share) | 382×562; inset right 84 |
| Closed | Landscape | In the system bar, now on the left | Folded into one "…" overflow button in the bar | 594×350; inset left 84 |
| Open / half-open | Portrait | Standard floating bottom tab bar, with labels | Top bar (back, reload); the `.bottomBar` item is hidden while the tab bar shows | 669×786 |
| Open / half-open | Landscape | **In the right-side system bar** | In the bar (back, reload, share) | 867×553; inset right 84 |

- `.tabViewStyle(.sidebarAdaptable)` behaves the same as the default style on this phone.
- The navigation title stays at the top left in every posture.

**What this means for the build:**
- Use the native `TabView` with the `Tab` API, and no custom rail. The system handles fold, unfold and rotation.
- Put per-screen actions (reload, Settings) in `.topBarTrailing` or `.primaryAction`, never `.bottomBar`, which disappears when the tab bar is at the bottom.
- Keep them to two or three per screen: folded landscape collapses them into "…".
- Each tab's web view sits inside the content area the system leaves, so the web view's safe-area behaviour (section 4) applies unchanged.

**Five-tab build: results (2026-12-06).**
- **Structure.** `AppModel` (server, tabs, Settings) with one `WebPane` per route, each holding its own `WKWebView`. All panes share one website data store. Web tabs have no navigation bar, so each page gets the full height. More is a native list: Accounts & Usage as a web screen, and Settings. (Conversations was removed on 2026-12-06.)
- **Tests.** 39 unit tests pass, including 9 new route tests: route paths and tabs, per-route URLs with the key, base addresses with and without a sub-path, single-page mode, and link-to-route detection.
- **Checked against a local per-route test site on the Duo simulator:**
  - Each tab loads its own `/view/<name>`.
  - A link to another view switches tabs and keeps its query (`/view/graph/?mode=ring`).
  - A link to `/view/accounts` opens More → Accounts & Usage.
  - Switching back to a tab keeps its page, with no reload.
- **Postures.**
  - Folded: the tabs sit in the right-side bar in portrait and in the left-side bar in landscape. The More back button sits in the bar too.
  - Unfolded landscape: tabs are in the right-side bar.
  - Unfolded portrait: the standard bottom tab bar.
  - No page reloaded across fold, unfold or rotation.
- **Single-page addresses.** An address that names a page, such as the workshop prototype, shows that page on every tab, so layout checks still work before the dashboard serves `/view/*`.
- **GitHub.** The repo is on GitHub with one clean commit, authored with a noreply identity. A local pre-push hook blocks personal details and secrets.

## 10. Results (2026-12-06)

Built and checked on a dedicated simulator, "iPhone Duo (Lab Ops)" (iOS 27.2). It was created because another session was using the original Duo simulator.

- **Unit tests:** 30 Swift Testing tests pass on the Duo and on the iPhone 18 Pro simulators. They cover address checks, request URL and key, link rules, error mapping, the return rule and the Keychain. Simulator builds use local ad-hoc signing (`CODE_SIGN_IDENTITY=-`), because the Keychain needs an entitlement that an unsigned build lacks.
- **Duo postures, using the safe-area probe page:**

  | Posture | Orientation | Viewport | Insets (top/right/bottom/left) |
  |---|---|---|---|
  | Closed | Portrait | 466×678 | 0 / 84 / 34 / 0 |
  | Closed | Landscape | 678×466 | 0 / 0 / 34 / 84 |
  | Open | Portrait | 669×951 | 82 / 0 / 34 / 0 |
  | Open | Landscape | 951×669 | 0 / 84 / 34 / 0 |
  | Half-open | Portrait | 669×951 | 82 / 0 / 34 / 0 |
  | Half-open | Landscape | 951×669 | 0 / 84 / 34 / 0 |

  - Edge-to-edge mode: each edge's own inset reaches `env()`.
  - Inside-safe-area mode (the default): the page sees zero insets (folded portrait viewport 382×644).
  - The page was never reloaded across these changes; its load time stayed the same.
  - The workshop prototype also lays out correctly in every posture, inside the safe area.
- **Behaviour:** all checked against a local test page.
  - Pull to refresh reloads the page.
  - Returning within 30 s keeps the page; after 37 s it reloads.
  - External links and `target=_blank` open in Safari.
  - A 404 shows the rejected screen, with the host and no key.
  - A stopped server shows the offline screen, and Retry recovers.
  - Two-finger long press opens Settings.
  - The address persists in the Keychain across relaunch.
  - The keyboard scrolls a focused field into view, and the web view keeps its size.
- **Fixed during verification:** pull to refresh did nothing at first. A refresh control sends `.valueChanged`, not the primary action. The spinner is now light grey, so it shows on the dark background.
- **Signing:**
  - A Release build for `generic/platform=iOS` signs automatically with the owner's Apple Development identity and the team's existing wildcard profile.
  - There are no entitlements, so no portal change was needed (D7 not triggered).
  - The real bundle ID comes from the gitignored local xcconfig.
  - Release has no ATS exception and no probe page.
- **Not verified yet:**
  - the live dashboard over HTTPS on the Delta (it does not exist yet);
  - a run on the physical iPhone Duo;
  - the Home-screen "Settings" quick action (declared and wired, not exercised in the simulator);
  - TestFlight.
