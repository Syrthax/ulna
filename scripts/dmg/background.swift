// Draws the installer window background: scripts/dmg/background.swift <out.png>
// 660 x 560 points, written at 2x so it is sharp on Retina displays.
import AppKit

let width: CGFloat = 660
let height: CGFloat = 560
let scale: CGFloat = 2
let out = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "background.png"

guard let rep = NSBitmapImageRep(
    bitmapDataPlanes: nil, pixelsWide: Int(width * scale), pixelsHigh: Int(height * scale), bitsPerSample: 8,
    samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
), let context = NSGraphicsContext(bitmapImageRep: rep) else { fatalError("no bitmap context") }
rep.size = NSSize(width: width, height: height)   // 144 dpi: Finder shows it at 660 x 560 points
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = context
context.cgContext.scaleBy(x: scale, y: scale)

/// Top-left based rectangle (AppKit's origin is bottom-left).
func rect(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> NSRect { NSRect(x: x, y: height - y - h, width: w, height: h) }
func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
}
func text(_ string: String, at point: NSPoint, size: CGFloat, weight: NSFont.Weight = .regular, color tint: NSColor, align: NSTextAlignment = .left, width boxWidth: CGFloat = 400, mono: Bool = false) {
    let style = NSMutableParagraphStyle()
    style.alignment = align
    let attributed = NSAttributedString(string: string, attributes: [
        .font: mono ? NSFont.monospacedSystemFont(ofSize: size, weight: weight) : NSFont.systemFont(ofSize: size, weight: weight),
        .foregroundColor: tint, .paragraphStyle: style,
    ])
    let box = attributed.boundingRect(with: NSSize(width: boxWidth, height: 200), options: [.usesLineFragmentOrigin])
    attributed.draw(in: rect(point.x, point.y, boxWidth, ceil(box.height) + 2))
}

// Background: soft cool white with a blue-violet glow at the top.
NSGradient(colors: [color(0xF6F7FC), color(0xE8EBF6)])?.draw(in: rect(0, 0, width, height), angle: -90)
NSGradient(colors: [color(0x6E7BFF, 0.22), color(0x6E7BFF, 0)])?
    .draw(fromCenter: NSPoint(x: 120, y: height - 20), radius: 0, toCenter: NSPoint(x: 120, y: height - 20), radius: 300, options: [])
NSGradient(colors: [color(0xB36BFF, 0.14), color(0xB36BFF, 0)])?
    .draw(fromCenter: NSPoint(x: 560, y: height - 60), radius: 0, toCenter: NSPoint(x: 560, y: height - 60), radius: 240, options: [])

// Header.
text("Ulna", at: NSPoint(x: 36, y: 22), size: 30, weight: .bold, color: color(0x1B1D2A))
text("A native code editor for macOS", at: NSPoint(x: 38, y: 60), size: 13, color: color(0x5A5F73))

// Two groups in one row (icons are placed at y = 165 by make-dmg.sh): install on the left, helpers on the right.
text("Drag Ulna to Applications", at: NSPoint(x: 75, y: 98), size: 12, weight: .semibold, color: color(0x3B4160), align: .center, width: 260)
text("Optional: helper tools", at: NSPoint(x: 425, y: 98), size: 12, weight: .semibold, color: color(0x3B4160), align: .center, width: 200)
let arrow = NSBezierPath()
arrow.move(to: NSPoint(x: 176, y: height - 163))
arrow.line(to: NSPoint(x: 228, y: height - 163))
arrow.lineWidth = 3
arrow.lineCapStyle = .round
arrow.setLineDash([2, 7], count: 2, phase: 0)
color(0x8A90A8).setStroke()
arrow.stroke()
let head = NSBezierPath()
head.move(to: NSPoint(x: 220, y: height - 154))
head.line(to: NSPoint(x: 233, y: height - 163))
head.line(to: NSPoint(x: 220, y: height - 172))
head.lineWidth = 3
head.lineCapStyle = .round
head.lineJoinStyle = .round
head.stroke()
let divider = NSBezierPath()
divider.move(to: NSPoint(x: 395, y: height - 105))
divider.line(to: NSPoint(x: 395, y: height - 225))
divider.lineWidth = 1
color(0xC9CDE0).setStroke()
divider.stroke()

