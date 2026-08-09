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
}
