import SwiftUI

/// One immutable reference image, held in memory only during sharing.
struct ScreenDrawing {
    let image: CGImage?
    let pixels: CGSize
    var strokes: [ScreenInk]

    static func accepts(_ ink: ScreenInk, in pixels: CGSize) -> Bool {
        ink.points.allSatisfy { $0.x >= 0 && $0.x < pixels.width && $0.y >= 0 && $0.y < pixels.height }
    }
}

struct ScreenDrawingView: View {
    let drawing: ScreenDrawing
    let dismiss: () -> Void

    private func path(for stroke: ScreenInk, in size: CGSize) -> Path {
        let points = stroke.points.map {
            CGPoint(x: $0.x * size.width / drawing.pixels.width, y: $0.y * size.height / drawing.pixels.height)
        }
        var path = Path()
        guard let start = points.first, let end = points.last else { return path }
        let rect = CGRect(x:start.x, y:start.y, width:end.x-start.x, height:end.y-start.y).standardized
        switch stroke.shape {
        case .circle: path.addEllipse(in: rect)
        case .box: path.addRoundedRect(in: rect, cornerSize: CGSize(width:8,height:8))
        case .pen, .line: path.addLines(points)
        case .arrow:
            path.addLines(points)
            let angle = atan2(end.y-start.y, end.x-start.x)
            let length = min(21, hypot(end.x-start.x, end.y-start.y) * 0.38)
            for offset in [-0.52, 0.52] {
                path.move(to:end)
                path.addLine(to:CGPoint(x:end.x - length * cos(angle+offset), y:end.y - length * sin(angle+offset)))
            }
        }
        return path
    }

    var body: some View {
        ZStack(alignment:.bottom) {
            ZStack {
                if let image = drawing.image {
                    Color.black
                    Image(decorative:image, scale:1).resizable().scaledToFit()
                }
                Canvas { context, size in
                    for stroke in drawing.strokes {
                        let line = path(for:stroke, in:size)
                        for (color, width) in [(Color.black.opacity(0.68), CGFloat(7)), (Color.yellow, CGFloat(4))] {
                            context.stroke(line, with:.color(color), style:StrokeStyle(lineWidth:width,lineCap:.round,lineJoin:.round))
                        }
                    }
                }
                .aspectRatio(drawing.pixels.width / drawing.pixels.height, contentMode:.fit)
            }
            .ignoresSafeArea()
            .privacySensitive()
            Button(action:dismiss) {
                Label(drawing.image == nil ? "Clear drawing" : "Close marked snapshot",systemImage:"xmark.circle.fill")
                    .font(.subheadline.bold()).padding(.horizontal,16).frame(minHeight:44)
                    .foregroundStyle(.white).background(.black.opacity(0.84),in:Capsule())
            }.buttonStyle(.plain).padding(.bottom,8)
        }
    }
}

#if DEBUG
struct DrawingCheck: View {
    let done: () -> Void
    var body: some View {
        let marks = ["circle:180,490;540,850","arrow:565,320;480,526","box:152,965;568,1090","pen:196,1031;245,995;293,1051;346,993;410,1040;514,1002"]
            .compactMap { ScreenInk.parse(["type":"computer.ink","tool":"text1","text":"[[draw:\($0)]]"]) }
        ZStack {
            Color(red:0.06,green:0.12,blue:0.23).ignoresSafeArea()
            Text("Inky").font(.title.bold()).foregroundStyle(.white).offset(y:-65)
            ScreenDrawingView(drawing: ScreenDrawing(image:nil,pixels:CGSize(width:720,height:1560),strokes:marks), dismiss:done)
        }
        .task {
            try? await Task.sleep(for:.seconds(12))
            done()
        }
    }
}
#endif
