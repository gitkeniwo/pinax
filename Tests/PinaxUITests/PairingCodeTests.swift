import AppKit
import CoreImage
@testable import PinaxUI
import SwiftUI
import Testing
import Vision

/// The styled pairing code still reads as a QR code.
@MainActor
@Suite struct PairingCodeTests {
  private func payload(_ length: Int) -> String {
    let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_")
    var state: UInt64 = 0x9E37_79B9_7F4A_7C15 &+ UInt64(length)
    let prefix = "pinax-pair:1:"
    return prefix
      + String(
        (0..<length - prefix.count).map { _ in
          state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
          return alphabet[Int(state >> 58)]
        })
  }

  private func render(_ code: PairingCode, scale: CGFloat) throws -> CGImage {
    let renderer = ImageRenderer(content: PairingCodeView(code: code).padding(20).background(.black))
    renderer.scale = scale
    return try #require(renderer.cgImage)
  }

  /// As a camera a little out of focus sees it from further away.
  private func degraded(_ image: CGImage, scale: CGFloat, blur: Double) throws -> CGImage {
    let source = CIImage(cgImage: image)
    let small = source.applyingFilter("CILanczosScaleTransform", parameters: ["inputScale": scale])
    let extent = small.extent.integral
    let result = small.clampedToExtent().applyingGaussianBlur(sigma: blur).cropped(to: extent)
    return try #require(CIContext().createCGImage(result, from: extent))
  }

  private func visionReads(_ image: CGImage) throws -> [String] {
    let request = VNDetectBarcodesRequest()
    request.symbologies = [.qr]
    try VNImageRequestHandler(cgImage: image).perform([request])
    return (request.results ?? []).compactMap(\.payloadStringValue)
  }

  @Test("Codes of 300, 500 and 800 characters are read back at 1x and 2x, also smaller and blurred",
    arguments: [300, 500, 800], [1.0, 2.0])
  func readsBack(length: Int, scale: Double) throws {
    let text = payload(length)
    let code = try #require(PairingCode(text))
    let image = try render(code, scale: scale)
    #expect(try visionReads(image) == [text], "full size")
    let small = try degraded(image, scale: 0.6, blur: 0)
    #expect(try visionReads(small) == [text], "at 60 %")
    let blurred = try degraded(image, scale: 0.6, blur: 0.5 * scale)
    #expect(try visionReads(blurred) == [text], "at 60 %, blurred")
  }

  @Test("The symbol covers under a third of what the correction level restores; the border is four modules",
    arguments: [300, 400, 500, 750, 800])
  func leavesRoomForErrors(length: Int) throws {
    let code = try #require(PairingCode(payload(length)))
    let covered = code.clearedShare
    #expect(covered > 0.02 && covered < 0.05, "\(covered)")
    #expect(code.clearing.lowerBound == code.size - code.clearing.upperBound)
    for scale in [1.0, 2.0] {
      let module = PairingCodeView.moduleSize(code, displayScale: scale)
      let border = (DesignMetrics.devices.codeCardSize - CGFloat(code.size) * module) / 2
      #expect(border >= CGFloat(PairingCode.quietZone) * module)
      #expect(module >= 3, "\(length) at \(scale)x: \(module)")
    }
  }

  @Test("Every ink stands 7:1 or more against the card")
  func contrast() {
    func luminance(_ value: PinaxPalette.RGBA) -> Double {
      func linear(_ channel: Int) -> Double {
        let c = Double(channel) / 255
        return c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
      }
      return 0.2126 * linear(value.r) + 0.7152 * linear(value.g) + 0.0722 * linear(value.b)
    }
    let card = luminance(PinaxPalette.Devices.codeCardValue)
    for ink in PinaxPalette.Devices.codeInkValues {
      let ratio = (card + 0.05) / (luminance(ink) + 0.05)
      #expect(ratio >= 7, "\(ink): \(ratio)")
    }
  }

  @Test("Text too long for a QR code gives none")
  func tooLong() {
    #expect(PairingCode(String(repeating: "x", count: 4000)) == nil)
  }
}
