import Foundation

/// An image reduced to at most 256 colors: a palette and one index per pixel.
struct IndexedImage: Equatable {
  struct Color: Hashable {
    var r: UInt8
    var g: UInt8
    var b: UInt8
    var a: UInt8
  }

  let width: Int
  let height: Int
  /// Straight (not premultiplied) colors. Entries with alpha below 255 come
  /// first, so a PNG `tRNS` chunk only has to list those.
  let palette: [Color]
  /// `width * height` palette indices, row by row from the top.
  let indices: [UInt8]
}

/// Reduces an 8-bit RGBA image to an indexed one with at most 256 colors,
/// alpha included.
///
/// The method is variance-based median cut followed by a few rounds of
/// k-means, all in premultiplied RGBA so that fully transparent pixels are
/// one color whatever their RGB. There is no dithering: it breaks up the flat
/// areas of screenshots and icons, which costs far more bytes than it saves
/// in looks, and images that would need it (photos, gradients) fail the
/// quality guard anyway.
///
/// An image with 256 colors or fewer is kept exactly.
enum PNGQuantizer {
  struct Result {
    let image: IndexedImage
    /// Peak signal-to-noise ratio of the indexed image against the source,
    /// in dB over the color channels; `.infinity` when nothing changed.
    let psnr: Double
  }

  static let maximumColors = 256
  /// Above this many distinct colors, the histogram groups nearby colors
  /// (5 bits per color channel, 4 for alpha) instead of keeping each one.
  static let exactHistogramLimit = 1 << 16
  static let refinementRounds = 3
  /// How much k-means may be counted on to gain over median cut, in dB.
  /// An image whose median cut falls further below the guard is refused
  /// without refining.
  static let refinementAllowance = 4.0

  /// Quantizes premultiplied RGBA pixels, four bytes each, `bytesPerRow`
  /// apart. Returns nil when the result's PSNR is below `minimumPSNR`.
  static func quantize(
    pixels: UnsafePointer<UInt8>,
    width: Int,
    height: Int,
    bytesPerRow: Int,
    minimumPSNR: Double
  ) -> Result? {
    guard width > 0, height > 0 else { return nil }
    let histogram =
      ExactHistogram(pixels: pixels, width: width, height: height, bytesPerRow: bytesPerRow)
      .map(Histogram.exact)
      ?? .grouped(
        GroupedHistogram(pixels: pixels, width: width, height: height, bytesPerRow: bytesPerRow))

    let colors = histogram.colors
    let pixelCount = Double(width * height)
    func psnr(squaredError: Double) -> Double {
      let meanSquaredError = squaredError / (pixelCount * 3)
      return meanSquaredError <= 1e-9 ? .infinity : 10 * log10(255 * 255 / meanSquaredError)
    }

    var assignment: [Int]
    var palette: [SIMD4<Double>]
    if colors.count <= maximumColors {
      palette = colors.map(\.mean)
      assignment = Array(0..<colors.count)
    } else {
      let cut = medianCut(colors, into: maximumColors)
      if psnr(squaredError: cut.squaredError + histogram.spread)
        < minimumPSNR - refinementAllowance
      {
        return nil
      }
      palette = cut.palette
      assignment = [Int](repeating: 0, count: colors.count)
      for round in 0...refinementRounds {
        assign(colors, to: palette, into: &assignment)
        if round == refinementRounds { break }
        palette = recentered(colors, assignment: assignment, palette: palette)
      }
    }

    // Squared error over the whole image: each color's distance to its
    // entry, plus the spread inside a group of nearby colors.
    var squaredError = histogram.spread
    for (index, color) in colors.enumerated() {
      let difference = color.mean - palette[assignment[index]]
      squaredError += color.weight * (difference * difference).sum()
    }
    let finalPSNR = psnr(squaredError: squaredError)
    if finalPSNR < minimumPSNR {
      return nil
    }

    // Round the palette to bytes, merge entries that round alike, drop
    // unused ones and put the translucent entries first.
    var used = [Bool](repeating: false, count: palette.count)
    for entry in assignment { used[entry] = true }
    var rounded: [IndexedImage.Color: Int] = [:]
    var finalPalette: [IndexedImage.Color] = []
    var remap = [Int](repeating: 0, count: palette.count)
    for (entry, value) in palette.enumerated() where used[entry] {
      let color = straightColor(value)
      if let existing = rounded[color] {
        remap[entry] = existing
      } else {
        rounded[color] = finalPalette.count
        remap[entry] = finalPalette.count
        finalPalette.append(color)
      }
    }
    let order = finalPalette.indices.sorted {
      let lhs = finalPalette[$0].a == 255 ? 1 : 0
      let rhs = finalPalette[$1].a == 255 ? 1 : 0
      return lhs != rhs ? lhs < rhs : $0 < $1
    }
    var position = [Int](repeating: 0, count: finalPalette.count)
    for (newIndex, oldIndex) in order.enumerated() { position[oldIndex] = newIndex }
    let sortedPalette = order.map { finalPalette[$0] }
    let colorToIndex = assignment.map { UInt8(position[remap[$0]]) }

    let indices = histogram.indices(
      pixels: pixels, width: width, height: height, bytesPerRow: bytesPerRow,
      colorToIndex: colorToIndex)
    return Result(
      image: IndexedImage(width: width, height: height, palette: sortedPalette, indices: indices),
      psnr: finalPSNR)
  }

