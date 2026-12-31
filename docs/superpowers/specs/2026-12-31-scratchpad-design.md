# Scratchpad: native hidden scratchpad windows and commands

Status: approved design (AeroSpace-9s8.1, Dec 31 2026)
Scope: first slice of epic AeroSpace-9s8 (stage & scratchpad work-mode layouts)

## Why

Slack is a peeker app (144-194 opens/day, median visit ~18.6 s, 65% of visits under 30 s). It
currently sits pinned in the left zone (26% of a 5120 px monitor) all day, though that zone
receives only 18-29% of zone-focus events in dev weeks. The goal is to make Slack hidden by
default during dev work and summonable on demand; later it will be visible in comm/meeting
stages.

This slice implements an i3/Sway-style scratchpad natively in the AeroSpace fork: no real
workspace is exposed, no exec-on-workspace-change hook is needed, and there are no IPC races.
The related `aerospace-scratchpad` extension (hidden `.scratchpad` workspace + workspace-change
hook) is reference for semantics only; its approach is not copied.

## Goals

- Listed apps' floating windows are scratchpad members and can be hidden from view, then
  summoned back exactly where the user left them.
- Dock click, notification and Cmd-Tab (native activation) summon a hidden scratchpad window
  into the current workspace on the focused monitor instead of switching to a hidden workspace.
- No observable scratchpad workspace: excluded from `list-workspaces`, `persistent-workspaces`,
  workspace-back-and-forth / stub reuse, focus history, `exec-on-workspace-change`, and zone
  container creation.
- Zone memory and app routing are never modified by hiding/showing.
- Membership, hidden state and per-window positions survive an AeroSpace restart in the same
  login; per-app fallback positions survive a reboot.
- Quitting or disabling AeroSpace brings every scratchpad window back on screen.
- Telemetry covers move/show/hide with app bundle id, window id and origin.

## Non-goals

- No "cycle" command, no "show all", and no "move all floating" in v1.
- No stage snapshots, per-stage placement, shared windows, or title-matched app routing (later
  slices).
- No changing a window's tiled/floating state or position policy: the scratchpad never picks a
  position and never converts tiled <-> floating.
- No default/centered placement for a window with a known position.
- No special handling of a popped-out Slack huddle window in v1 (it behaves like any other
  Slack floating window).
- No new macOS feature to hide the window at the OS level; hidden windows are parked/unparked by
  AeroSpace in its own tree.

## Anti-goals (what would make this a failure even if it technically works)

- A scratchpad workspace name appearing in `list-workspaces`, `on-focus-changed`, wallpaper
  hooks, or zone containers.
- Losing the ultrawide position because a clamp on the laptop setup overwrote it.
- Losing hidden state or recording AeroSpace's own parking as a user move.
- Hiding a window through `move-node-to-zone` and rewriting ZoneMemory / app routing.
- Focus silently dropping to nothing after hide, so the next summon is missed.

## Constraints

- Implemented inside the AeroSpace fork under `main/`; the AeroSpace-qsq fix
  (`clampFloatingWindowRect` in `Sources/AppBundle/layout/floatingWindowGeometry.swift`,
  usable-area handling) is present and must be used.
- Source changes must pass `./test.sh` (build, swift tests, periphery, format, lint, generate;
  generated files must be committed).
- Config bundle ids come from telemetry, as quoted in the beads comments.
- The world file is `/tmp/<appId>-<user>.world.json` (cleared on reboot, consumed on load);
  durable state lives under `~/Library/Application Support/AeroSpace/`.

## Decisions (settled with the user, Dec 31 2026)

1. **Floating windows only.** A tiled window cannot go to the scratchpad; the user floats and
   places it first. The scratchpad never picks a position or changes a window's tiled/floating
   state. `scratchpad move` on a tiled window refuses (leaves it alone; focus unchanged is
   fine).
2. **A window returns where the user left it.** No default or centering.
3. **Membership is per window.** For apps listed in `[scratchpad] apps` in config, all their
   floating windows are members automatically, including newly created ones. Listed apps launch
   and show normally until hidden. Other apps (e.g. TextEdit) include only windows sent with
   `scratchpad move` (which acts on the focused window).
