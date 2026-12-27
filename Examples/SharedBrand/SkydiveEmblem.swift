import SwiftUI

struct SkydiveEmblem: View {
    let size: CGFloat
    var compact = false

    var body: some View {
        Image(compact ? "SkydiveIcon" : "SkydiveHero")
            .resizable()
            .scaledToFit()
            .frame(width:size,height:size)
            .accessibilityLabel("Inky")
    }
}
