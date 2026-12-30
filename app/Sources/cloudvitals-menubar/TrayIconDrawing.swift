// Monochrome cloud + negative-space ECG template silhouette and status-dot menu-bar label.
import AppKit
import MenubarKitCore
import MenubarKitViews
import SwiftUI

/// Draws the CloudVitals menu-bar tray icon matching `icon/app-icon-small.svg` paired with
/// a colored status dot (`green` / `blue` / `amber` / `red`) derived from `MenubarKitCore.Light`.
enum TrayIconDrawing {
  /// Menu-bar template icon size in points.
  static let iconSide: CGFloat = 18
  /// ViewBox grid dimension matching `icon/app-icon-small.svg`.
  private static let svgGrid: CGFloat = 32
  /// ECG negative-space stroke width matching `icon/app-icon-small.svg`.
  private static let ecgStrokeWidth: CGFloat = 2.1
  /// Problem phrase used by VoiceOver when active problems are present.
  private static let countPhrase = CountPhrase(singular: "issue", plural: "issues")

  /// Returns a SwiftUI `BarLabelImage` showing the CloudVitals template silhouette,
  /// optional active problem count, and colored status dot.
  @MainActor
  static func labelView(light: Light, problemCount: Int) -> BarLabelImage {
    let spoken = spokenDescription(light: light, problemCount: problemCount)
    let image = barImage(light: light, problemCount: problemCount, spoken: spoken)
    return BarLabelImage(image: image, spoken: spoken)
  }

  /// Renders the monochrome template cloud + negative-space ECG silhouette (`isTemplate = true`).
  @Sendable
  static func templateImage() -> NSImage {
    let size = NSSize(width: iconSide, height: iconSide)
    let image = NSImage(size: size, flipped: true) { rect in
      guard let context = NSGraphicsContext.current?.cgContext else { return false }
      drawCloudWithECG(in: context, rect: rect)
      return true
    }
    image.isTemplate = true
    image.accessibilityDescription = "CloudVitals"
    return image
  }

  /// Renders the composite menu-bar label with template glyph, optional count, and status dot.
  ///
  /// When healthy (`.good`) with no active problems, returns the plain monochrome template icon
  /// without a status dot, matching the other menu-bar trays.
  static func barImage(light: Light, problemCount: Int, spoken: String) -> NSImage {
    if light == .good && problemCount <= 0 {
      let image = templateImage()
      image.accessibilityDescription = spoken
      return image
    }
    let countText: String? =
      problemCount <= 0
      ? nil
      : (problemCount > BarState.largestCount ? "\(BarState.largestCount)+" : String(problemCount))
    let glyphSize = NSSize(width: iconSide, height: iconSide)
    let totalSize = BarCountText.labelSize(glyph: glyphSize, count: countText)

    let image = NSImage(size: totalSize, flipped: false) { rect in
      let glyphRect = NSRect(
        x: rect.minX,
        y: rect.midY - glyphSize.height / 2,
        width: glyphSize.width,
        height: glyphSize.height
      )
      templateImage().draw(in: glyphRect)
      if let countText {
        BarCountText.draw(countText, in: rect, after: glyphRect)
      }
      // Tint the template silhouette and count with the menu bar's label color, then paint
      // the colored status dot over the lower-right corner so its hue survives rendering.
      NSColor.labelColor.set()
      rect.fill(using: .sourceAtop)
      let dotDiameter = glyphRect.width * BarLabelDrawing.dotShare
      let dotRect = NSRect(
        x: glyphRect.maxX - dotDiameter,
        y: glyphRect.minY,
        width: dotDiameter,
        height: dotDiameter
      )
      statusDotColor(for: light).setFill()
      NSBezierPath(ovalIn: dotRect).fill()
      return true
    }
    image.isTemplate = false
    image.accessibilityDescription = spoken
    return image
  }

  /// Maps `MenubarKitCore.Light` to the tray dot color (`green`, `blue`, `amber`, `red`, `gray`).
  static func statusDotColor(for light: Light) -> NSColor {
    switch light {
    case .good: .systemGreen
    case .finding: .systemBlue
    case .attention: .systemOrange
    case .failed: .systemRed
    case .unknown, .off, .waiting: .systemGray
    }
  }