  // MARK: - Histograms

  struct WeightedColor {
    /// Premultiplied RGBA, 0–255.
    var mean: SIMD4<Double>
    var weight: Double
  }

  @inline(__always)
  static func key(_ row: UnsafePointer<UInt8>, _ x: Int) -> UInt32 {
    let p = row + x * 4
    if p[3] == 0 { return 0 }
    return UInt32(p[0]) << 24 | UInt32(p[1]) << 16 | UInt32(p[2]) << 8 | UInt32(p[3])
  }

  @inline(__always)
  static func vector(_ key: UInt32) -> SIMD4<Double> {
    SIMD4(
      Double(key >> 24), Double((key >> 16) & 0xFF), Double((key >> 8) & 0xFF),
      Double(key & 0xFF))
  }

  /// Every distinct color, or nil past `exactHistogramLimit`.
  struct ExactHistogram {
    var slots: [UInt32: Int] = [:]
    var colors: [WeightedColor] = []

    init?(pixels: UnsafePointer<UInt8>, width: Int, height: Int, bytesPerRow: Int) {
      var counts: [Int] = []
      var keys: [UInt32] = []
      slots.reserveCapacity(1024)
      for y in 0..<height {
        let row = pixels + y * bytesPerRow
        var x = 0
        while x < width {
          let key = PNGQuantizer.key(row, x)
          var run = 1
          while x + run < width && PNGQuantizer.key(row, x + run) == key { run += 1 }
          if let slot = slots[key] {
            counts[slot] += run
          } else {
            if keys.count == PNGQuantizer.exactHistogramLimit { return nil }
            slots[key] = keys.count
            keys.append(key)
            counts.append(run)
          }
          x += run
        }
      }
      colors = zip(keys, counts).map {
        WeightedColor(mean: PNGQuantizer.vector($0), weight: Double($1))
      }
    }
  }

  /// Colors grouped by their top 5 bits per color channel and 4 for alpha,
  /// each group kept as its mean, count and spread.
  struct GroupedHistogram {
    static let bucketCount = 1 << 19
    /// For each bucket, its position in `colors` plus one, or 0 when empty.
    var slots: [Int32]
    var colors: [WeightedColor] = []
    /// The summed squared distance of every pixel to its group's mean.
    var spread: Double = 0

    @inline(__always)
    static func bucket(_ key: UInt32) -> Int {
      let r: UInt32 = (key >> 27) << 14
      let g: UInt32 = ((key >> 19) & 0x1F) << 9
      let b: UInt32 = ((key >> 11) & 0x1F) << 4
      let a: UInt32 = (key >> 4) & 0x0F
      return Int(r | g | b | a)
    }

