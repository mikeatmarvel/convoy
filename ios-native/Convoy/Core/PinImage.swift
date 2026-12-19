import UIKit

/// Convoy's map pin, the same on the iPhone's map, in CarPlay and on the Android Automotive app:
/// a round badge in the person's color with the first two letters of their @name (this phone: the
/// car), inside a ring that is green while the position is live and grey once it's older.
enum PinImage {
    enum Content: Hashable { case me, person(String) }

    private struct Key: Hashable { let content: Content; let hex: String; let live: Bool; let size: CGFloat; let scale: CGFloat }
    private static var cache: [Key: UIImage] = [:]

    @MainActor
    static func render(_ content: Content, hex: String, live: Bool, size: CGFloat, scale: CGFloat) -> UIImage {
        let key = Key(content: content, hex: hex, live: live, size: size, scale: scale)
        if let hit = cache[key] { return hit }
        let format = UIGraphicsImageRendererFormat()
        format.scale = max(1, scale)
        format.opaque = false
        let image = UIGraphicsImageRenderer(size: CGSize(width: size, height: size), format: format).image { ctx in
            func disc(_ color: UIColor, inset: CGFloat) {
                color.setFill()
                ctx.cgContext.fillEllipse(in: CGRect(x: 0, y: 0, width: size, height: size).insetBy(dx: inset, dy: inset))
            }
            disc(UIColor(hex: live ? "#188038" : "#9AA0A6"), inset: 0)
            disc(.white, inset: size * 0.07)
            disc(UIColor(hex: hex), inset: size * 0.117)
            // White on the palette's orange is 2.2:1; the design system puts ink on it.
            let ink = hex.uppercased() == "#F29900" ? UIColor(hex: "#1B1F24") : .white
            switch content {
            case .me:
                let glyph = UIImage(systemName: "car.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: size * 0.36, weight: .bold))!
                    .withTintColor(ink, renderingMode: .alwaysOriginal)
                glyph.draw(at: CGPoint(x: (size - glyph.size.width) / 2, y: (size - glyph.size.height) / 2))
            case .person(let initials):
                let text = NSAttributedString(string: initials, attributes: [
                    .font: UIFont.convoy(size * 0.38, weight: 700), .foregroundColor: ink,
                ])
                let s = text.size()
                text.draw(at: CGPoint(x: (size - s.width) / 2, y: (size - s.height) / 2))
            }
        }.withRenderingMode(.alwaysOriginal)
        cache[key] = image
        return image
    }
}

extension UIColor {
    convenience init(hex: String) {
        let v = UInt32(hex.dropFirst(hex.hasPrefix("#") ? 1 : 0), radix: 16) ?? 0x5F6368
        self.init(red: CGFloat(v >> 16 & 0xFF) / 255, green: CGFloat(v >> 8 & 0xFF) / 255, blue: CGFloat(v & 0xFF) / 255, alpha: 1)
    }
}

extension UIFont {
    /// Plus Jakarta Sans (a variable font) at a weight from 200 to 800.
    static func convoy(_ size: CGFloat, weight: Int) -> UIFont {
        let wght = 0x77676874 // 'wght'
        let d = UIFontDescriptor(fontAttributes: [
            .name: "PlusJakartaSans-Regular",
            UIFontDescriptor.AttributeName(rawValue: kCTFontVariationAttribute as String): [wght: weight],
        ])
        return UIFont(descriptor: d, size: size)
    }
}
