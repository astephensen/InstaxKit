@testable import InstaxKit
import Testing

struct DetectionTests {
  @Test func printerDetectionErrorDescription() {
    let error = PrinterDetectionError.unknownModel("SP-0")
    #expect(error.description == "Unknown printer model: SP-0. Expected SP-1, SP-2, or SP-3.")
  }
}
