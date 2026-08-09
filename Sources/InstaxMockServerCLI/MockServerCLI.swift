import ArgumentParser
import Foundation
import InstaxKit
import InstaxKitMock

@main
struct MockServerCLI: AsyncParsableCommand {
  static let configuration = CommandConfiguration(
    commandName: "instax-mock-server",
    abstract: "Mock Instax printer for testing"
  )

  @Option(name: .shortAndLong, help: "Port to listen on")
  var port: UInt16 = 8080

  @Option(name: .shortAndLong, help: "Battery level (0-7)")
  var battery: Int = 5

  @Option(name: .long, help: "Prints remaining (0-15)")
  var prints: Int = 10

  @Option(name: .shortAndLong, help: "Printer model (sp1, sp2, or sp3)")
  var model: String = "sp2"

  func validate() throws {
    guard 0 ... 7 ~= battery else {
      throw ValidationError("Battery level must be between 0 and 7.")
    }
    guard 0 ... 15 ~= prints else {
      throw ValidationError("Prints remaining must be between 0 and 15.")
    }
  }

  func run() async throws {
    guard let printerModel = PrinterModel(fromInput: model) else {
      throw ValidationError("Unknown printer model: \(model). Use 'sp1', 'sp2', or 'sp3'.")
    }

    print("Starting mock Instax printer...")
    print("  Port:     \(port)")
    print("  Model:    \(printerModel.displayName)")
    print("  Battery:  \(battery)/7")
    print("  Prints:   \(prints)")
    print()

    let server = MockPrinter(
      port: port,
      battery: battery,
      printsRemaining: prints,
      model: printerModel
    )

    try await server.start()

    print("Press Ctrl+C to stop")
    print()

    while !Task.isCancelled {
      try await Task.sleep(nanoseconds: 60_000_000_000)
    }
  }
}
