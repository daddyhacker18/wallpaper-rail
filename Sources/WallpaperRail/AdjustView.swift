import AppKit
import SwiftUI

// How an image of another shape is made to fit, under Adjust. Beneath the gallery's Preview:
// a menu of the ways, and More to choose exactly in the large view. In the large view itself:
// every way at once, and the zoom when filling. Beside them in both: Revert, whenever the fit
// isn't the app's own or a change is waiting, and Apply, while a change can be put up.
struct FitControls: View {
    @ObservedObject var m: GalleryModel
    let img: WallImage
    var large = false
    var apply: (() -> Void)?        // nil while there is nothing to apply
    var applyHelp = "Put it up as drawn"

    var body: some View {
        let _ = Perf.count("FitControls")
        let a = m.adjustment(for: img)
        HStack(spacing: 8) {
            if large {
                Picker("How it fits", selection: Binding(get: { a.mode }, set: { m.setAdjustment(img, mode: $0) })) {
                    ForEach(FitMode.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
                .help("How the image is made to fit \(m.targetName(for: img))")
                if a.mode == .fill {
                    Image(systemName: "minus.magnifyingglass").foregroundStyle(.secondary)
                    Slider(value: Binding(get: { a.zoom }, set: { m.setAdjustment(img, zoom: $0) }), in: 1...4)
                        .frame(width: 120)
                        .help("Zoom in to crop closer")
                    Image(systemName: "plus.magnifyingglass").foregroundStyle(.secondary)
                }
            } else {
                menu(a.mode)
                Button("More…") { m.openPreview(img) }
                    .fixedSize()
                    .help("Fine-tune the fit in the large view")
            }
            // A swap or copy waiting is taken back first; then a fit chosen by hand.
            let byHand = m.isAdjustedByHand(img), undoSwap = m.rearranged && m.draftChanged
            if byHand || m.draftChanged {
                Button("Revert") { if undoSwap || !byHand { m.cancelPending() } else { m.resetAdjustment(img) } }
                    .help(undoSwap || !byHand ? "Back to what is on screen"
                                              : "Back to the automatic fit")
            }
            if let apply {
                // Return under the gallery's Preview; in the large view Return is Show Now.
                Button("Apply", action: apply)
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(large ? nil : .defaultAction)
                    .help(applyHelp)
            }
        }
    }

    private func menu(_ current: FitMode) -> some View {
        Menu {
            ForEach(FitMode.allCases) { mode in
                Button { m.setAdjustment(img, mode: mode) } label: {
                    Label(mode.title, systemImage: mode == current ? "checkmark" : mode.symbol)
                }
            }
        } label: {
            Label(current.title, systemImage: current.symbol)
        }
        .fixedSize()
        .help("How the image is made to fit \(m.targetName(for: img))")
    }
}
