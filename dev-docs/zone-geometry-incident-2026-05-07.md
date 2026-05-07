# Zone Geometry Incident: 2026-05-07

## Summary

This note captures an investigation into a live AeroSpace bug where tiled windows were placed in the wrong physical locations even though AeroSpace's logical zone assignments looked correct.

The key symptom was:

- AeroSpace said a window was in zone `left` or `center`
- the actual window was rendered in a much smaller area on the right half of the screen
- the problem affected all workspaces
- floating windows could still be manually dragged correctly, which strongly suggested AeroSpace's tiling geometry was wrong rather than macOS itself

The strongest internal signal was:

- AeroSpace reported the monitor width as `5120`
- active zone weights summed to about `2560`
- tiled windows behaved as if layout was happening against that smaller width

In practice, AeroSpace had stale zone geometry.

## User-visible behavior

Observed on `2026-05-07` on monitor `AG493UG7R4`.

What the user saw:

- Slack appeared to be "in the left zone" logically, but physically sat in a small slice on the right half of the monitor
- moving Slack between zones with hotkeys moved it among several small, compressed regions on the right side
- the issue was present across workspaces, not just one window
- dragging floating windows manually worked, which argued against a global macOS display-coordinate failure

After restarting AeroSpace, the state returned to normal. That strongly suggests the bug was an AeroSpace runtime stale-state problem rather than an OS-level monitor arrangement issue.

## Most important live evidence

### 1. Logical zones from the running app

Command:

```bash
aerospace list-zones --json
```

Representative output from the bad state for workspace `1`:

- monitor name: `AG493UG7R4`
- visible width: `5120`
- `left` zone width: `936.4957599478146`
- `center` zone width: `3024.0396607958246`
- `right` zone width: `1159.4645792563604`

So the running app claimed the workspace was on a 5120-wide monitor.

### 2. Logical window assignments from the running app

Command:

```bash
aerospace list-windows --workspace focused --format '%{window-id} | %{app-name} | %{window-zone} | %{window-parent-container-layout} | %{window-title}'
```

Representative output:

- `64 | Slack | left | stack | ...`
- `26537 | Dia | center | stack | ...`

So AeroSpace believed Slack and Dia were tiled in the expected zones.

### 3. Actual AX frames from the running app

Command:

```bash
aerospace debug-windows --window-id 64
aerospace debug-windows --window-id 26537
```

Important frames from the bad state:

- Slack `64`: `x=2560 y=35 w=668 h=1318`
- Dia `26537`: `x=3028 y=35 w=1502 h=1318`

These did not line up with a 5120-wide workspace whose `left` zone started at `x=0`.

### 4. The critical mismatch

From `list-zones` in the bad state:

- zone weights were approximately:
  - `468.2478799739073`
  - `1512.0198303979123`
  - `579.7322896281802`
- those weights sum to about `2560`

But the same snapshot also said:

- `visible-width = 5120`

That is the core inconsistency.

The layout behavior matched the smaller total width. The introspection surface still advertised the larger monitor width.

## Conclusion

This was not a Sketchybar problem.

This was not primarily a mouse-drag problem.

This was not evidence that macOS itself had lost track of the display, because floating windows could still be positioned manually.

The best explanation is:

- AeroSpace kept active zone weights from an older or stale geometry state
- later logic still considered the workspace to be on a 5120-wide monitor
- commands such as `list-zones` recomputed theoretical zone rects using the current monitor width
- the actual live layout still reflected the stale zone widths

In short: **zone container weights and current monitor geometry drifted apart**.

## Why the old behavior was misleading

Before the fix, `list-zones` reported zone rects via `workspace.theoreticalZoneRect(...)`.

That function uses:

- current zone weights
- current monitor visible rect

If those are inconsistent, the computed rect can look "reasonable" while still not matching what the window manager actually applied earlier.

So the command surface could say:

- "zone left is at x=0..936"

even while the real tiled window on screen was sitting at `x=2560`.

## Code paths inspected

### Layout path

File:

- [Sources/AppBundle/layout/layoutRecursive.swift](/Users/jstegeman/Projects/_mine/AeroSpace/Sources/AppBundle/layout/layoutRecursive.swift:1)

Important detail:

- `Workspace.layoutWorkspace()` uses `workspaceMonitor.visibleRectPaddedByOuterGaps`
- tiled windows ultimately receive `window.setAxFrame(...)`

### Zone state and monitor assignment

File:

- [Sources/AppBundle/tree/Workspace.swift](/Users/jstegeman/Projects/_mine/AeroSpace/Sources/AppBundle/tree/Workspace.swift:1)

Important details:

- `workspaceMonitor` resolves from visible-workspace monitor assignment state
- `ensureZoneContainers(...)` previously rebuilt active zones only when forced
- active zones are created with absolute weights based on `monitor.visibleRect.width`

### Zone reporting

File:

