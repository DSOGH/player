import SwiftUI

/// Apple's Liquid Glass on iOS 26 (when the app is built with an Xcode that has it), and a frosted-glass
/// look that matches it everywhere else: blurred material, a hint of color, and a thin light edge on top.
/// The app keeps iOS's classic navigation (titles that fly into the back button), and then the matching
/// frosted glass is used everywhere too.
let classicDesign = Bundle.main.object(forInfoDictionaryKey: "UIDesignRequiresCompatibility") as? Bool == true

extension View {
    @ViewBuilder
    func glassSurface<S: Shape>(_ shape: S, tint: Color? = nil, interactive: Bool = false) -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *), !classicDesign {
            self.glassEffect(Glass.regular.tint(tint?.opacity(0.35)).interactive(interactive), in: shape)
        } else {
            frosted(shape, tint: tint)
        }
        #else
        frosted(shape, tint: tint)
        #endif
    }

    func frosted<S: Shape>(_ shape: S, tint: Color?) -> some View {
        self
            .background {
                ZStack {
                    shape.fill(.ultraThinMaterial)
                    if let tint { shape.fill(tint.opacity(0.16)) }
                    // light catching the top edge, fading out downwards
                    shape.fill(LinearGradient(colors: [.white.opacity(0.07), .clear], startPoint: .top, endPoint: .center))
                }
            }
            .overlay {
                shape.stroke(LinearGradient(colors: [.white.opacity(0.28), .white.opacity(0.05), .white.opacity(0.12)],
                                            startPoint: .top, endPoint: .bottom), lineWidth: 0.8)
            }
            .shadow(color: .black.opacity(0.25), radius: 12, y: 6)
    }
}

/// A small square cover for the app's own lists (Liked Songs, Recently played…), so they all match
struct TileArt: View {
    let icon: String
    let colors: [Color]
    var size: CGFloat = 48

    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.22, style: .continuous)
            .fill(LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing))
            .overlay {
                // a soft shine across the top
                RoundedRectangle(cornerRadius: size * 0.22, style: .continuous)
                    .fill(LinearGradient(colors: [.white.opacity(0.28), .clear], startPoint: .top, endPoint: .center))
            }
            .overlay(Image(systemName: icon).font(.system(size: size * 0.4, weight: .semibold)).foregroundStyle(.white))
            .frame(width: size, height: size)
            .shadow(color: (colors.first ?? .black).opacity(0.45), radius: 6, y: 3)
    }
}