4. **One binding per app, acting on all its member windows together.** Toggle: if any member is
   hidden -> show the hidden members (leave shown ones as they are); else if no member is
   focused -> focus the most recent shown member; else hide all members. `toggle` only acts on
   existing act-able members; windows are added with `scratchpad move` (there is no TextEdit
   shortcut) and removed with `scratchpad remove`. Toggle on an app with no act-able members but
   a tiled window focuses that tiled window, never hides or converts it. Showing one app leaves
   other apps' scratchpad windows as they are.
5. **Native activation (Dock click, notification, Cmd-Tab).** Summon only when the app has no
   visible window (tiled or floating); then summon **all** its hidden members into the focused
   workspace. If it has a visible window, leave hidden ones hidden; if macOS focuses a hidden
   one anyway, move focus to the visible window. Do not summon when focus jumps to a hidden
   window only because another window was just closed. No "cycle" command in v1.
6. **Positions**:
   - **Per window while the window exists** (in memory, keyed by window id): showing several
     windows of one app puts each back where it was; no cascade.
   - **Per app per screen setup** in a durable file as fallback for a new window / after a
     reboot. Keyed by the **whole monitor set** (all monitors' sizes, sorted) -> bundle id ->
     rect associated with the monitor it was saved on.
   - **Show always goes to the focused monitor**: use the position saved for that monitor in
     this setup; otherwise carry over the relative position from the saved monitor to the
     focused monitor and clamp with `clampFloatingWindowRect`, without overwriting the original
     entry. First time on a setup with no entry at all: carry over from another setup the same
     way. A clamped laptop position must not overwrite the ultrawide one.
   - Capture the user's moves/resizes of **visible** member windows (update per-window position
     and the per-app entry for the current profile), never AeroSpace's own clamping or
     parking. Restore the saved position when that screen setup returns.
   - Hidden windows are re-parked correctly after unplug, without touching saved positions.
7. **Quitting or disabling AeroSpace brings every scratchpad window back on screen.** This
   unhide must not erase hidden state and must not count as a user move.
8. **After hiding, move native focus to another window explicitly**, or the next summon can be
   missed (`updateFocusCache` only acts when the focused window id changes).
9. Handle any number of apps; tests include two apps and several windows of one app.
10. **Persistence (user change, approved):** each member window's position is stored in the
    persisted world as well; after quitting and restarting AeroSpace (same login), hidden
    windows stay hidden and each comes back to its own position. Hidden membership and
    explicit (hand-added) membership are persisted. Hand-added membership is by window id and
    is not expected to survive a reboot. Positions (per-app fallback) survive a reboot.
11. **Hidden area container:** one global container (like `macosMinimizedWindowsContainer`),
    not a child of `Monitor`, because `rearrangeMonitors()` treats monitor children other than
    the workspaces container as illegal when a monitor goes away. Showing goes to the focused
    monitor.
12. **Config** for automatic membership:

    ```toml
    [scratchpad]
    apps = [
      'com.tinyspeck.slackmacgap',  # Slack
      'com.apple.MobileSMS',        # Messages
      'com.edisonmail.edisonmail',  # email
      'com.cron.electron',          # calendar
      'com.granola.app',            # Granola
    ]
    ```

    TextEdit (`com.apple.TextEdit`) is deliberately not listed.

13. **Hotkeys — config only.** No key binding is hard-coded in the app: the app only provides the
    `scratchpad` commands, and the bindings live in the user's AeroSpace config
    (`~/.config/aerospace/aerospace.toml`, `[mode.main.binding]`), which we update. Proposed
    bindings (all free in the current config; `hyper` = option+control+command+shift, so
    `hyper-shift-*` collides and is not used):

    - `hyper-s` = `scratchpad toggle com.tinyspeck.slackmacgap` (Slack)
    - `hyper-i` = `scratchpad toggle com.apple.MobileSMS` (Messages)
    - `hyper-r` = `scratchpad toggle com.edisonmail.edisonmail` (email)
    - `hyper-k` = `scratchpad toggle com.cron.electron` (calendar)
    - `hyper-g` = `scratchpad toggle com.granola.app` (Granola)
    - `hyper-x` = `scratchpad move` (hide the focused floating window and make it a member;
      this is how unlisted apps enter)
    - `hyper-z` = `scratchpad hide --all` (hide every currently shown member; adds no members)
    - `hyper-u` = `scratchpad remove` (take the focused window out of the scratchpad)
    - No TextEdit toggle shortcut.

