# Upstream Rebase Plan: 2026-06-22

This note captures the state of the local zones/window-state stack relative to
`upstream` and lays out a practical plan for rebasing it later.

If you run these commands through Codex in this repo, prepend `rtk` to shell
commands per local agent instructions.

## Summary

- As of `2026-06-22`, the stack is based on `main@origin = mspkunmp 63e0976b`.
- At the time of the probe, `main@upstream = kstzwxnt 6e4a2d2c`.
- Upstream had moved by 31 commits.
- A trial rebase in a disposable colocated clone conflicted in all 20 commits in
  the stack from `kukzvqnz` through `window-state`.
- Treat this as a planned integration pass, not a quick rebase.

## Stack Shape

Feature line from oldest to newest at the time of the probe:

1. `kukzvqnz` `feat: introduce named zones for widescreen monitors`
2. `qyplmotr` `feat: add stack layout for tiling containers`
3. `uxsunmzo` `feat: add per-zone insertion policy`
4. `rrssywxr` `feat: centralize runtime window placement`
5. `xpuxtrrt` `feat: add declarative app-to-zone routing`
6. `vxrqmsnt` `feat: add zone-memory inspection and reset commands`
7. `qzrnwlls` `feat: add zone routing observability`
8. `ukmumyln` `feat: complete zone query and event surfaces`
9. `pmwnrpzo` `feat: add move-floating-to-zone command`
10. `onpvuktt` `feat: add monitor profiles and workspace snapshots`
11. `lpznvmkn` `feat: add zone-preset save and export commands`
12. `xwzxrmlr` `feat: support hyper and meh modifier aliases in bindings`
13. `qnkrkwzw` `feat: show zone state in the menu bar`
14. `wouwmzkr` `feat: add local telemetry logging for dogfooding`
15. `wpsnmkzu` `meeting mode: reversible meeting layout overlay`
16. `vxyqkmll` `record-window-detected: generate on-window-detected rules from recent manual actions`
17. `wsvkswux` `telemetry: capture zone geometry snapshots`
18. `wkkuuzwq` `zones: rebuild active zones when monitor geometry changes`
19. `mwyykvql` `agents: add repo-local jujutsu skill`
20. `vwtnlqyu` `window-state: restore state after minimize`

## Important Cleanup Decisions Before the Real Rebase

Decide these before spending time on conflict resolution:

- Whether `mwyykvql` should survive at all.
  `agents: add repo-local jujutsu skill` looks local-only and is unlikely to
  belong in an upstream-facing stack.
- Whether `.serena/.gitignore` and `.serena/project.yml` should stay in
  `window-state`.
  They are currently part of the `window-state` working-copy change and will
  create unnecessary noise if the goal is an upstream PR.
- Whether preserving all 20 commit boundaries is worth the conflict cost.
  If not, it may be better to re-land the work as a smaller number of logical
  commits after the substrate conflicts are understood.

## Probe Findings

The trial rebase was done in a disposable colocated clone rather than a `jj
workspace`, because a workspace shares the same store and would rewrite the live
stack during the experiment.

Observed conflict scale:

- 20 conflicted commits after rebase
- 7 conflicted paths in the duplicated root commit
- 20 conflicted paths in a middle stack commit (`events-and-queries`)
- 28 conflicted paths in the duplicated tip commit (`window-state`)

This was not a single easy ancestor conflict. The same broad subsystem changes
recurred through the stack.

## Main Conflict Surfaces

The heaviest collisions were in these areas:

- Command execution substrate:
  `Sources/AppBundle/command/Command.swift`,
  `Sources/AppBundle/command/CmdEnv.swift`,
  `Sources/AppBundle/command/format.swift`
- Config model and parser:
  `Sources/AppBundle/config/Config.swift`,
  `Sources/AppBundle/config/parseConfig.swift`,
  `Sources/AppBundle/config/HotkeyBinding.swift`
- Runtime focus / callbacks / subscriptions:
  `Sources/AppBundle/focus.swift`,
  `Sources/AppBundle/server.swift`,
  `Sources/AppBundle/subscriptions.swift`,
  `Sources/AppBundle/initAppBundle.swift`
- Reload / startup behavior:
  `Sources/AppBundle/command/impl/ReloadConfigCommand.swift`
- Window and layout behavior:
  `Sources/AppBundle/tree/MacWindow.swift`,
  `Sources/AppBundle/model/AxUiElementWindowType.swift`,
  `Sources/AppBundle/normalizeLayoutReason.swift`,
  `Sources/AppBundle/command/impl/LayoutCommand.swift`,
  `Sources/AppBundle/command/impl/MoveNodeToWorkspaceCommand.swift`
- CLI schema / generated command surfaces:
  `Sources/Common/cmdArgs/cmdArgsManifest.swift`,
  `Sources/Common/cmdHelpGenerated.swift`,
  `grammar/commands-bnf-grammar.txt`,
  `docs/commands.adoc`,
  `docs/aerospace-layout.adoc`

Interpretation:

- Upstream changed the command/config/callback substrate.
- The local stack also changed the same substrate for zones, query/event
  surfaces, telemetry, monitor profiles, and window-state restore behavior.
- This is a semantic merge, not a mostly mechanical rename or doc regeneration.

## Recommended Workflow For the Real Rebase

### 1. Re-run the baseline check

- `jj git fetch --remote upstream`
- confirm the new `main@upstream`
- confirm the current stack root and tip
- re-check whether local-only commits or files should be split out first

Do not assume the 31-commit upstream delta is still current.

### 2. Use a disposable colocated clone for the first real pass

Prefer a throwaway clone over a `jj workspace`:

```bash
PROBE=$(mktemp -d /private/tmp/AeroSpace-rebase.XXXXXX)
jj git clone --colocate /path/to/AeroSpace "$PROBE/repo"
cd "$PROBE/repo"
jj git fetch --remote origin
jj git fetch --remote upstream
```

If the goal is just another rehearsal, duplicate the stack first and rebase the
duplicate. If the goal is the real rewrite, perform it in the main repo only
after the cleanup decisions above are settled.

### 3. Rebase from the oldest stack commit

The stack root to move is:

- `kukzvqnz` `feat: introduce named zones for widescreen monitors`

The destination is:

- `main@upstream`

Use:

```bash
jj rebase -s kukzvqnz -d main@upstream
```

If rehearsing on a duplicated copy, use the duplicated root change ID instead.

### 4. Resolve from oldest conflicted commit to newest

Do not start at the tip.

Resolve the first conflicted ancestor, verify it, then let the resolution
propagate forward. In the probe, the oldest conflicting work started
immediately at the duplicated root commit.

General loop:

1. `jj log -r 'conflicts() ~ ::conflicts()-'`
2. `jj edit <oldest-conflicted-change>`
3. `jj resolve --list`
4. edit conflict markers directly
5. `jj st`
6. `git grep -E '^(<{7}|>{7}|%{7}|\\+{7})'`
7. run targeted tests
8. move to the next oldest conflicted change

### 5. Resolve in subsystem order

A good order for this stack:

1. Command/config substrate
   `Command.swift`, `CmdEnv.swift`, `format.swift`, `Config.swift`,
   `parseConfig.swift`, `ReloadConfigCommand.swift`,
   `cmdArgsManifest.swift`
2. Focus / callback / subscription runtime
   `focus.swift`, `server.swift`, `subscriptions.swift`,
   `initAppBundle.swift`
3. Zone and window runtime
   `MacWindow.swift`, `normalizeLayoutReason.swift`,
   `MoveNodeToWorkspaceCommand.swift`, `LayoutCommand.swift`,
   `AxUiElementWindowType.swift`
4. Generated and doc surfaces
   `cmdHelpGenerated.swift`, `grammar/commands-bnf-grammar.txt`,
   `docs/commands.adoc`, `docs/aerospace-layout.adoc`
5. Remaining tests and feature-specific cleanup

Reason:

- upstream and local work both touched the substrate first
- if the substrate is wrong, later zone/window resolutions will be noisier
- generated files and docs should be resolved only after the runtime shape is
  correct

### 6. Use targeted tests during the merge, then full suite at the end

Suggested checkpoints:

- `swift test --filter ConfigTest`
- `swift test --filter ListWindowsTest`
- `swift test --filter LayoutCommandTest`
- `swift test --filter HotkeyFocusSyncTest`
- `swift test --filter ZoneFallbackOnLaptopTest`
- `swift test --filter WorkspaceSnapshotCommandTest`
- final: `swift test`

The exact useful subset may change once the first batch of conflicts is known.

### 7. Re-check bookmark state after the history rewrite

This stack has multiple bookmarks embedded inside it:

- `upstream-zones-core`
- `upstream-zones-stack`
- `upstream-zones-insertion-policy`
- `upstream-placement-pipeline`
- `upstream-app-routing`
- `zone-memory`
- `zone-routing-observability`
- `events-and-queries`
- `move-floating-to-zone`
- `monitor-profiles-and-snapshots`
- `zone-preset-persistence`
- `meeting-mode`
- `window-state`

After the rewrite:

- verify which bookmarks still belong
- verify each bookmark points where expected
- expect remote pushes to be rewrite-style updates

## Decision Gate

If the first conflict pass shows that preserving every historical boundary is
too expensive, stop and consider a smaller reland plan:

- keep the substrate changes in one or two commits
- keep zone runtime in one or two commits
- keep `window-state` as a final focused commit
- drop or separate local-only commits and tooling files

That approach may be substantially cheaper than preserving the full 20-commit
history onto a changed upstream substrate.

## Minimal Resume Checklist

When returning to this later:

1. fetch `upstream`
2. refresh `main@upstream` and count the delta from the old base
3. decide whether `agents` and `.serena` stay
4. choose disposable clone vs. live rewrite
5. rebase from `kukzvqnz`
6. resolve oldest-first, substrate-first
7. run targeted tests, then full `swift test`
8. verify bookmarks before push