- [Sources/AppBundle/command/impl/ListZonesCommand.swift](/Users/jstegeman/Projects/_mine/AeroSpace/Sources/AppBundle/command/impl/ListZonesCommand.swift:1)

Important detail:

- `snapshotZones(...)` used theoretical rects rather than the zone container's last applied layout rect

### Monitor geometry normalization

Files inspected:

- [Sources/AppBundle/model/Monitor.swift](/Users/jstegeman/Projects/_mine/AeroSpace/Sources/AppBundle/model/Monitor.swift:1)
- [Sources/AppBundle/model/Rect.swift](/Users/jstegeman/Projects/_mine/AeroSpace/Sources/AppBundle/model/Rect.swift:1)

This remained a suspected area at first, but the stronger evidence ended up pointing to stale zone widths, not a persistent x/y conversion bug.

## Patch applied

### 1. Revalidate zone geometry before workspace layout

File:

- [Sources/AppBundle/layout/layoutRecursive.swift](/Users/jstegeman/Projects/_mine/AeroSpace/Sources/AppBundle/layout/layoutRecursive.swift:4)

Change:

- `layoutWorkspace()` now calls `ensureZoneContainers(for: workspaceMonitor)` before computing the layout rect

Purpose:

- allows active zones to self-heal on the next layout pass if their geometry no longer matches the current monitor state

### 2. Rebuild active zones automatically when geometry is stale

File:

- [Sources/AppBundle/tree/Workspace.swift](/Users/jstegeman/Projects/_mine/AeroSpace/Sources/AppBundle/tree/Workspace.swift:366)

Change:

- added `zoneGeometryMatches(_ monitor: Monitor) -> Bool`
- `ensureZoneContainers(...)` now rebuilds active zones not only on `force`, but also when:
  - the active zone profile no longer matches the current monitor profile, or
  - the total active zone width no longer approximately matches the current monitor width

Current heuristic:

- compare total active zone weight to `monitor.visibleRectPaddedByOuterGaps.width`
- rebuild if outside a `0.9...1.1` ratio

Purpose:

- catches the exact bad state observed in this incident, where zones summed to ~2560 while the monitor width was 5120

### 3. Make zone inspection prefer actual applied rects

File:

- [Sources/AppBundle/command/impl/ListZonesCommand.swift](/Users/jstegeman/Projects/_mine/AeroSpace/Sources/AppBundle/command/impl/ListZonesCommand.swift:94)

Change:

- `snapshotZones(...)` now prefers `zone.lastAppliedLayoutPhysicalRect`
- it falls back to `workspace.theoreticalZoneRect(...)` only if no applied rect exists yet

Purpose:

- reduces drift between what `list-zones` reports and what the layout engine actually placed on screen

### 4. Regression test

File:

- [Sources/AppBundleTests/MonitorProfileAutomationTest.swift](/Users/jstegeman/Projects/_mine/AeroSpace/Sources/AppBundleTests/MonitorProfileAutomationTest.swift:84)

Added test:

- `testGcMonitorsRebuildsActiveZonesWhenUltrawideGeometryChanges()`

Purpose:

- verifies that a workspace whose zones were activated under a smaller monitor geometry gets rebuilt when the monitor geometry changes to a larger ultrawide configuration

## Validation status

What was confirmed from the live app:

- the bad state existed
- the mismatch between zone weights and monitor width existed
- restarting AeroSpace restored correct behavior

What was not fully completed during the session:

- full local Swift test verification

The first focused `swift test` attempt inside the sandbox failed because SwiftPM manifest evaluation hit sandbox restrictions:

- `sandbox-exec: sandbox_apply: Operation not permitted`

An escalated test run was requested afterward.

## If this happens again

Before restarting AeroSpace, capture these commands if possible:

```bash
aerospace list-zones --json
aerospace list-windows --workspace focused --format '%{window-id} | %{app-name} | %{window-zone} | %{window-parent-container-layout} | %{window-title}'
aerospace debug-windows --window-id <bad-window-id>
```

What to inspect immediately:

- does `visible-width` still say `5120`?
- do zone `weight` values sum to something much smaller, such as `2560`?
- does the window's `AXFrame` still match the smaller total width rather than the reported monitor width?

If yes, the rebuild guard likely missed a path.

## Follow-up ideas if the bug returns

If the issue comes back even with the current patch, likely next steps are:

1. Log zone-container `lastAppliedLayoutPhysicalRect` for all active zones during refresh/layout.
2. Log the exact monitor rect used at the moment the tiling container writes `window.setAxFrame(...)`.
3. Determine whether there is a second path that mutates zone weights after activation without forcing a rebuild.
4. Check whether any monitor-topology reconfiguration path can leave a visible workspace bound to a monitor profile whose dimensions changed but whose name/identity still look stable.

## Notes about repo state during the investigation

At the time of the investigation there was already an unrelated working-copy modification:

- `Sources/Cli/subcommandDescriptionsGenerated.swift`

That file was not part of the zone-geometry fix and should be treated separately.