14. **Commands** (bundle-id matching, no app-name regex):

    - `scratchpad move [<bundle-id>]` — hide. Without bundle id: the focused floating window
      (hand-added membership). With bundle id: act on that app's members. Refuses tiled. On a
      previously removed window, `move` clears its exclusion and makes it a member again.
    - `scratchpad show <bundle-id>` — show + focus. A shown member on another workspace is
      moved to the focused workspace and monitor; never switch workspaces.
    - `scratchpad toggle <bundle-id>` — any member hidden -> show the hidden ones; else none
      focused -> focus the most recent shown member; else hide all. Only acts on existing
      members; an app with no act-able members but a tiled window gets that tiled window
      focused (never hidden or converted). Cross-workspace shown members move to the focused
      workspace and monitor; never switch workspaces.
    - `scratchpad summon <bundle-id>` — always show, never hide. Same focused-workspace/monitor
      rule for a shown member on another workspace.
    - `scratchpad list` — list members (membership, hidden/shown).
    - `scratchpad hide --all` — hide every member window that is currently showing; adds no new
      members; afterwards move focus to a non-scratchpad window. Bound to `hyper-z`.
    - `scratchpad remove` — takes the focused window out of the scratchpad (clears its
      explicit-member flag, leaves it visible where it is). For a listed app's floating window,
      it stays excluded for as long as that window exists. Bound to `hyper-u`.

15. **Telemetry**: `scratchpad.moved` / `scratchpad.shown` / `scratchpad.hidden` with payload
    `{appBundleId, windowId, origin}`, `origin` in `{hotkey, cli, dock, toggle, summon}`.
    `env.commandSource` for CLI/hotkey; native activation for dock (`dock`).

## How it fits the existing code

- **Global container**: add a singleton scratchpad container alongside
  `macosMinimizedWindowsContainer` in `Sources/AppBundle/tree/shimContainers.swift`, with its
  own `TreeNodeCases` / parent-relation cases (like the minimized container). Hidden windows
  are bound floating into it (so they stay out of `Workspace.all` and zone containers).
- **Exclusions**: ensure the scratchpad container is never enumerated by
  `ListWorkspacesCommand`, `WorkspaceBackAndForthCommand`, `ZonePresetCommand`
  (`ensureZoneContainers` loops), `WorkspacesContainerEx.getStubWorkspace` /
  `isEffectivelyEmpty`, `Workspace.all` / `garbageCollectUnusedWorkspaces`, and that no
  `exec-on-workspace-change` / `onWorkspaceChanged` fires for it.
- **Show/hide**: showing binds the window floating into the focused workspace on the focused
  monitor and applies its remembered rect (per-window, else per-app profile entry, else
  clamped fallback), then focuses it; hiding captures the current frame into the per-window
  position + per-app/current-profile entry (only for a user-origin move/hide) and moves the
  window into the hidden container, then explicitly focuses another window.
- **Move capture**: observe user-initiated frame changes of visible member windows (not
  AeroSpace's clamping/parking) and record them. Must handle monitor-profile transitions: on
  profile change, restore each visible member's saved position for that profile (clamped if
  missing/different setup) and re-park hidden windows in the global container without touching
  saved positions.
- **Native activation interception**: in `focus.swift` / `getNativeFocusedWindow.swift` /
  `focusCache.swift`, a native activation of a hidden member summons it into the focused
  workspace instead of revealing a hidden area; never emit focus-changed with a scratchpad
  workspace name. `GlobalObserver.swift` handles `didActivateApplication` etc.; make sure the
  summon path is not racing with refresh.
- **Persistence**:
  - `PersistedWorld.currentVersion` 1 -> 2.
  - `PersistedMonitor` (or world-level): hidden member windows (`PersistedWindow`), and each
    member's own position (rect) in the world; plus explicit-member ids for visible
    hand-added members. On restore, hidden windows bind floating into the global scratchpad
    container and stay hidden; each restores its own position; visible explicit members bind
    as floating normally. Listed-app members are re-derived from config.
  - Durable `scratchpad.json` in Application Support (same pattern as `ZoneMemory.swift`):
    profile key -> bundle id -> rect. Fallback only.
  - `WorkspaceSnapshotCommand` excludes scratchpad windows.
  - Quit/disable unhides all scratchpad windows onto the screen without erasing hidden state
    or counting as a user move: persist the world / saved hidden state and positions first, then
    unhide for display only, so the next start restores the windows hidden at their positions.
- **Config parsing**: `Config.scratchpad.apps` in `Config.swift` + `parseConfig.swift`; default
  config example updated if needed.
