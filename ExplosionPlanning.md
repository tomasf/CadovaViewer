# Exploded views

The planner infers a plausible disassembly from meshes. It has no material model, joint metadata or assembly instructions. A successful animation does not establish a collision-free path or prove that a physical assembly can be serviced.

## Data flow

1. [SceneController](Cadova%20Viewer/SceneController.swift) starts one utility task per model with at least two solids. The input order is the document part order after filtering out parts without a `capSolid`. Keep the same filter when applying transforms. Hidden parts still participate so hiding a part never changes the sequence.
2. [ExplosionPlanner](Packages/ViewerCore/Sources/ViewerCore/Explosion/ExplosionPlanner.swift) owns the mesh trees and cached twist scores for one planning run. Spatial subassemblies have their own local indices. Remap indices, including those of rotating parts, before composing the parent tracks.
3. [ExplosionPlan](Packages/ViewerCore/Sources/ViewerCore/Explosion/ExplosionPlan.swift) retains the resulting translation tracks, rotational releases and stage boundaries. The planning caches do not survive in the document task's result. The document uses a versioned disk cache. Direct calls to the planner remain uncached.
4. [ViewportController+Explosion](Cadova%20Viewer/Viewport/ViewportController%2BExplosion.swift) consumes the shared task on demand. Each pane has its own playhead, playback task and planning state. Pausing a pane leaves the shared task running. Replacing the model cancels that task, resets each pane and rejects stale completions.

## Coordinates and interpolation

Use world millimetres for the mesh, bounds, pivot and displacements. A track starts at zero. Progress ranges from zero to one. A shorter track holds its last point while the other branch finishes.

For a rotating point `p`, pivot `c`, displacement `d` and rotation `R`, the world position is `R(p − c) + c + d`. The renderer conjugates the world motion by the document unit scale before applying the master node transform. Always sample from the master pose. At zero, restore the exact original transform.

[ExplosionTimeline](Packages/ViewerCore/Sources/ViewerCore/Explosion/ExplosionTimeline.swift) gives a stage the largest composed translation or arc length `radius × |angle|` of any concurrent part. Normalized cumulative distance raised to 0.64 gives extra slider travel to early moves. When overlap requires a relaxed exit, equal stage spacing contributes half the slider range so a long clearance move cannot consume the travel of a short release. Playback stops at each boundary. The slider can seek directly.

## How a branch separates

