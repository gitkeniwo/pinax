import AppKit
import CoreGraphics

/// Where the upload zone and the compress zone go when both are on, each
/// at its own size. Apart they sit at their corners as one zone does. On
/// one side of the screen, when the two do not fit one above the other,
/// each takes at most half the height left after three 12 pt gaps; in one
/// corner the compress zone sits against the upload zone, 12 pt from it
/// (below it at the top, above it at the bottom). Widths never change.
public enum DropZoneStacking {
  public static let gap: CGFloat = 12

  public struct Frames: Equatable {
    public let upload: NSRect
    public let compress: NSRect?
  }

  /// Both zones at one size.
  public static func frames(
    upload: DropZoneCorner, compress: DropZoneCorner?, size: CGSize, visibleFrame: NSRect,
    margin: CGFloat = DropZonePlacement.margin
  ) -> Frames {
    frames(
      upload: upload, compress: compress, uploadSize: size, compressSize: size,
      visibleFrame: visibleFrame, margin: margin)
  }

  /// The tallest a zone can be left at: where it shares a side with the
  /// other zone, a height that no longer fits beside it snaps to half the
  /// side on release, so a drag stops at the larger of what fits and that
  /// half. Otherwise the Settings maximum.
  public static func maxHeight(
    ownCorner: DropZoneCorner, otherCorner: DropZoneCorner?, otherHeight: CGFloat,
    visibleFrame: NSRect, margin: CGFloat = DropZonePlacement.margin,
    maxLimit: CGFloat = CGFloat(DropZoneSize.heightRange.upperBound)
  ) -> CGFloat {
    let limit = maxLimit
    guard let otherCorner, otherCorner.isRight == ownCorner.isRight else { return limit }
    let fitting = visibleFrame.height - 2 * margin - gap - otherHeight
    let half = max(0, (visibleFrame.height - 3 * gap) / 2)
    return min(limit, max(fitting, half))
  }

  /// - Parameter compress: the compress zone's corner, nil while it is off.
  public static func frames(
    upload: DropZoneCorner, compress: DropZoneCorner?, uploadSize: CGSize, compressSize: CGSize,
    visibleFrame: NSRect, margin: CGFloat = DropZonePlacement.margin
  ) -> Frames {
    func atCorner(_ corner: DropZoneCorner, _ size: CGSize) -> NSRect {
      NSRect(
        origin: DropZonePlacement.origin(
          corner: corner, panelSize: size, visibleFrame: visibleFrame, margin: margin),
        size: size)
    }
    guard let compress else {
      return Frames(upload: atCorner(upload, uploadSize), compress: nil)
    }
    guard upload.isRight == compress.isRight else {
      return Frames(
        upload: atCorner(upload, uploadSize), compress: atCorner(compress, compressSize))
    }
    let fits =
      uploadSize.height + compressSize.height + 2 * margin + gap <= visibleFrame.height
    if fits && upload != compress {
      return Frames(
        upload: atCorner(upload, uploadSize), compress: atCorner(compress, compressSize))
    }
    let half = max(0, (visibleFrame.height - 3 * gap) / 2)
    let uploadStacked = CGSize(
      width: uploadSize.width, height: fits ? uploadSize.height : min(uploadSize.height, half))
    let compressStacked = CGSize(
      width: compressSize.width,
      height: fits ? compressSize.height : min(compressSize.height, half))
    let edge = fits ? margin : gap
    let uploadX = DropZonePlacement.origin(
      corner: upload, panelSize: uploadStacked, visibleFrame: visibleFrame, margin: margin
    ).x
    let compressX = DropZonePlacement.origin(
      corner: compress, panelSize: compressStacked, visibleFrame: visibleFrame, margin: margin
    ).x
    let top = visibleFrame.maxY - edge
    let bottom = visibleFrame.minY + edge
    // The upload zone keeps its own end of the side; the compress zone
    // takes the other (in one corner it sits against the upload zone, and
    // shrunk to half the height, that is the other end too).
    let uploadY: CGFloat
    let compressY: CGFloat
    if upload == compress && fits {
      if upload.isTop {
        uploadY = top - uploadStacked.height
        compressY = uploadY - gap - compressStacked.height
      } else {
        uploadY = bottom
        compressY = bottom + uploadStacked.height + gap
      }
    } else if upload.isTop {
      uploadY = top - uploadStacked.height
      compressY = bottom
    } else {
      uploadY = bottom
      compressY = top - compressStacked.height
    }
    return Frames(
      upload: NSRect(origin: NSPoint(x: uploadX, y: uploadY), size: uploadStacked),
      compress: NSRect(origin: NSPoint(x: compressX, y: compressY), size: compressStacked))
  }
}

extension DropZoneCorner {
  var isRight: Bool { self == .topRight || self == .bottomRight }
  var isTop: Bool { self == .topLeft || self == .topRight }
}