- **Command plumbing**: add kinds to `Sources/Common/cmdArgs/cmdArgsManifest.swift` +
  `Sources/Common/cmdArgs/impl/ScratchpadCmdArgs.swift`; wire `cmdManifest.swift` to a
  `ScratchpadCommand`; docs `docs/aerospace-scratchpad.adoc` + `docs/commands.adoc`; run
  `./generate.sh`.
- **Telemetry**: `Telemetry.swift` event names/payloads as above.
- **Quit/disable**: hook into the shutdown/disable paths to unhide all windows.

## Tests

- `scratchpad move` refuses tiled windows (leaves them tiled, same position).
- hide/show/toggle/summon/list semantics including toggle state machine and "toggle only acts
  on existing members".
- Two apps at once; several windows of one app; per-window positions restored (no cascade).
- Native activation of a hidden member summons all hidden members when the app has no visible
  window (no workspace switch observable); with a visible window, hidden ones stay hidden and
  focus lands on the visible window; closing another window doesn't summon.
- Restart persistence: hidden windows stay hidden and each restores its own position; test
  with two TextEdit windows across a restart.
- Quit/disable unhide brings windows back; hidden state and positions are not erased (restart
  still restores hidden).
- Exclusions: not in `list-workspaces`, no zone containers, ZoneMemory unchanged after
  hide/show.
- User move capture updates saved positions; AeroSpace clamping/parking does not.
- `scratchpad hide --all` hides only currently shown members (no new members), and moves focus
  to a non-scratchpad window.
- `scratchpad remove` takes the focused window out of the scratchpad: clears an explicit-member
  flag, leaves a shown window visible in place, and keeps a listed app's floating window
  excluded for the rest of that window's lifetime (including across restart). `scratchpad move`
  on a removed window clears the exclusion and makes it a member again (covered by a
  remove-then-move test).
- Toggle on an app with no act-able members but a tiled window focuses the tiled window and
  leaves it tiled (no hide, no conversion).
- show/toggle/summon on a shown member sitting on another workspace moves it to the focused
  workspace and monitor, without switching workspaces.
- Telemetry payloads carry appBundleId and origin.

## Clarifications from builder check

- Per-window position is stored per screen setup too: after a setup change clamps/restores a
  window, hiding it records only the current setup's per-window and per-app entry; returning
  to the original setup uses its own entry.
- A "user move" is any explicit user-originated frame change of a visible member: drag/resize,
  native zoom, or an explicit AeroSpace command targeting the window. Profile-change
  restores, clamping, and hidden-window parking are never recorded.
- Telemetry `origin` is the channel that caused the change: `hotkey` / `cli` for `move`,
  `toggle` for `toggle`, `summon` for `summon`, `dock` for native activation (Dock click,
  notification, Cmd-Tab).
- Toggle: if any member is hidden -> show all hidden members (leave shown ones as they are);
  else if no member is focused -> focus the most recent shown member; else hide all members.
  With no act-able members but a tiled window of the app, toggle focuses the tiled window.
- Show/toggle/summon on a shown member on another workspace moves it to the focused workspace
  and monitor; never switch workspaces.
- Disable unhides for display only and keeps hidden state in memory; re-enabling re-parks the
  hidden members. Quit works as decision 7 + persistence.
- Effective membership = (listed app AND floating) OR (explicitly added AND floating). A
  window that stops being floating drops out of the act-able member set; a listed window that
  floats again resumes automatically (an explicit member keeps its flag). `scratchpad remove`
  clears an explicit flag and marks a listed app's window excluded for that window's lifetime
  (persisted with the world while the window exists).
- When the current setup has no entry saved for the focused monitor, carry over the relative
  position from the saved monitor (or from another setup's most recently updated entry) onto
  the focused monitor and clamp, never overwriting the source entry.

## What is left to the builder

- Exact mechanism for observing user moves/resizes of visible floating member windows,
  provided it never records AeroSpace's own clamp/park operations.
- Exact storage shape for world v2 (per-monitor vs world-level lists) and how to keep the
  world restore path backward-compatible / non-crashing when an old v1 file exists (a version
  mismatch already discards it).
- How to structure the unhide-on-quit/disable hook without affecting the normal restore path.
- Details of `scratchpad list` output format (plain text/tabular is fine).
- Any helper naming and wiring consistent with existing command conventions.
