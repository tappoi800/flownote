import XCTest
import UIKit
@testable import FlowNote

/// Draws the text sub bar's candidate SF Symbols as the sub bar shows its marks (18 pt, regular,
/// black on the sub bar's colour, in a 44 x 36 button), each named below, at 1x and 4x.
/// Runs only when FLOWNOTE_SYMBOL_SHEET names a folder to write into (the research workflow).
final class SubBarSymbolSheetTests: XCTestCase {
    private let groups: [(String, [String])] = [
        ("太字・斜体", ["bold", "italic"]),
        ("揃え", ["text.alignleft", "text.aligncenter", "text.alignright"]),
        ("揃え（ほかの候補）", ["text.justify.left", "text.justify.right", "text.justify.leading", "text.justify.trailing", "text.justify"]),
        ("文字の大きさ", ["minus", "plus", "textformat.size.smaller", "textformat.size.larger"]),
        ("文字の大きさ（ほかの候補）", ["minus.circle", "plus.circle", "textformat.size", "a.circle"]),
        ("フォント", ["textformat"]),
        ("フォント（ほかの候補）", ["textformat.alt", "character", "f.cursive", "character.textbox", "textformat.characters"]),
    ]

    func testDrawSheet() throws {
        guard let dir = ProcessInfo.processInfo.environment["FLOWNOTE_SYMBOL_SHEET"], !dir.isEmpty else {
            throw XCTSkip("no FLOWNOTE_SYMBOL_SHEET")
        }
        let cellW: CGFloat = 132, button = CGSize(width: 44, height: ChromeStyle.controlHeight)
        let band = ChromeStyle.subBarHeight, nameH: CGFloat = 18, headerH: CGFloat = 22, margin: CGFloat = 12
        let columns = groups.map(\.1.count).max() ?? 1
        let rowH = headerH + band + nameH + 8
        let size = CGSize(width: margin * 2 + cellW * CGFloat(columns), height: margin * 2 + rowH * CGFloat(groups.count))
        let config = UIImage.SymbolConfiguration(pointSize: 18, weight: .regular)
        var missing: [String] = []
        for scale in [1, 4] as [CGFloat] {
            let format = UIGraphicsImageRendererFormat()
            format.scale = scale
            format.opaque = true
            let image = UIGraphicsImageRenderer(size: size, format: format).image { ctx in
                UIColor.white.setFill()
                ctx.fill(CGRect(origin: .zero, size: size))
                for (row, (title, names)) in groups.enumerated() {
                    let top = margin + rowH * CGFloat(row)
                    (title as NSString).draw(at: CGPoint(x: margin, y: top + 2),
                                             withAttributes: [.font: UIFont.systemFont(ofSize: 13, weight: .semibold), .foregroundColor: UIColor.darkGray])
                    let bandRect = CGRect(x: margin, y: top + headerH, width: cellW * CGFloat(names.count), height: band)
                    ChromeStyle.subBar.setFill()
                    ctx.fill(bandRect)
                    for (i, name) in names.enumerated() {
                        let cx = margin + cellW * (CGFloat(i) + 0.5)
                        let buttonRect = CGRect(x: cx - button.width / 2, y: bandRect.minY + (band - button.height) / 2,
                                                width: button.width, height: button.height)
                        if let symbol = UIImage(systemName: name, withConfiguration: config)?
                            .withTintColor(ChromeStyle.historyMarkEnabled, renderingMode: .alwaysOriginal) {
                            let s = symbol.size
                            symbol.draw(in: CGRect(x: buttonRect.midX - s.width / 2, y: buttonRect.midY - s.height / 2, width: s.width, height: s.height))
                        } else {
                            if scale == 1 { missing.append(name) }
                            ("（なし）" as NSString).draw(at: CGPoint(x: buttonRect.minX, y: buttonRect.midY - 7),
                                                       withAttributes: [.font: UIFont.systemFont(ofSize: 11), .foregroundColor: UIColor.red])
                        }
                        let para = NSMutableParagraphStyle()
                        para.alignment = .center
                        (name as NSString).draw(in: CGRect(x: cx - cellW / 2, y: bandRect.maxY + 3, width: cellW, height: nameH),
                                                withAttributes: [.font: UIFont.monospacedSystemFont(ofSize: 10, weight: .regular),
                                                                 .foregroundColor: UIColor.black, .paragraphStyle: para])
                    }
                }
            }
            let url = URL(fileURLWithPath: dir).appendingPathComponent("text-subbar-symbols-\(Int(scale))x.png")
            try XCTUnwrap(image.pngData()).write(to: url)
            print("SYMBOL SHEET \(url.path) \(image.size) x\(image.scale)")
        }
        print("SYMBOL SHEET missing: \(missing)")
    }
}