- **Anchor.** Rank parts by distinct neighbours within one ninth of the separation gap. Use enclosed volume to break ties. A bounding-box count bounds the possible neighbours, then triangle trees refine the leading candidates. Reverse a split and its axis when necessary to keep the anchor fixed.
- **Slide.** Rasterize the front and rear depths along the three world axes and up to six strong face normals. If another part lies ahead of the moving part's trailing surface on a ray, add a directed blocking edge. Follow blockers transitively and compare the resulting groups by clearance, group size and direction. This follows the explosion graph approach of [Li et al.](https://grail.cs.washington.edu/projects/exview3D/).
- **Thread.** Vote for signed lead from approximately constant-radius edges using `lead = 2π Δz / Δθ`. A consistent lead around the full circumference rejects many diagonal triangulation edges. The start phases need not match. Advance by the engaged length and rotate by `2π × axialTravel / lead` radians. A multi-start thread advances by its lead per revolution. Interpolate the signed angle before building a quaternion so complete turns survive. Check the head and other obstacles separately from the mating threads.
- **Withdrawal clearance.** A screw can start turning only when its full head-first withdrawal path is clear of other parts. A close-fitting smooth bore surrounding the threaded tip can stand in for a tapped hole when the internal thread is omitted. The planner keeps the screw attached to that part while the assembly moves to make room for extraction. The rotation checks use sampled poses and cannot certify continuous clearance.
- **Uncut stock.** When the sole axial blocker lacks a thread trace, two offset rays through the screw core test for shared solid material along its thread. Pairing surface crossings excludes hollow regions. Infer the screw’s signed lead and withdraw head-first until the threaded tip clears the farther sampled exit face. Explicit incompatible threads stay incompatible. The inference changes motion only.
- **Twist.** For a small captured group, search both directions in five-degree steps, then refine promising intervals down to a target rim motion of 0.01 mm. The search works in degrees, the stored release uses radians. The interval budget limits work and can miss a narrow opening. A twist lock has zero axial travel during the turn.
- **Relaxed exit.** Only after the preceding checks fail, rank individual exits by integrated projected obstruction. A ray with both moving endpoints ahead of their stationary counterparts has decreasing overlap. Retain a small positive penalty there and full depth elsewhere. This preserves strict blocking for ordinary moves and avoids discounting nested rails. The heuristic adapts initial penetration tolerance from [Assemble Them All](https://arxiv.org/abs/2211.03977) and obstruction ranking from [Watson and Hermans](https://arxiv.org/abs/1907.03835).
- **Recovery.** For a locked group of up to 16 individual parts, compare the blocked turn and pull with a straight withdrawal. Sample 512 interior points on the smaller solid, keeping cavities open with paired depth crossings. Rank the increase over each pair's lowest overlap so far. The worst pair dominates, with smaller penalties for total overlap and the number of affected pairs. This estimate can miss thin features and brief contacts.
  For a transverse pull on a flush sleeve, carry concentric inserts if they add no external blockers. Separate them after withdrawal. Before accepting a blocked extraction, check whether removing a single blocker would open a straight exit for another part. Prefer the best such blocker if its sampled score is within 0.2% of its bounding box diagonal of the current best. This allowance applies to the normalised overlap score, not penetration depth. Keep that withdrawal straight to avoid crossing nearby guides. Otherwise compare two other removals. If a straight exit still scores poorly, try a lateral shift followed by the withdrawal and refine the best shift. Account for that shift when parking the part. Keep the lowest-scoring option even if every candidate intersects. Playback composes successive turns about their original world pivots before applying the accumulated translation.
- **Compose.** Solve both children before calculating clearance. Require a separating coordinate at both ends of each linear interval. The child result records whether a relaxed exit occurred. In that case a detached part reserves its later clearance on the first slide, avoiding repeated movements of earlier parts. Independent sibling branches do not inherit this decision.

[ExplosionTolerances](Packages/ViewerCore/Sources/ViewerCore/Explosion/ExplosionTolerances.swift) lists the principal limits. The projection budget bounds two Float depth fields per axis. Fine features can disappear at low resolution. When large groups have a clear separating plane, solve the branches independently. Oversized unsplittable groups and unprojectable inputs can fall back to box layout. Cancellation propagates out of the search.

## Regression checks

Run `swift test -c release` from `Packages/ViewerCore` for the bundled fixtures. Run the Cadova Viewer scheme tests for split-pane playback and model replacement.

To benchmark any multipart 3MF, set `EXPLOSION_ASSEMBLY` to its absolute path and run `swift test -c release --filter benchmarkAssemblies` separately, with no concurrent builds. Peak RSS includes the test runner and model loading. The median time covers three planning runs on the same loaded solids. Compare stage counts and motion as well as time.

## Reproducibility and diagnostics

The planner sorts by world bounds rounded to microns, then by index count. Results are mapped back to document order. Geometrically indistinguishable keys still use input order. This stabilizes ordinary export permutations without promising stability when a small change opens or closes a genuine exit.

For small assemblies a separating plane can identify spatial modules if the gap exceeds the normal separation gap and each side has at least one pair of nearby bounds. This is a geometric heuristic. A shaft that bridges the plane prevents that cut. On narrow shared footprints, up to eight pairs per axis receive a cropped projection at four times the linear resolution. Costs are normalized by pixel area. The refinement bounds limit extra work on dense meshes.

Set the scheme environment variable `EXPLOSION_DEBUG=1` in a Debug build and move the slider. The viewport shows the anchor, moving parts, chosen axis and method, candidate axes and up to three external blockers per candidate. Indices start at zero in the filtered solid list. A missing blocker means the sampled rays did not find one. A box layout or spatial split has no directional search to display.

The app retains up to 32 JSON plans under `CadovaViewer/Explosion-v20` in its caches directory. SHA-256 covers the ordered vertex and index buffers and their counts. The cache is optional and regenerates on read or decoding failure. Change the directory version after a solver or format change. Benchmarks bypass this layer.

Set `EXPLOSION_AUDIT` to an existing temporary directory during the regression suite to export world matrices at eight samples per stage for the three portable fixtures. Set `EXPLOSION_ASSEMBLY` as well to export the selected model’s motion to `assembly.json` and its part bounds to `bounds.json`.

### Captive hardware and asymmetric contact

When ranking relaxed exits, an obstacle spanning a part and sharing its transverse centre can indicate an axle through a shim. A finite penalty favours withdrawing the axle first. For a single remaining contact spanning the part transversely, the planner estimates the contact patch from obstacle vertices within the moving bounds. If the patch is sufficiently off-centre, the exit slopes away from it. A swept box test vetoes the change if any other obstacle lies in that path. These are geometric heuristics for best-effort motion.

## Open sectors and captive inserts

For a locked branch, fit a circle to three distant points on a thin,
axis-aligned rim and measure the largest angular gap. Check for a matching
housing opening. A sector can rotate in its groove, shift towards the
opening and then move along the axis. Nearby inserts can rotate to the
opening and move radially outwards. Reserve their swept bounds during
parking. Restore temporary offsets on other parts before their own exits.

The fit, angle fractions, lateral distances and temporary offsets are
heuristics scaled by the part geometry. They assume some available play.
They do not model forces or certify clearance on a new assembly. For a
final sector inside two channel walls the planner shows a half turn and
leaves the sector seated. This represents partial disassembly. A successful
turn alone cannot establish that the ring can pass through the opening.
