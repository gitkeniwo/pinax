import AppKit
import SwiftUI

extension PinaxPalette {
  /// Semantic colours for Public Link Health surfaces (Drop Zone, Inspector,
  /// Settings ▸ Backends, and Gallery banner), swapping between light and dark
  /// appearances via dynamic `NSColor`.
  public enum LinkHealth {
    public enum Token: String, CaseIterable, Sendable {
      case warningIcon
      case warningText
      case warningFill
      case warningStroke
      case warningGlyph
      case successIcon
      case linkAccent
      case secondaryText
      case uncheckedIcon
      case bannerBodyText
    }

    public static func value(_ token: Token, dark: Bool) -> RGBA {
      switch token {
      case .warningIcon:
        return RGBA(hex: dark ? 0xfabd2f : 0xe3a008)
      case .warningText:
        return RGBA(hex: dark ? 0xfabd2f : 0x9a6200)
      case .warningFill:
        return dark ? RGBA(hex: 0xfabd2f, alpha: 0.12) : RGBA(hex: 0xfcf5e1)
      case .warningStroke:
        return dark ? RGBA(hex: 0xfabd2f, alpha: 0.32) : RGBA(hex: 0xeedba3)
      case .warningGlyph:
        return RGBA(hex: dark ? 0x1c1c1e : 0xffffff)
      case .successIcon:
        return RGBA(hex: dark ? 0x6cbf7a : 0x3a9a4c)
      case .linkAccent:
        return RGBA(hex: dark ? 0x83a598 : 0x2f6f7a)
      case .secondaryText:
        return RGBA(hex: dark ? 0x98989d : 0x6e6e73)
      case .uncheckedIcon:
        return RGBA(hex: dark ? 0x8e8e93 : 0xa1a1a6)
      case .bannerBodyText:
        return RGBA(hex: dark ? 0xe5e5ea : 0x3a3a3c)
      }
    }

    public static func nsColor(_ token: Token) -> NSColor {
      NSColor(name: NSColor.Name("pinax.linkHealth.\(token.rawValue)")) { appearance in
        let dark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        return value(token, dark: dark).nsColor
      }
    }

    public static func color(_ token: Token) -> Color {
      Color(nsColor: nsColor(token))
    }

    public static let warningIcon = color(.warningIcon)
    public static let warningText = color(.warningText)
    public static let warningFill = color(.warningFill)
    public static let warningStroke = color(.warningStroke)
    public static let warningGlyph = color(.warningGlyph)
    public static let successIcon = color(.successIcon)
    public static let linkAccent = color(.linkAccent)
    public static let secondaryText = color(.secondaryText)
    public static let uncheckedIcon = color(.uncheckedIcon)
    public static let bannerBodyText = color(.bannerBodyText)
  }
}
