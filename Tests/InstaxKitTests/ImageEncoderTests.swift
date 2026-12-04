import CoreGraphics
@testable import InstaxKit
import Testing

struct ImageEncoderTests {
  @Test func encodesGrayscaleImageWithoutAssumingRGBStorage() throws {
    let image = try makeGrayscaleImage(width: 600, height: 800, gray: 0.5)
    let data = try InstaxImageEncoder(model: .sp2).encode(image: image)

    #expect(data.count == PrinterModel.sp2.totalImageBytes)
    #expect(abs(Int(data[0]) - Int(data[800])) <= 1)
    #expect(abs(Int(data[0]) - Int(data[1600])) <= 1)
  }

  @Test func normalizesBGRAImageBeforeSeparatingChannels() throws {
    let image = try makeBGRAImage(width: 600, height: 800)
    let data = try InstaxImageEncoder(model: .sp2).encode(image: image)

    #expect(data[0] > 200)
    #expect(data[800] < 64)
    #expect(data[1600] < 64)
  }

  @Test func preservesColorWhenConvertingDisplayP3InputForPrinting() throws {
    let image = try makeDisplayP3Image(width: 600, height: 800)
    let data = try InstaxImageEncoder(model: .sp2).encode(image: image)

    #expect(abs(Int(data[0]) - 209) <= 3)
    #expect(abs(Int(data[800]) - 61) <= 3)
    #expect(abs(Int(data[1600]) - 28) <= 3)
  }

  @Test func SP1JPEGCanBeDecodedByTheSameEncoder() throws {
    let image = try makeBGRAImage(width: 480, height: 640)
    let encoder = InstaxImageEncoder(model: .sp1)
    let data = try encoder.encode(image: image)
    let decoded = try encoder.decode(data)

    #expect(!data.isEmpty)
    #expect(decoded.width == 480)
    #expect(decoded.height == 640)
  }

  private func makeGrayscaleImage(width: Int, height: Int, gray: CGFloat) throws -> CGImage {
    guard let context = CGContext(
      data: nil,
      width: width,
      height: height,
      bitsPerComponent: 8,
      bytesPerRow: width,
      space: CGColorSpaceCreateDeviceGray(),
      bitmapInfo: CGImageAlphaInfo.none.rawValue
    ) else {
      throw ImageError.processingFailed
    }
    context.setFillColor(CGColor(gray: gray, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    guard let image = context.makeImage() else { throw ImageError.processingFailed }
    return image
  }

  private func makeBGRAImage(width: Int, height: Int) throws -> CGImage {
    let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
    guard let context = CGContext(
      data: nil,
      width: width,
      height: height,
      bitsPerComponent: 8,
      bytesPerRow: width * 4,
      space: CGColorSpaceCreateDeviceRGB(),
      bitmapInfo: bitmapInfo
    ) else {
      throw ImageError.processingFailed
    }
    context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    guard let image = context.makeImage() else { throw ImageError.processingFailed }
    return image
  }

  private func makeDisplayP3Image(width: Int, height: Int) throws -> CGImage {
    guard let sRGB = CGColorSpace(name: CGColorSpace.sRGB),
          let displayP3 = CGColorSpace(name: CGColorSpace.displayP3),
          let sourceColor = CGColor(
            colorSpace: sRGB,
            components: [0.82, 0.24, 0.11, 1]
          ),
          let displayP3Color = sourceColor.converted(
            to: displayP3,
            intent: .relativeColorimetric,
            options: nil
          )
    else {
      throw ImageError.processingFailed
    }

    let bitmapInfo = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
    guard let context = CGContext(
      data: nil,
      width: width,
      height: height,
      bitsPerComponent: 8,
      bytesPerRow: width * 4,
      space: displayP3,
      bitmapInfo: bitmapInfo
    ) else {
      throw ImageError.processingFailed
    }
    context.setFillColor(displayP3Color)
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    guard let image = context.makeImage() else { throw ImageError.processingFailed }
    return image
  }
}