    init(pixels: UnsafePointer<UInt8>, width: Int, height: Int, bytesPerRow: Int) {
      slots = [Int32](repeating: 0, count: Self.bucketCount)
      // Flat sums (r, g, b, a, squares) per group: SIMD is slow unoptimized.
      var sums: [Double] = []
      var counts: [Double] = []
      for y in 0..<height {
        let row = pixels + y * bytesPerRow
        var x = 0
        while x < width {
          let key = PNGQuantizer.key(row, x)
          var run = 1
          while x + run < width && PNGQuantizer.key(row, x + run) == key { run += 1 }
          let bucket = Self.bucket(key)
          var slot = Int(slots[bucket]) - 1
          if slot < 0 {
            slot = counts.count
            slots[bucket] = Int32(slot + 1)
            sums.append(contentsOf: [0, 0, 0, 0, 0])
            counts.append(0)
          }
          let n = Double(run)
          let r = Double(key >> 24)
          let g = Double((key >> 16) & 0xFF)
          let b = Double((key >> 8) & 0xFF)
          let a = Double(key & 0xFF)
          sums[slot * 5] += r * n
          sums[slot * 5 + 1] += g * n
          sums[slot * 5 + 2] += b * n
          sums[slot * 5 + 3] += a * n
          sums[slot * 5 + 4] += (r * r + g * g + b * b + a * a) * n
          counts[slot] += n
          x += run
        }
      }
      colors.reserveCapacity(counts.count)
      for slot in counts.indices {
        let n = counts[slot]
        let mean = SIMD4(sums[slot * 5], sums[slot * 5 + 1], sums[slot * 5 + 2], sums[slot * 5 + 3]) / n
        colors.append(WeightedColor(mean: mean, weight: n))
        spread += max(0, sums[slot * 5 + 4] - n * (mean * mean).sum())
      }
    }
  }

  enum Histogram {
    case exact(ExactHistogram)
    case grouped(GroupedHistogram)

    var colors: [WeightedColor] {
      switch self {
      case .exact(let histogram): return histogram.colors
      case .grouped(let histogram): return histogram.colors
      }
    }

    var spread: Double {
      switch self {
      case .exact: return 0
      case .grouped(let histogram): return histogram.spread
      }
    }

    func indices(
      pixels: UnsafePointer<UInt8>, width: Int, height: Int, bytesPerRow: Int,
      colorToIndex: [UInt8]
    ) -> [UInt8] {
      var output = [UInt8](repeating: 0, count: width * height)
      output.withUnsafeMutableBufferPointer { out in
        for y in 0..<height {
          let row = pixels + y * bytesPerRow
          let base = y * width
          var lastKey = UInt32.max
          var lastIndex: UInt8 = 0
          for x in 0..<width {
            let key = PNGQuantizer.key(row, x)
            if key != lastKey {
              lastKey = key
              switch self {
              case .exact(let histogram):
                lastIndex = colorToIndex[histogram.slots[key]!]
              case .grouped(let histogram):
                lastIndex = colorToIndex[Int(histogram.slots[GroupedHistogram.bucket(key)]) - 1]
              }
            }
            out[base + x] = lastIndex
          }
        }
      }
      return output
    }
  }

  // MARK: - Median cut

  struct Box {
    var range: Range<Int>
    var mean: SIMD4<Double>
    /// Weighted sum of squared distances to `mean`.
    var error: Double
    var variance: SIMD4<Double>
  }

  static func box(_ order: [Int], _ range: Range<Int>, _ colors: [WeightedColor]) -> Box {
    var weight = 0.0
    var sum = SIMD4<Double>.zero
    var squares = SIMD4<Double>.zero
    for position in range {
      let color = colors[order[position]]
      weight += color.weight
      sum += color.mean * color.weight
      squares += color.mean * color.mean * color.weight
    }
    let mean = sum / max(weight, 1)
    let variance = pointwiseMax(squares / max(weight, 1) - mean * mean, .zero)
    return Box(range: range, mean: mean, error: variance.sum() * weight, variance: variance)
  }