// Recommended tools.
let panel = rect(28, 245, 604, 150)
let panelPath = NSBezierPath(roundedRect: panel, xRadius: 16, yRadius: 16)
color(0xFFFFFF, 0.7).setFill()
panelPath.fill()
color(0xD9DCEC).setStroke()
panelPath.lineWidth = 1
panelPath.stroke()

text("Recommended tools", at: NSPoint(x: 48, y: 257), size: 13, weight: .semibold, color: color(0x1B1D2A))
text("Optional. Ulna works without them and carries its own Node.js for extensions. “Recommended Tools” above installs them with Homebrew.", at: NSPoint(x: 48, y: 275), size: 10.5, color: color(0x6A6F84), width: 560)

let heading = color(0x3B4160)
let body = color(0x555B72)
text("SOURCE CONTROL", at: NSPoint(x: 48, y: 308), size: 9.5, weight: .bold, color: heading, width: 160)
text("git\nxcode-select --install", at: NSPoint(x: 48, y: 324), size: 11, weight: .medium, color: body, width: 160)
text("gh  (GitHub CLI)\nbrew install gh", at: NSPoint(x: 48, y: 352), size: 11, weight: .medium, color: body, width: 160)
text("LANGUAGE SERVERS", at: NSPoint(x: 232, y: 308), size: 9.5, weight: .bold, color: heading, width: 180)
text("clangd · sourcekit-lsp\nincluded with Xcode tools", at: NSPoint(x: 232, y: 324), size: 11, weight: .medium, color: body, width: 190)
text("rust-analyzer · gopls · pyright\ntypescript-language-server", at: NSPoint(x: 232, y: 352), size: 10.5, weight: .medium, color: body, width: 210)
text("TO RUN CODE", at: NSPoint(x: 460, y: 308), size: 9.5, weight: .bold, color: heading, width: 150)
text("python3 · node · go\nrust · java · dart", at: NSPoint(x: 460, y: 324), size: 11, weight: .medium, color: body, width: 160)
text("whichever your\nprojects use", at: NSPoint(x: 460, y: 352), size: 10.5, color: color(0x6A6F84), width: 160)

// First-launch note: the app isn't notarized, so macOS blocks it the first time. The Copy button is a real file
// (placed over the right end of this box by make-dmg.sh).
let note = rect(28, 408, 604, 112)
let notePath = NSBezierPath(roundedRect: note, xRadius: 14, yRadius: 14)
color(0xFFF4E0, 0.9).setFill()
notePath.fill()
color(0xF0CC8A).setStroke()
notePath.lineWidth = 1
notePath.stroke()
text("macOS says “Ulna can’t be opened”?", at: NSPoint(x: 44, y: 419), size: 11.5, weight: .semibold, color: color(0x6B4A10), width: 440)
text("It isn’t notarized yet. After installing, run this once in Terminal:", at: NSPoint(x: 44, y: 436), size: 11, color: color(0x6B4A10), width: 440)
let commandBox = NSBezierPath(roundedRect: rect(44, 460, 452, 26), xRadius: 7, yRadius: 7)
color(0x2A2D3A).setFill()
commandBox.fill()
text("xattr -dr com.apple.quarantine /Applications/Ulna.app", at: NSPoint(x: 44, y: 466), size: 11.5, weight: .medium, color: color(0xE8EAF6), align: .center, width: 452, mono: true)
text("Double-click “Copy Fix Command” to put it on your clipboard.", at: NSPoint(x: 44, y: 493), size: 10.5, color: color(0x6B4A10), width: 450)

// Credit.
text("Made with ❤️ by Sarthak and 🤖 Claude", at: NSPoint(x: 0, y: 531), size: 13, weight: .medium, color: color(0x4A4F63), align: .center, width: width)

NSGraphicsContext.restoreGraphicsState()
guard let png = rep.representation(using: .png, properties: [:]) else { fatalError("could not encode PNG") }
try png.write(to: URL(fileURLWithPath: out))
