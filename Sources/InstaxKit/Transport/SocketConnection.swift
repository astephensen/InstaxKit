import Foundation
import Network

/// Actor managing TCP socket connection to Instax printers.
public actor SocketConnection {
  private var connection: NWConnection?
  private let host: String
  private let port: UInt16
  private let queue = DispatchQueue(label: "com.instaxkit.socket")

  public init(host: String, port: UInt16 = 8080) {
    self.host = host
    self.port = port
  }

  /// Connect to the printer.
  public func connect(timeout: TimeInterval = 5) async throws {
    let timeoutNanoseconds = try Self.timeoutNanoseconds(from: timeout)
    guard let nwPort = NWEndpoint.Port(rawValue: port) else {
      throw ConnectionError.connectionFailed("Invalid port: \(port)")
    }

    let endpoint = NWEndpoint.hostPort(
      host: NWEndpoint.Host(host),
      port: nwPort
    )

    let parameters = NWParameters.tcp
    parameters.prohibitedInterfaceTypes = [.cellular]

    connection?.cancel()

    let newConnection = NWConnection(to: endpoint, using: parameters)
    connection = newConnection
    let connectionQueue = queue

    do {
      try await withThrowingTaskGroup(of: Void.self) { group in
        group.addTask {
          try await Self.waitUntilReady(newConnection, queue: connectionQueue)
        }
        group.addTask {
          try await Task.sleep(nanoseconds: timeoutNanoseconds)
          newConnection.cancel()
          throw ConnectionError.timeout
        }

        defer { group.cancelAll() }
        guard let result = try await group.next() else {
          throw ConnectionError.cancelled
        }
        return result
      }
    } catch {
      newConnection.cancel()
      if connection === newConnection {
        connection = nil
      }
      throw error
    }
  }

  /// Send data to the printer.
  public func send(_ data: Data) async throws {
    guard let connection else {
      throw ConnectionError.notConnected
    }

    Logger.shared.logPacket("SEND", data: data)

    return try await withCheckedThrowingContinuation { continuation in
      connection.send(content: data, completion: .contentProcessed { error in
        if let error {
          continuation.resume(throwing: ConnectionError.sendFailed(error.localizedDescription))
        } else {
          continuation.resume()
        }
      })
    }
  }

  /// Receive data from the printer.
  public func receive(timeout: TimeInterval = 5) async throws -> Data {
    guard let connection else {
      throw ConnectionError.notConnected
    }

    // First, read the header to get the packet length
    let headerData = try await receiveExact(4, from: connection, timeout: timeout)
    let packetLength = Int((UInt16(headerData[2]) << 8) | UInt16(headerData[3]))

    // Read the rest of the packet
    let remainingLength = packetLength - 4
    guard remainingLength > 0 else {
      return headerData
    }

    let remainingData = try await receiveExact(remainingLength, from: connection, timeout: timeout)
    let fullPacket = headerData + remainingData

    Logger.shared.logPacket("RECV", data: fullPacket)
    return fullPacket
  }

  private func receiveExact(_ length: Int, from connection: NWConnection, timeout: TimeInterval) async throws -> Data {
    guard length > 0 else { return Data() }
    let timeoutNanoseconds = try Self.timeoutNanoseconds(from: timeout)

    return try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { continuation in
        let completionState = CompletionState()
        let timeoutTask = Task {
          do {
            try await Task.sleep(nanoseconds: timeoutNanoseconds)
          } catch is CancellationError {
            return
          } catch {
            guard completionState.tryComplete() else { return }
            connection.cancel()
            continuation.resume(throwing: error)
            return
          }

          guard completionState.tryComplete() else { return }
          connection.cancel()
          continuation.resume(throwing: ConnectionError.timeout)
        }

        connection.receive(minimumIncompleteLength: length, maximumLength: length) { data, _, _, error in
          guard completionState.tryComplete() else { return }
          timeoutTask.cancel()

          if let error {
            continuation.resume(throwing: ConnectionError.receiveFailed(error.localizedDescription))
          } else if let data, data.count >= length {
            continuation.resume(returning: data)
          } else if let data {
            continuation.resume(
              throwing: ConnectionError.incompleteData(expected: length, received: data.count)
            )
          } else {
            continuation.resume(throwing: ConnectionError.noData)
          }
        }
      }
    } onCancel: {
      connection.cancel()
    }
  }

  private nonisolated static func waitUntilReady(
    _ connection: NWConnection,
    queue: DispatchQueue
  ) async throws {
    try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { continuation in
        let completionState = CompletionState()

        connection.stateUpdateHandler = { state in
          guard completionState.tryCompleteIfTerminal(state) else { return }

          switch state {
          case .ready:
            continuation.resume()
          case let .failed(error):
            continuation.resume(throwing: ConnectionError.connectionFailed(error.localizedDescription))
          case .cancelled:
            continuation.resume(throwing: ConnectionError.cancelled)
          default:
            break
          }
        }

        connection.start(queue: queue)
      }
    } onCancel: {
      connection.cancel()
    }
  }

  private nonisolated static func timeoutNanoseconds(from timeout: TimeInterval) throws -> UInt64 {
    let maximumSeconds = Double(UInt64.max) / 1_000_000_000
    guard timeout.isFinite, timeout > 0, timeout <= maximumSeconds else {
      throw ConnectionError.timeout
    }
    return UInt64(timeout * 1_000_000_000)
  }

  /// Close the connection.
  public func close() {
    if let connection {
      switch connection.state {
      case .cancelled, .failed:
        // Already terminated, don't cancel again
        break
      default:
        connection.cancel()
      }
    }
    connection = nil
  }

  /// Check if connected.
  public var isConnected: Bool {
    guard let connection else { return false }
    return connection.state == .ready
  }
}

/// Thread-safe completion state tracker for continuations.
private final class CompletionState: @unchecked Sendable {
  private let lock = NSLock()
  private var didComplete = false

  /// Attempts to mark as complete. Returns true if this is the first call, false otherwise.
  func tryComplete() -> Bool {
    lock.lock()
    defer { lock.unlock() }
    guard !didComplete else { return false }
    didComplete = true
    return true
  }

  func tryCompleteIfTerminal(_ state: NWConnection.State) -> Bool {
    switch state {
    case .ready, .failed, .cancelled:
      tryComplete()
    default:
      false
    }
  }
}

/// Connection errors.
public enum ConnectionError: Error, Sendable, CustomStringConvertible, LocalizedError {
  case notConnected
  case connectionFailed(String)
  case sendFailed(String)
  case receiveFailed(String)
  case timeout
  case cancelled
  case noData
  case incompleteData(expected: Int, received: Int)

  public var description: String {
    switch self {
    case .notConnected:
      "Not connected to printer"
    case let .connectionFailed(message):
      "Connection failed: \(message)"
    case let .sendFailed(message):
      "Send failed: \(message)"
    case let .receiveFailed(message):
      "Receive failed: \(message)"
    case .timeout:
      "Operation timed out"
    case .cancelled:
      "Connection cancelled"
    case .noData:
      "No data received"
    case let .incompleteData(expected, received):
      "Incomplete data: expected \(expected) bytes, received \(received)"
    }
  }

  public var errorDescription: String? { description }
}
