The two anonymous 3MF assemblies were generated with Cadova and Helical using the following Swift probe. Low segmentation is intentional. Triangle diagonals on the square thread form a second, misleading helix.

```swift
import Cadova
import Helical

for (name, thread) in [
    ("m4", ScrewThread.isoMetric(.m4)),
    ("left", ScrewThread.square(majorDiameter: 8, pitch: 1.5, starts: 2, handedness: .left))
] {
    await Model(name) {
        let shaft = Screw(thread: thread, length: 12)
        shaft.adding { Cylinder(diameter: 11, height: 2).translated(z: 12) }
            .withSegmentation(count: 16).inPart(Part("A"))
        Box([18, 18, 8]).translated(x: -9, y: -9, z: 4)
            .subtracting { shaft }.withTolerance(0.15)
            .withSegmentation(count: 16).inPart(Part("B"))
    }
}
```

## Mixed assembly

Open [mixed.3mf](mixed.3mf) directly in Cadova Viewer or run `swift test -c release --filter ExplosionPlanTests` in the ViewerCore package. No external model is required.

The 14 build items comprise one plate, twelve fasteners and a removable guard. The plate uses the threaded tiles from the two examples above on an 18 mm grid of four columns and three rows. The columns alternate between right-hand M4 and left-hand two-start square threads. Every third shaft has a 37° phase offset. The guard spans the plate from Z = 15 to 17 mm.

The guard should lift first. All twelve shafts should then unscrew together in opposite directions by column, advancing 12 mm before the free pull. The partition test places eight copies side by side to check all 96 joints in a 112-part scene.
