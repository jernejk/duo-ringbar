import AppKit
import RingBarCore

public enum StatusImageFactory {
    public static let scales: [CGFloat] = [1, 2, 3]

    @MainActor
    public static func image(for model: RingRenderModel) -> NSImage {
        let size = NSSize(width: model.pointSize.width, height: model.pointSize.height)
        let image = NSImage(size: size)
        for scale in scales {
            guard let cg = RingRenderer.render(model, scale: scale) else { continue }
            let rep = NSBitmapImageRep(cgImage: cg)
            rep.size = size
            image.addRepresentation(rep)
        }
        image.isTemplate = model.monochrome
        return image
    }

    public static func accessibilitySummary(_ states: [SubscriptionState]) -> String {
        RowPresenter.accessibilitySummary(states)
    }
}
