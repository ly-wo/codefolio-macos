import Foundation

package struct GitHubUpdateRelease {
  package struct Asset: Decodable, Equatable {
    let id: Int
    let name: String
    let size: Int
    let downloadURL: URL

    private enum CodingKeys: String, CodingKey {
      case id, name, size
      case downloadURL = "browser_download_url"
    }
  }

  package struct Manifest: Decodable {
    let draft: Bool
    let prerelease: Bool
    let assets: [Asset]

    func appcast() throws -> Asset {
      guard !draft, !prerelease else { throw Failure.noRelease }
      guard let asset = assets.first(where: { $0.name == ReleaseManifest.filename }) ?? assets.first(where: { $0.name == "appcast.xml" }) else { throw Failure.noAppcast }
      guard asset.id > 0, asset.size > 0, asset.size <= 1_048_576 else { throw Failure.invalidReply }
      return asset
    }

    func package(for url: URL) -> Asset? {
      assets.first { $0.downloadURL == url && $0.id > 0 && $0.size > 0 && $0.name != "appcast.xml" && $0.name != ReleaseManifest.filename }
    }
  }

  package let manifest: Manifest
  package let appcast: Data
  private let endpoint: URL
  private let token: String

  private static let api = URL(string: "https://api.github.com")!

  init(manifest: Manifest, appcast: Data, endpoint: URL, token: String) {
    self.manifest = manifest
    self.appcast = appcast
    self.endpoint = endpoint
    self.token = token
  }

  package static func prepare(source: UpdateSource, token: String) async throws -> Self {
    guard let repository = source.githubRepository else { throw Failure.unsupportedHost }
    let endpoint = api.appending(path: "repos/\(repository)/releases")
    let session = session()
    defer { session.finishTasksAndInvalidate() }
    let latest = request(to: endpoint.appending(path: "latest"), token: token, accept: "application/vnd.github+json")
    let (data, response) = try await session.data(for: latest)
    try check(response)
    let manifest = try JSONDecoder().decode(Manifest.self, from: data)
    let asset = try manifest.appcast()
    let (appcast, responseForAsset) = try await session.data(for: request(for: asset, endpoint: endpoint, token: token))
    try check(responseForAsset)
    guard appcast.count == asset.size else { throw Failure.invalidReply }
    let feed = asset.name == ReleaseManifest.filename ? try ReleaseManifest.feed(from: appcast) : appcast
    return Self(manifest: manifest, appcast: feed, endpoint: endpoint, token: token)
  }

  func stream(_ asset: Asset) async throws -> (URLSession.AsyncBytes, URLSession) {
    let session = Self.session()
    do {
      let (bytes, response) = try await session.bytes(for: Self.request(for: asset, endpoint: endpoint, token: token))
      try Self.check(response)
      return (bytes, session)
    } catch {
      session.invalidateAndCancel()
      throw error
    }
  }

  private static func request(for asset: Asset, endpoint: URL, token: String) -> URLRequest {
    request(to: endpoint.appending(path: "assets/\(asset.id)"), token: token, accept: "application/octet-stream")
  }

  static func request(to url: URL, token: String, accept: String) -> URLRequest {
    var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
    request.setValue(accept, forHTTPHeaderField: "Accept")
    if url.scheme == "https", url.host == api.host, url.port == nil {
      request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
    }
    return request
  }

  static func safeRedirect(_ request: URLRequest) -> URLRequest? {
    guard let url = request.url, url.scheme == "https", url.user == nil, url.password == nil else { return nil }
    var redirected = request
    // Authorize the original API call only. GitHub's storage redirect carries its own signed URL.
    redirected.setValue(nil, forHTTPHeaderField: "Authorization")
    return redirected
  }

  private static func session() -> URLSession {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.timeoutIntervalForRequest = 20
    configuration.timeoutIntervalForResource = 600
    return URLSession(configuration: configuration, delegate: Redirects(), delegateQueue: nil)
  }

  private static func check(_ response: URLResponse) throws {
    guard let response = response as? HTTPURLResponse else { throw Failure.invalidReply }
    switch response.statusCode {
    case 200: return
    case 401, 403: throw Failure.unauthorized
    case 404: throw Failure.noRelease
    default: throw Failure.http(response.statusCode)
    }
  }

  package enum Failure: LocalizedError {
    case unsupportedHost, unauthorized, noRelease, noAppcast, invalidReply, missingPackage, http(Int)

    public var errorDescription: String? {
      switch self {
      case .unsupportedHost: "私有 Release 访问令牌适用于 github.com 仓库。"
      case .unauthorized: "GitHub 拒绝访问。请确认令牌有效，并拥有该仓库的 Contents 读取权限。"
      case .noRelease: "找不到可读取的正式 Release。请确认仓库权限和发布状态。"
      case .noAppcast: "最新 Release 缺少签名更新清单。"
      case .invalidReply: "GitHub 返回了无法验证的 Release 附件信息。"
      case .missingPackage: "更新清单中的安装包与当前 Release 附件不匹配。"
      case .http(let code): "无法读取 GitHub Release（HTTP \(code)）。"
      }
    }
  }

  private final class Redirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
      completionHandler(GitHubUpdateRelease.safeRedirect(request))
    }
  }
}

package extension UpdateSource {
  var githubRepository: String? {
    guard provider == .github, address.host?.lowercased() == "github.com", address.port == nil else { return nil }
    let names = address.path.split(separator: "/")
    guard names.count == 2, names.allSatisfy({
      $0.utf8.allSatisfy { (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) ||
        [45, 46, 95].contains($0) }
    }) else { return nil }
    return names.joined(separator: "/")
  }
}
