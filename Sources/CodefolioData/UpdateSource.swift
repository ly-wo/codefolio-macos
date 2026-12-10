import Foundation

package enum UpdateProvider: String, CaseIterable, Identifiable, Codable {
  case custom, github, gitea, gitlab

  package var id: Self { self }
}

package struct UpdateSource: Equatable, Codable {
  package let provider: UpdateProvider
  package let address: URL

  package init?(provider: UpdateProvider, text: String) {
    let entered = text.trimmingCharacters(in: .whitespacesAndNewlines)
    let input = provider == .github && !entered.contains("://") ? "https://github.com/" + entered : entered
    guard var parts = Self.httpsComponents(input) else { return nil }

    if provider != .custom {
      guard parts.query == nil else { return nil }
      var path = parts.percentEncodedPath.split(separator: "/")
      switch provider {
      case .gitlab:
        if let separator = path.firstIndex(of: "-") {
          guard path.dropFirst(separator + 1).first == "releases" else { return nil }
          path = Array(path[..<separator])
        }
      case .github, .gitea:
        if let releases = path.indices.first(where: { $0 >= 2 && path[$0] == "releases" }) {
          path = Array(path[..<releases])
        }
      case .custom:
        break
      }
      guard path.count >= 2, provider != .github || path.count == 2,
            !path.contains(where: { segment in
              guard let decoded = segment.removingPercentEncoding else { return true }
              return decoded == "." || decoded == ".." || decoded.contains("/") || decoded.contains("\\")
            }) else { return nil }
      var project = path.joined(separator: "/")
      if project.hasSuffix(".git") { project.removeLast(4) }
      guard !project.hasSuffix("/") else { return nil }
      parts.percentEncodedPath = "/" + project
    }
    guard let address = parts.url else { return nil }
    self.provider = provider
    self.address = address
  }

  package var feedURL: URL? {
    switch provider {
    case .custom: address
    case .github: address.appending(path: "releases/latest/download/appcast.xml")
    case .gitlab: address.appending(path: "-/releases/permalink/latest/downloads/appcast.xml")
    case .gitea: nil
    }
  }

  package var giteaReleaseAPI: URL? {
    guard provider == .gitea,
          var parts = URLComponents(url: address, resolvingAgainstBaseURL: false) else { return nil }
    let path = parts.percentEncodedPath.split(separator: "/")
    guard path.count >= 2 else { return nil }
    parts.percentEncodedPath = "/" + (path.dropLast(2).map(String.init) + ["api/v1/repos"] +
      path.suffix(2).map(String.init) + ["releases/latest"]).joined(separator: "/")
    return parts.url
  }

  package var requiresDiscovery: Bool { provider != .custom || address.pathExtension.lowercased() == "json" }

  package enum Feed {
    case legacy(URL), signed(Data)
  }

  package func discoverFeed() async throws -> Feed {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.timeoutIntervalForRequest = 15
    configuration.timeoutIntervalForResource = 30
    let session = URLSession(configuration: configuration, delegate: HTTPSReleaseRedirects(), delegateQueue: nil)
    defer { session.finishTasksAndInvalidate() }

    func fetch(_ url: URL, accept: String) async throws -> (Int, Data) {
      var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
      request.setValue(accept, forHTTPHeaderField: "Accept")
      let (bytes, response) = try await session.bytes(for: request)
      guard let http = response as? HTTPURLResponse else { throw ReleaseError.invalidReply }
      guard http.statusCode == 200 else { return (http.statusCode, Data()) }
      var data = Data()
      for try await byte in bytes {
        guard data.count < 1_048_576 else { throw ReleaseError.invalidReply }
        data.append(byte)
      }
      return (200, data)
    }

    let manifest: URL
    if let api = giteaReleaseAPI {
      let (status, data) = try await fetch(api, accept: "application/json")
      guard status == 200 else { throw ReleaseError.unavailable(status) }
      let asset = try Self.releaseAsset(in: data)
      if asset.name == "appcast.xml" { return .legacy(asset.url) }
      manifest = asset.url
    } else if provider == .custom {
      if !requiresDiscovery { return .legacy(address) }
      manifest = address
    } else if let feedURL {
      manifest = feedURL.deletingLastPathComponent().appending(path: ReleaseManifest.filename)
    } else { throw ReleaseError.invalidReply }
    let (status, data) = try await fetch(manifest, accept: "application/octet-stream, application/json")
    if [404, 410].contains(status), [.github, .gitlab].contains(provider), let feedURL {
      return .legacy(feedURL)
    }
    guard status == 200 else { throw ReleaseError.unavailable(status) }
    return .signed(try ReleaseManifest.feed(from: data))
  }

  static func releaseAsset(in data: Data) throws -> (name: String, url: URL) {
    struct Release: Decodable {
      struct Asset: Decodable {
        let name: String
        let browser_download_url: String
      }
      let assets: [Asset]
    }
    guard let release = try? JSONDecoder().decode(Release.self, from: data) else { throw ReleaseError.invalidReply }
    guard let asset = release.assets.first(where: { $0.name == ReleaseManifest.filename }) ?? release.assets.first(where: { $0.name == "appcast.xml" }) else {
      throw ReleaseError.missingAppcast
    }
    guard let url = httpsComponents(asset.browser_download_url)?.url else { throw ReleaseError.invalidReply }
    return (asset.name, url)
  }

  private static func httpsComponents(_ address: String) -> URLComponents? {
    guard let parts = URLComponents(string: address), parts.scheme?.lowercased() == "https",
          let host = parts.host, !host.isEmpty,
          parts.user == nil, parts.password == nil, parts.fragment == nil else { return nil }
    return parts
  }

  private enum ReleaseError: LocalizedError {
    case unavailable(Int), invalidReply, missingAppcast

    var errorDescription: String? {
      switch self {
      case .unavailable(let status): "暂时无法读取最新 Release（HTTP \(status)）。请确认已发布且可直接访问。"
      case .invalidReply: "更新源返回了无法读取的 Release 信息。"
      case .missingAppcast: "最新 Release 缺少签名更新清单。"
      }
    }
  }
}

private final class HTTPSReleaseRedirects: NSObject, URLSessionTaskDelegate {
  func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                  newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
    completionHandler(request.url?.scheme?.lowercased() == "https" ? request : nil)
  }
}
