@testable import InstaxKit
import InstaxKitMock
import Testing

struct IntegrationTests {
  @Test
  func autoDetectPrinter() async throws {
    try await withMockPrinter(model: .sp3) { _, port in
      let printer = try await InstaxKit.detectPrinter(host: "127.0.0.1", port: port, pinCode: 1111)
      let info = try await printer.getInfo()

      #expect(await printer.model == .sp3)
      #expect(info.modelName.contains("SP-3"))
    }
  }

  @Test
  func getPrinterInfo() async throws {
    try await withMockPrinter(model: .sp2) { _, port in
      let printer = InstaxPrinter(model: .sp2, host: "127.0.0.1", port: port, pinCode: 1111)
      let info = try await printer.getInfo()

      #expect(info.modelName == "SP-2")
      #expect(info.firmware == "01.02")
      #expect(info.battery == 5)
      #expect(info.printsRemaining == 10)
    }
  }

  @Test
  func successfulConnectionSurvivesItsOriginalTimeout() async throws {
    try await withMockPrinter(model: .sp2) { _, port in
      let connection = SocketConnection(host: "127.0.0.1", port: port)
      try await connection.connect(timeout: 0.1)
      try await Task.sleep(for: .milliseconds(250))
      #expect(await connection.isConnected)
      await connection.close()
    }
  }

  @Test
  func printerErrorResponseIsPropagated() async throws {
    try await withMockPrinter(model: .sp2, forcedReturnCode: .batteryEmpty) { _, port in
      let printer = InstaxPrinter(model: .sp2, host: "127.0.0.1", port: port, pinCode: 1111)

      do {
        _ = try await printer.getInfo()
        Issue.record("Expected the printer error response to be thrown")
      } catch let error as PrintError {
        guard case .printerError(.batteryEmpty) = error else {
          Issue.record("Received the wrong printer error: \(error)")
          return
        }
      }
    }
  }

  @Test(.timeLimit(.minutes(1)))
  func completePrintWorkflowTransfersEveryByte() async throws {
    try await withMockPrinter(model: .sp2) { server, port in
      let printer = InstaxPrinter(model: .sp2, host: "127.0.0.1", port: port, pinCode: 1111)
      let encodedImage = Data(repeating: 127, count: PrinterModel.sp2.totalImageBytes)

      try await printer.print(encodedImage: encodedImage) { _ in }

      #expect(await server.receivedImageByteCount == encodedImage.count)
    }
  }

  private func withMockPrinter<Result: Sendable>(
    model: PrinterModel,
    forcedReturnCode: ResponseCode? = nil,
    operation: @Sendable (MockPrinter, UInt16) async throws -> Result
  ) async throws -> Result {
    let server = MockPrinter(
      port: 0,
      model: model,
      forcedReturnCode: forcedReturnCode,
      outputDirectory: nil
    )
    try await server.start()

    do {
      guard let port = await server.listeningPort else {
        throw MockServerError.listenerCancelled
      }
      let result = try await operation(server, port)
      await server.stop()
      return result
    } catch {
      await server.stop()
      throw error
    }
  }
}
