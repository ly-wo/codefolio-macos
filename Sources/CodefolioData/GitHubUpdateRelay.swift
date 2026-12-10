import Foundation
import Network

/// Gives Sparkle the signed Release bytes over a per-check loopback address.
/// Sparkle never receives the GitHub access token.
package final class GitHubUpdateRelay {
  private let feed: Data
  private let release: GitHubUpdateRelease?
  private let listener: NWListener
  private let queue = DispatchQueue(label: "app.codefolio.private-updates")
  private let pathPrefix = UUID().uuidString
  private let lock = NSLock()
  private var authorizedAssets: [String: GitHubUpdateRelease.Asset] = [:]
  package let feedURL: URL

  package static func open(release: GitHubUpdateRelease) async throws -> GitHubUpdateRelay {
    try await open(feed: release.appcast, release: release)
  }

  package static func open(feed: Data, release: GitHubUpdateRelease? = nil) async throws -> GitHubUpdateRelay {
    let parameters = NWParameters.tcp
    parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
    let listener = try NWListener(using: parameters)
    // Install a handler before starting. Clients obtain the address only after it is ready.
    listener.newConnectionHandler = { $0.cancel() }
    let port: NWEndpoint.Port = try await withCheckedThrowingContinuation { continuation in
      listener.stateUpdateHandler = { state in
        switch state {
        case .ready:
          listener.stateUpdateHandler = nil
          if let port = listener.port { continuation.resume(returning: port) }
          else { continuation.resume(throwing: URLError(.cannotConnectToHost)) }
        case .failed(let error), .waiting(let error):
          listener.stateUpdateHandler = nil
          listener.cancel()
          continuation.resume(throwing: error)
        default:
          break
        }
      }
      listener.start(queue: DispatchQueue(label: "app.codefolio.private-update-listener"))
    }
    return GitHubUpdateRelay(feed: feed, release: release, listener: listener, port: port)
  }

  private init(feed: Data, release: GitHubUpdateRelease?, listener: NWListener, port: NWEndpoint.Port) {
    self.feed = feed
    self.release = release
    self.listener = listener
    feedURL = URL(string: "http://127.0.0.1:\(port.rawValue)/\(pathPrefix)/appcast.xml")!
    listener.newConnectionHandler = { [weak self] connection in
      guard let self else { connection.cancel(); return }
      connection.start(queue: queue)
      Task { await self.serve(connection) }
    }
  }

  deinit { listener.cancel() }

  package func containsPackage(at originalURL: URL?) -> Bool {
    guard let originalURL else { return false }
    return release?.manifest.package(for: originalURL) != nil
  }

  package func authorizePackage(at originalURL: URL?) -> URL? {
    guard let originalURL, let asset = release?.manifest.package(for: originalURL) else { return nil }
    let location = feedURL.deletingLastPathComponent().appending(path: "asset/\(asset.id)/\(asset.name)")
    lock.withLock { authorizedAssets[location.path(percentEncoded: true)] = asset }
    return location
  }

  private func serve(_ connection: NWConnection) async {
    defer { connection.cancel() }
    do {
      let target = try await readTarget(from: connection)
      if target == feedURL.path(percentEncoded: true) {
        try await sendHeader("200 OK", size: feed.count, type: "application/xml", to: connection)
        try await send(feed, to: connection)
      } else if let release, let asset = lock.withLock({ authorizedAssets[target] }) {
        let (bytes, session): (URLSession.AsyncBytes, URLSession)
        do {
          (bytes, session) = try await release.stream(asset)
        } catch {
          try await sendHeader("502 Bad Gateway", size: 0, type: "text/plain", to: connection)
          return
        }
        defer { session.invalidateAndCancel() }
        try await sendHeader("200 OK", size: asset.size, type: "application/octet-stream", to: connection)
        var buffer = Data()
        var remaining = asset.size
        for try await byte in bytes {
          guard remaining > 0 else { break }
          buffer.append(byte)
          remaining -= 1
          if buffer.count == 65_536 || remaining == 0 {
            try await send(buffer, to: connection)
            buffer.removeAll(keepingCapacity: true)
          }
        }
      } else {
        try await sendHeader("404 Not Found", size: 0, type: "text/plain", to: connection)
      }
    } catch {
      // A cancelled or incomplete transfer is reported by Sparkle.
    }
  }

  private func readTarget(from connection: NWConnection) async throws -> String {
    let timeout = Task {
      try await Task.sleep(for: .seconds(10))
      connection.cancel()
    }
    defer { timeout.cancel() }
    var header = Data()
    while header.count < 8_192 {
      let fragment: Data = try await withCheckedThrowingContinuation { continuation in
        connection.receive(minimumIncompleteLength: 1, maximumLength: 4_096) { data, _, _, error in
          if let error { continuation.resume(throwing: error) }
          else { continuation.resume(returning: data ?? Data()) }
        }
      }
      guard !fragment.isEmpty else { break }
      header.append(fragment)
      if let boundary = header.range(of: Data("\r\n\r\n".utf8)) {
        let text = String(decoding: header[..<boundary.lowerBound], as: UTF8.self)
        let fields = text.components(separatedBy: "\r\n").first?.split(separator: " ") ?? []
        if fields.count == 3, fields[0] == "GET", fields[2].hasPrefix("HTTP/1.") {
          return fields[1].components(separatedBy: "?")[0]
        }
        break
      }
    }
    throw URLError(.badServerResponse)
  }

  private func sendHeader(_ status: String, size: Int, type: String, to connection: NWConnection) async throws {
    let header = "HTTP/1.1 \(status)\r\nContent-Length: \(size)\r\nContent-Type: \(type)\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n"
    try await send(Data(header.utf8), to: connection)
  }

  private func send(_ data: Data, to connection: NWConnection) async throws {
    try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
      connection.send(content: data, completion: .contentProcessed { error in
        if let error { continuation.resume(throwing: error) }
        else { continuation.resume() }
      })
    }
  }
}