  /// Produces the VoiceOver label for the current status light and active problem count.
  static func spokenDescription(light: Light, problemCount: Int) -> String {
    if problemCount > 0 {
      let state = BarState(problems: problemCount, worst: light)
      return BarSpeech.describe(app: "CloudVitals", state: state, phrase: countPhrase)
    }
    switch light {
    case .good: return "CloudVitals: healthy"
    case .finding: return "CloudVitals: syncing"
    case .attention: return "CloudVitals: alert"
    case .failed: return "CloudVitals: error"
    case .waiting: return "CloudVitals: checking"
    case .unknown, .off: return "CloudVitals: status unknown"
    }
  }

  /// Draws the cloud silhouette and erases the ECG pulse path inside a transparency layer.
  private static func drawCloudWithECG(in context: CGContext, rect: CGRect) {
    context.saveGState()
    context.translateBy(x: rect.minX, y: rect.minY)
    context.scaleBy(x: rect.width / svgGrid, y: rect.height / svgGrid)
    context.beginTransparencyLayer(auxiliaryInfo: nil)

    context.setFillColor(NSColor.black.cgColor)
    context.addPath(makeCloudPath())
    context.fillPath()

    context.setBlendMode(.clear)
    context.setLineWidth(ecgStrokeWidth)
    context.setLineCap(.round)
    context.setLineJoin(.round)
    context.addPath(makeECGPath())
    context.strokePath()

    context.setBlendMode(.normal)
    context.endTransparencyLayer()
    context.restoreGState()
  }

  /// Cloud contour matching `icon/app-icon-small.svg` in 32x32 coordinates.
  private static func makeCloudPath() -> CGPath {
    let path = CGMutablePath()
    path.move(to: CGPoint(x: 9.2, y: 24.5))
    path.addCurve(
      to: CGPoint(x: 3.0, y: 18.6),
      control1: CGPoint(x: 5.4, y: 24.5),
      control2: CGPoint(x: 3.0, y: 22.0)
    )
    path.addCurve(
      to: CGPoint(x: 8.0, y: 12.8),
      control1: CGPoint(x: 3.0, y: 15.7),
      control2: CGPoint(x: 5.1, y: 13.3)
    )
    path.addCurve(
      to: CGPoint(x: 16.2, y: 6.5),
      control1: CGPoint(x: 8.9, y: 9.1),
      control2: CGPoint(x: 12.2, y: 6.5)
    )
    path.addCurve(
      to: CGPoint(x: 25.0, y: 14.1),
      control1: CGPoint(x: 20.7, y: 6.5),
      control2: CGPoint(x: 24.5, y: 9.8)
    )
    path.addCurve(
      to: CGPoint(x: 31.0, y: 20.4),
      control1: CGPoint(x: 28.4, y: 14.4),
      control2: CGPoint(x: 31.0, y: 17.0)
    )
    path.addCurve(
      to: CGPoint(x: 26.0, y: 24.5),
      control1: CGPoint(x: 31.0, y: 22.9),
      control2: CGPoint(x: 29.0, y: 24.5)
    )
    path.closeSubpath()
    return path
  }

  /// ECG waveform polyline matching `icon/app-icon-small.svg` in 32x32 coordinates.
  private static func makeECGPath() -> CGPath {
    let path = CGMutablePath()
    let points: [CGPoint] = [
      CGPoint(x: 3.0, y: 18.5),
      CGPoint(x: 10.5, y: 18.5),
      CGPoint(x: 12.6, y: 18.5),
      CGPoint(x: 14.3, y: 13.5),
      CGPoint(x: 16.8, y: 22.8),
      CGPoint(x: 19.1, y: 15.6),
      CGPoint(x: 20.6, y: 18.5),
      CGPoint(x: 29.0, y: 18.5),
    ]
    path.addLines(between: points)
    return path
  }
}
