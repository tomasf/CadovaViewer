<h1 align="center">
  <img alt="Cadova Viewer" src=".github/assets/cadova-viewer-header-light.png#gh-light-mode-only" width="462">
  <img alt="Cadova Viewer" src=".github/assets/cadova-viewer-header-dark.png#gh-dark-mode-only" width="462">
</h1>

Cadova Viewer is a macOS app for viewing 3MF 3D model files, designed as a companion to the [Cadova Swift library](https://github.com/tomasf/Cadova) for programmatic 3D modeling.

It’s a lightweight, fast viewer that updates automatically as files change, ideal for iterative workflows where Cadova regenerates models on disk.

## Features
* Live reloading: Automatically refreshes when the 3MF file changes on disk.
* Materials & Colors: Supports the core 3MF spec, plus the Production extension and colors from the 3MF Materials and Properties Extension, including PBR.
* Split view: Divide the window into multiple independent panes, each with its own camera, cross-sections, and view options.
* [Exploded view](ExplosionPlanning.md): Use Play or drag the slider in the Contents sidebar. Fit frames the visible parts. Reassemble restores measurements. Each build item moves as a unit. The viewports share a background plan until the model reloads.
  * The planner anchors a well-connected part, using volume to break ties. It infers twist locks and screw motion from the mesh, including threads with different starting phases. Independent screws with parallel, clear exits can turn together.
  * Above 96 parts or 1.5 million triangles, the planner looks for clear planes between subassemblies and plans each side separately. Unresolved groups and indivisible groups above 192 parts or 3 million triangles use a bounding-box layout.
  * The inferred paths are illustrative. Adaptive checks sample possible interference during unscrewing and tolerate contact with mating threads. They cannot guarantee collision-free motion. Try the [mixed-thread example](Packages/ViewerCore/Fixtures/Explosion/mixed.3mf).
* Cross-sections: Slice the model with interactive, undoable cut planes to inspect its interior.
* Measurements: Read coordinates and distances directly on the model, with corner snapping, axis constraints, and measurements centered on a point.
* Sidebar: Browse the model's parts and measurements, with thumbnails and visibility toggles.
* Slicing: Send the whole model or individual parts to your preferred external slicer.
* Quick Look: Preview 3MF files and see thumbnails directly in Finder.
* SpaceMouse support: Navigate freely with 3DConnexion’s SpaceMouse.
* macOS-native: Built with native APIs for smooth integration with the macOS ecosystem.

<img width="1374" height="860" alt="Screenshot" src="https://github.com/user-attachments/assets/09a22b4b-8019-468b-b098-27d7844ce69e" />


Cadova Viewer uses [ThreeMF](https://github.com/tomasf/ThreeMF) and [NavLibSwift](https://github.com/tomasf/NavLibSwift).

## Contributions

Contributions are welcome! If you have ideas, suggestions, or improvements, feel free to open an issue or submit a pull request.

## License

This project is licensed under the MIT License. See the LICENSE file for details.