  /// Up to `count` box means, and the squared error of mapping each color
  /// to its box's mean.
  static func medianCut(_ colors: [WeightedColor], into count: Int)
    -> (palette: [SIMD4<Double>], squaredError: Double)
  {
    var order = Array(colors.indices)
    var boxes = [box(order, 0..<order.count, colors)]
    while boxes.count < count {
      guard
        let target = boxes.indices.filter({ boxes[$0].range.count > 1 })
          .max(by: { boxes[$0].error < boxes[$1].error }),
        boxes[target].error > 0
      else { break }
      let splitting = boxes[target]
      let variance = splitting.variance
      var axis = 0
      for channel in 1..<4 where variance[channel] > variance[axis] { axis = channel }

      let range = splitting.range
      order[range].sort { colors[$0].mean[axis] < colors[$1].mean[axis] }
      // Split where half the weight lies on each side.
      var total = 0.0
      for position in range { total += colors[order[position]].weight }
      var running = 0.0
      var split = range.lowerBound + 1
      for position in range {
        running += colors[order[position]].weight
        if running >= total / 2 {
          split = position + 1
          break
        }
      }
      split = min(max(split, range.lowerBound + 1), range.upperBound - 1)
      boxes[target] = box(order, range.lowerBound..<split, colors)
      boxes.append(box(order, split..<range.upperBound, colors))
    }
    return (boxes.map(\.mean), boxes.reduce(0) { $0 + $1.error })
  }

  // MARK: - K-means

  static func assign(
    _ colors: [WeightedColor], to palette: [SIMD4<Double>], into assignment: inout [Int]
  ) {
    // Flat arrays and scalar math: this loop runs colors × entries times.
    var flat = [Double](repeating: 0, count: palette.count * 4)
    for (entry, value) in palette.enumerated() {
      flat[entry * 4] = value[0]
      flat[entry * 4 + 1] = value[1]
      flat[entry * 4 + 2] = value[2]
      flat[entry * 4 + 3] = value[3]
    }
    let entryCount = palette.count
    flat.withUnsafeBufferPointer { entries in
      for index in colors.indices {
        let mean = colors[index].mean
        let r = mean[0]
        let g = mean[1]
        let b = mean[2]
        let a = mean[3]
        func distance(_ entry: Int) -> Double {
          let dr = r - entries[entry * 4]
          let dg = g - entries[entry * 4 + 1]
          let db = b - entries[entry * 4 + 2]
          let da = a - entries[entry * 4 + 3]
          return dr * dr + dg * dg + db * db + da * da
        }
        var best = assignment[index] < entryCount ? assignment[index] : 0
        var bestDistance = distance(best)
        if bestDistance == 0 { continue }
        for entry in 0..<entryCount {
          let d = distance(entry)
          if d < bestDistance {
            bestDistance = d
            best = entry
          }
        }
        assignment[index] = best
      }
    }
  }

  static func recentered(
    _ colors: [WeightedColor], assignment: [Int], palette: [SIMD4<Double>]
  ) -> [SIMD4<Double>] {
    var sums = [SIMD4<Double>](repeating: .zero, count: palette.count)
    var weights = [Double](repeating: 0, count: palette.count)
    for (index, color) in colors.enumerated() {
      sums[assignment[index]] += color.mean * color.weight
      weights[assignment[index]] += color.weight
    }
    return palette.indices.map { weights[$0] > 0 ? sums[$0] / weights[$0] : palette[$0] }
  }

  // MARK: - Output

  /// A premultiplied palette entry as straight 8-bit RGBA.
  static func straightColor(_ value: SIMD4<Double>) -> IndexedImage.Color {
    func byte(_ v: Double) -> UInt8 { UInt8(max(0, min(255, v.rounded()))) }
    let alpha = byte(value[3])
    if alpha == 0 { return IndexedImage.Color(r: 0, g: 0, b: 0, a: 0) }
    let scale = 255 / Double(alpha)
    return IndexedImage.Color(
      r: byte(value[0] * scale), g: byte(value[1] * scale), b: byte(value[2] * scale), a: alpha)
  }
}
