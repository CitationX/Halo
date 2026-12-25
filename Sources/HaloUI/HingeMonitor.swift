import SwiftUI

#if os(iOS)
import UIKit

/// Reports whether a foldable iPhone (iOS 27.1+) is partly folded, like a book. Halo then puts the
/// list on one half and the video on the other, split at the crease. Elsewhere it never reports a fold.
struct HingeMonitor: UIViewRepresentable {
    @Binding var partlyFolded: Bool

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        if #available(iOS 27.1, *) {
            let binding = $partlyFolded
            let interaction = UIHingeInteraction { _, update in
                let folded = update.hinge?.status == .partiallyOpen
                if binding.wrappedValue != folded {
                    withAnimation(.snappy(duration: 0.3)) { binding.wrappedValue = folded }
                }
            }
            view.addInteraction(interaction)
        }
        return view
    }

    func updateUIView(_ view: UIView, context: Context) {}
}
#endif
