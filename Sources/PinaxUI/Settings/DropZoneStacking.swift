import AppKit
import CoreGraphics

/// Where the upload zone and the compress zone go when both are on. Apart
/// they sit at their corners as one zone does. On one side of the screen,
/// when the two do not fit one above the other, each takes half the height
/// left after three 12 pt gaps; in one corner the compress zone sits
/// against the upload zone, 12 pt from it (below it at the top, above it
/// at the bottom). The width never changes.
public enum DropZoneStacking {
  public static let gap: CGFloat = 12

  public struct Frames: Equatable {
    public let upload: NSRect
    public let compress: NSRect?
  }

  /// - Parameter compress: the compress zone's corner, nil while it is off.
  public static func frames(
    upload: DropZoneCorner, compress: DropZoneCorner?, size: CGSize, visibleFrame: NSRect,
    margin: CGFloat = DropZonePlacement.margin
  ) -> Frames {
    func atCorner(_ corner: DropZoneCorner, _ size: CGSize) -> NSRect {
      NSRect(
        origin: DropZonePlacement.origin(
          corner: corner, panelSize: size, visibleFrame: visibleFrame, margin: margin),
        size: size)
    }
    guard let compress else {
      return Frames(upload: atCorner(upload, size), compress: nil)
    }
    guard upload.isRight == compress.isRight else {
      return Frames(upload: atCorner(upload, size), compress: atCorner(compress, size))
    }
    let fits = 2 * size.height + 2 * margin + gap <= visibleFrame.height
    if fits && upload != compress {
      return Frames(upload: atCorner(upload, size), compress: atCorner(compress, size))
    }
    let height = fits ? size.height : max(0, min(size.height, (visibleFrame.height - 3 * gap) / 2))
    let edge = fits ? margin : gap
    let stacked = CGSize(width: size.width, height: height)
    let uploadX = DropZonePlacement.origin(
      corner: upload, panelSize: stacked, visibleFrame: visibleFrame, margin: margin
    ).x
    let compressX = DropZonePlacement.origin(
      corner: compress, panelSize: stacked, visibleFrame: visibleFrame, margin: margin
    ).x
    let top = visibleFrame.maxY - edge - height
    let bottom = visibleFrame.minY + edge
    // The upload zone keeps its own end of the side; the compress zone
    // takes the other (in one corner it sits against the upload zone, and
    // shrunk to half the height, that is the other end too).
    let uploadOnTop = upload.isTop
    let uploadY: CGFloat
    let compressY: CGFloat
    if upload == compress && fits {
      if upload.isTop {
        uploadY = top
        compressY = top - gap - height
      } else {
        uploadY = bottom
        compressY = bottom + height + gap
      }
    } else {
      uploadY = uploadOnTop ? top : bottom
      compressY = uploadOnTop ? bottom : top
    }
    return Frames(
      upload: NSRect(x: uploadX, y: uploadY, width: size.width, height: height),
      compress: NSRect(x: compressX, y: compressY, width: size.width, height: height))
  }
}

extension DropZoneCorner {
  var isRight: Bool { self == .topRight || self == .bottomRight }
  var isTop: Bool { self == .topLeft || self == .topRight }
}
