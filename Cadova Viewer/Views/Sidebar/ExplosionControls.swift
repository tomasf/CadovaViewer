import SwiftUI

struct ExplosionControls: View {
    @ObservedObject var viewport: ViewportController

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Button {
                    viewport.toggleExplosionPlayback()
                } label: {
                    Image(systemName: viewport.explosionPlayback == nil ? "play.fill" : "pause.fill")
                }
                .buttonStyle(.borderless)
                .disabled(viewport.explosionState.failed)
                .help(viewport.explosionPlayback == nil ? "Play explosion" : "Pause explosion")
                .accessibilityLabel(viewport.explosionPlayback == nil ? "Play explosion" : "Pause explosion")
                Slider(value: Binding(get: { viewport.explosionTravel }, set: viewport.setExplosion), in: 0...1)
                    .accessibilityLabel("Explosion")
                    .disabled(viewport.explosionState.failed)
                Button {
                    viewport.setExplosion(0)
                } label: {
                    Image(systemName: "arrow.counterclockwise")
                }
                .buttonStyle(.borderless)
                .disabled(viewport.explosionTravel == 0)
                .help("Reassemble")
                .accessibilityLabel("Reassemble")
            }
            if case .planning = viewport.explosionState {
                ProgressView("Planning…").controlSize(.small)
            } else if viewport.explosionState.failed {
                Text("Unable to plan this assembly.")
            } else if viewport.explosionTravel > 0 {
                HStack {
                    Text("Reassemble to measure.").foregroundStyle(.secondary)
                    Spacer()
                    Button("Fit") { viewport.centerView(onPartIDs: viewport.visibleParts) }
                        .buttonStyle(.borderless)
                }
            }
        }
        .font(.caption)
    }
}
