import Foundation
import InstaxKit
import Network

/// Mock Instax printer for testing without hardware.
public actor MockPrinter {
  private let port: UInt16
  private var listener: NWListener?
  private var connections: [NWConnection] = []
  private let queue = DispatchQueue(label: "com.instaxkit.mockserver")
  private let outputDirectory: URL?

  public var battery: Int = 5
  public var printsRemaining: Int = 10
  public var totalPrints: UInt32 = 100
  public let model: PrinterModel
  public var forcedReturnCode: ResponseCode?
  public private(set) var listeningPort: UInt16?

  private let encoder = PacketEncoder()
  private let decoder = PacketDecoder()

  private var receivedImageData = Data()
  private var expectedImageLength: UInt32 = 0

  public init(
    port: UInt16 = 8080,
    battery: Int = 5,
    printsRemaining: Int = 10,
    model: PrinterModel = .sp2,
    forcedReturnCode: ResponseCode? = nil,
    outputDirectory: URL? = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
  ) {
    self.port = port
    self.battery = min(max(battery, 0), 7)
    self.printsRemaining = min(max(printsRemaining, 0), 15)
    self.model = model
    self.forcedReturnCode = forcedReturnCode
    self.outputDirectory = outputDirectory
  }

  public var receivedImageByteCount: Int { receivedImageData.count }

  private var modelName: String {
    model.displayName
  }

  private var responseCode: ResponseCode {
    forcedReturnCode ?? .ready
  }

  /// Start the mock server.
  public func start() async throws {
    guard listener == nil else { throw MockServerError.alreadyRunning }

    let parameters = NWParameters.tcp
    let requestedPort = port == 0 ? NWEndpoint.Port.any : NWEndpoint.Port(rawValue: port)!
    let listener = try NWListener(using: parameters, on: requestedPort)
    self.listener = listener
    listener.newConnectionHandler = { [weak self] connection in
      Task { [weak self] in
        await self?.handleConnection(connection)
      }
    }

    do {
      try await withTaskCancellationHandler {
        try await withCheckedThrowingContinuation { continuation in
          let completionState = ListenerStartState()
          listener.stateUpdateHandler = { state in
            switch state {
            case .ready:
              guard completionState.tryComplete() else { return }
              continuation.resume()
            case let .failed(error):
              guard completionState.tryComplete() else { return }
              continuation.resume(throwing: error)
            case .cancelled:
              guard completionState.tryComplete() else { return }
              continuation.resume(throwing: MockServerError.listenerCancelled)
            default:
              break
            }
          }

          listener.start(queue: queue)
        }
      } onCancel: {
        listener.cancel()
      }
    } catch {
      listener.cancel()
      self.listener = nil
      throw error
    }

    listeningPort = listener.port?.rawValue
    print("Mock printer listening on port \(listeningPort ?? port)")
  }

  /// Stop the mock server.
  public func stop() {
    listener?.cancel()
    listener = nil
    listeningPort = nil
    for connection in connections {
      connection.cancel()
    }
    connections.removeAll()
  }

  private func handleConnection(_ connection: NWConnection) {
    connections.append(connection)

    connection.stateUpdateHandler = { state in
      switch state {
      case .ready:
        print("Client connected")
        Task { [weak self] in
          await self?.receiveData(from: connection)
        }
      case let .failed(error):
        print("Connection failed: \(error)")
        Task { [weak self] in
          await self?.removeConnection(connection)
        }
      case .cancelled:
        print("Client disconnected")
        Task { [weak self] in
          await self?.removeConnection(connection)
        }
      default:
        break
      }
    }

    connection.start(queue: queue)
  }

  private func removeConnection(_ connection: NWConnection) {
    connections.removeAll { $0 === connection }
  }

  private func receiveData(from connection: NWConnection) async {
    while true {
      do {
        let data = try await receivePacket(from: connection)
        let response = try await handlePacket(data)
        connection.send(content: response, completion: .contentProcessed { error in
          if let error {
            print("Send error: \(error)")
          }
        })
      } catch {
        print("Receive error: \(error)")
        connection.cancel()
        removeConnection(connection)
        break
      }
    }
  }

  private func receivePacket(from connection: NWConnection) async throws -> Data {
    // First read 4 bytes to get length
    let header = try await receiveExact(4, from: connection)
    let length = Int((UInt16(header[2]) << 8) | UInt16(header[3]))
    guard length >= 4 else { throw MockServerError.invalidPacket }

    // Read the rest
    let remaining = try await receiveExact(length - 4, from: connection)
    return header + remaining
  }

  private func receiveExact(_ count: Int, from connection: NWConnection) async throws -> Data {
    guard count > 0 else { return Data() }

    var result = Data()
    while result.count < count {
      let remaining = count - result.count
      let chunk = try await receiveChunk(maximumLength: remaining, from: connection)
      guard !chunk.isEmpty else { throw MockServerError.noData }
      result.append(chunk)
    }
    return result
  }

  private func receiveChunk(maximumLength: Int, from connection: NWConnection) async throws -> Data {
    try await withCheckedThrowingContinuation { continuation in
      connection.receive(minimumIncompleteLength: 1, maximumLength: maximumLength) { data, _, _, error in
        if let error {
          continuation.resume(throwing: error)
        } else if let data {
          continuation.resume(returning: data)
        } else {
          continuation.resume(throwing: MockServerError.noData)
        }
      }
    }
  }

  private func handlePacket(_ data: Data) async throws -> Data {
    let packet = try decoder.decode(data)
    let sessionTime = packet.header.sessionTime

    print("Received: \(packet.header.type)")

    switch packet.header.type {
    case .printerVersion:
      let payload = VersionPayload(firmware: "01.02", hardware: "01.00")
      return encoder.encodeResponse(
        type: .printerVersion,
        sessionTime: sessionTime,
        returnCode: responseCode,
        battery: battery,
        printsRemaining: printsRemaining,
        payload: payload.encode()
      )

    case .modelName:
      let payload = ModelNamePayload(modelName: modelName)
      return encoder.encodeResponse(
        type: .modelName,
        sessionTime: sessionTime,
        returnCode: responseCode,
        battery: battery,
        printsRemaining: printsRemaining,
        payload: payload.encode()
      )

    case .printCount:
      let payload = PrintCountPayload(printHistory: totalPrints)
      return encoder.encodeResponse(
        type: .printCount,
        sessionTime: sessionTime,
        returnCode: responseCode,
        battery: battery,
        printsRemaining: printsRemaining,
        payload: payload.encode()
      )

    case .specifications:
      let payload = SpecificationsPayload(
        maxWidth: UInt16(model.imageWidth),
        maxHeight: UInt16(model.imageHeight),
        maxColors: 256,
        maxMessageSize: UInt16(model.segmentSize)
      )
      return encoder.encodeResponse(
        type: .specifications,
        sessionTime: sessionTime,
        returnCode: responseCode,
        battery: battery,
        printsRemaining: printsRemaining,
        payload: payload.encode()
      )

    case .prePrint:
      let prePrint = try packet.decodePayload(PrePrintPayload.self)
      let response = PrePrintPayload(commandNumber: prePrint.commandNumber, responseNumber: prePrint.commandNumber)
      return encoder.encodeResponse(
        type: .prePrint,
        sessionTime: sessionTime,
        returnCode: responseCode,
        battery: battery,
        printsRemaining: printsRemaining,
        payload: response.encode()
      )

    case .lockDevice:
      return encoder.encodeResponse(
        type: .lockDevice,
        sessionTime: sessionTime,
        returnCode: responseCode,
        battery: battery,
        printsRemaining: printsRemaining
      )

    case .reset:
      receivedImageData = Data()
      return encoder.encodeResponse(
        type: .reset,
        sessionTime: sessionTime,
        returnCode: responseCode,
        battery: battery,
        printsRemaining: printsRemaining
      )

    case .prepImage:
      let prep = try packet.decodePayload(PrepImagePayload.self)
      expectedImageLength = prep.imageLength
      receivedImageData = Data()
      print("Preparing for image of \(expectedImageLength) bytes (\(model) printer)")
      let response = PrepImagePayload(imageLength: prep.imageLength, maxLength: UInt16(model.segmentSize))
      return encoder.encodeResponse(
        type: .prepImage,
        sessionTime: sessionTime,
        returnCode: responseCode,
        battery: battery,
        printsRemaining: printsRemaining,
        payload: response.encode()
      )

    case .sendImage:
      let imagePacket = try packet.decodePayload(SendImagePayload.self)
      receivedImageData.append(imagePacket.imageData)
      print(
        "Received segment \(imagePacket.sequenceNumber), total: \(receivedImageData.count)/\(expectedImageLength) bytes"
      )
      let response = SendImagePayload(sequenceNumber: imagePacket.sequenceNumber)
      return encoder.encodeResponse(
        type: .sendImage,
        sessionTime: sessionTime,
        returnCode: responseCode,
        battery: battery,
        printsRemaining: printsRemaining,
        payload: response.encode()
      )

    case .type83:
      print("Print initiated! Received \(receivedImageData.count) bytes of image data")
      // Save the image if we received a complete one
      if receivedImageData.count > 0 {
        saveReceivedImage()
      }
      return encoder.encodeResponse(
        type: .type83,
        sessionTime: sessionTime,
        returnCode: responseCode,
        battery: battery,
        printsRemaining: printsRemaining
      )

    case .type195:
      return encoder.encodeResponse(
        type: .type195,
        sessionTime: sessionTime,
        returnCode: responseCode,
        battery: battery,
        printsRemaining: printsRemaining
      )

    case .setLockState:
      let payload = LockStatePayload(value: 0)
      return encoder.encodeResponse(
        type: .setLockState,
        sessionTime: sessionTime,
        returnCode: responseCode,
        battery: battery,
        printsRemaining: printsRemaining,
        payload: payload.encode()
      )

    default:
      return encoder.encodeResponse(
        type: packet.header.type,
        sessionTime: sessionTime,
        returnCode: responseCode,
        battery: battery,
        printsRemaining: printsRemaining
      )
    }
  }

  private func saveReceivedImage() {
    guard let outputDirectory else { return }
    let filename = "received_image_\(Date().timeIntervalSince1970).raw"
    let fileURL = outputDirectory.appendingPathComponent(filename)

    do {
      try receivedImageData.write(to: fileURL)
      print("Saved received image to: \(fileURL.path)")
    } catch {
      print("Failed to save image: \(error)")
    }
  }
}

/// Mock server errors.
public enum MockServerError: Error, Sendable, LocalizedError {
  case alreadyRunning
  case listenerCancelled
  case noData
  case invalidPacket

  public var errorDescription: String? {
    switch self {
    case .alreadyRunning:
      "The mock printer is already running."
    case .listenerCancelled:
      "The mock printer listener was cancelled before it became ready."
    case .noData:
      "The client closed the connection without sending data."
    case .invalidPacket:
      "The client sent an invalid packet."
    }
  }
}

private final class ListenerStartState: @unchecked Sendable {
  private let lock = NSLock()
  private var completed = false

  func tryComplete() -> Bool {
    lock.lock()
    defer { lock.unlock() }
    guard !completed else { return false }
    completed = true
    return true
  }
}
