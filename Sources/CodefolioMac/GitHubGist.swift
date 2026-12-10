import CodefolioData
import Foundation
import SwiftUI

struct GistReference: Codable {
  let id: String
  let url: URL
  let isPublic: Bool
  let fileNames: [String]
}

struct GistPublication: Identifiable {
  var id: String { entry.id }
  let entry: Entry
  let reference: GistReference?
}

struct GistPublicationSheet: View {
  let publication: GistPublication
  let saved: (GistReference) -> Void
  @Environment(\.dismiss) private var dismiss
  @State private var token = ""
  @State private var isPublic = false
  @State private var sending = false
  @State private var errorMessage: String?

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      Text(publication.reference == nil ? "新建 GitHub Gist" : "更新 GitHub Gist")
        .font(.title2.weight(.semibold))
      Text(publication.entry.title).lineLimit(2)
      if let reference = publication.reference {
        Link("查看关联的 Gist", destination: reference.url)
      } else {
        Toggle("公开发布", isOn: $isPublic)
      }
      Text((publication.reference?.isPublic ?? isPublic)
           ? "标题和子片段文字将公开发布到 GitHub。"
           : "标题和子片段文字将发送到 GitHub，持有链接的人可访问。")
        .foregroundStyle(.secondary)
      SecureField("具有 Gists 写入权限的令牌", text: $token)
        .disabled(sending)
      Link("在 GitHub 管理访问令牌", destination: URL(string: "https://github.com/settings/tokens")!)
        .font(.callout)
      if let errorMessage {
        Text(errorMessage).foregroundStyle(.red)
      }
      HStack {
        Spacer()
        if sending { ProgressView().controlSize(.small) }
        Button("取消") { dismiss() }.keyboardShortcut(.cancelAction).disabled(sending)
        Button(publication.reference == nil ? "发布" : "更新") { submit() }
          .keyboardShortcut(.defaultAction)
          .disabled(sending || token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
      }
    }
    .padding(22)
    .frame(width: 420)
    .interactiveDismissDisabled(sending)
    .onAppear { token = Vault.get(GistClient.credentialService) ?? "" }
  }

  private func submit() {
    let credential = token.trimmingCharacters(in: .whitespacesAndNewlines)
    token = ""
    errorMessage = nil
    sending = true
    let visibility = isPublic
    Task {
      defer { sending = false }
      do {
        saved(try await GistClient.publish(publication, token: credential, isPublic: visibility))
        dismiss()
      } catch {
        errorMessage = error.localizedDescription
      }
    }
  }
}

enum GistClient {
  static var credentialService: String { (Bundle.main.bundleIdentifier ?? "app.codefolio.native.mac") + ".github.gist" }

  struct RemoteGist: Decodable, Identifiable {
    struct File: Decodable {
      let filename: String
      let language: String?
      let content: String?
      let truncated: Bool?
      let size: Int?
    }

    let id: String
    let htmlURL: URL
    let isPublic: Bool
    let description: String?
    let files: [String: File]
    var title: String { (description ?? "").isEmpty ? files.keys.sorted().first ?? id : description ?? id }
    var reference: GistReference { GistReference(id: id, url: htmlURL, isPublic: isPublic, fileNames: files.keys.sorted()) }

    func snippet() throws -> Entry {
      guard !files.isEmpty else { throw Failure.invalidReply }
      let fragments = try files.values.sorted { $0.filename < $1.filename }.map { file in
        guard file.truncated != true, let text = file.content else { throw Failure.truncatedFile }
        let language = languages.first { $0 == file.language } ??
          GistClient.fileExtensions.first { $0.value == URL(fileURLWithPath: file.filename).pathExtension.lowercased() }?.key ?? "Plain text"
        return Fragment(title: String(file.filename.prefix(80)), language: language, content: text)
      }
      return Entry(title: String(title.prefix(120)), fragments: fragments)
    }

    enum CodingKeys: String, CodingKey {
      case id, description, files
      case htmlURL = "html_url"
      case isPublic = "public"
    }
  }

  private struct Payload: Encodable {
    struct File: Encodable { let content: String }
    let description: String
    let isPublic: Bool?
    let files: [String: File?]

    enum CodingKeys: String, CodingKey {
      case description, files
      case isPublic = "public"
    }
  }

  enum Failure: LocalizedError {
    case invalidToken, invalidReference, emptySnippet, invalidReply, truncatedFile, http(Int)

    var errorDescription: String? {
      switch self {
      case .invalidToken: "请输入有效的访问令牌。"
      case .invalidReference: "关联的 Gist 链接无效。"
      case .emptySnippet: "至少需要一个含有内容的子片段。"
      case .invalidReply: "GitHub 返回了无法识别的 Gist。"
      case .truncatedFile: "GitHub 截断了一个文件。请先下载完整文件，再作为片段导入。"
      case .http(401), .http(403): "GitHub 拒绝了请求。请检查令牌的有效期和 Gists 写入权限。"
      case .http(404): "找不到关联的 Gist，或当前令牌无权访问。"
      case .http(429): "GitHub 请求过于频繁，请稍后再试。"
      case .http(let status): "GitHub 返回 HTTP \(status)。"
      }
    }
  }

  static func list(token: String, page: Int = 1) async throws -> [RemoteGist] {
    var parts = URLComponents(string: "https://api.github.com/gists")!
    parts.queryItems = [URLQueryItem(name: "per_page", value: "30"), URLQueryItem(name: "page", value: String(page))]
    let result: [RemoteGist] = try await read(parts.url!, token: token)
    guard result.allSatisfy(validReference) else { throw Failure.invalidReply }
    return result
  }

  static func fetch(_ id: String, token: String) async throws -> RemoteGist {
    guard isGistID(id) else { throw Failure.invalidReference }
    let result: RemoteGist = try await read(URL(string: "https://api.github.com/gists")!.appendingPathComponent(id), token: token)
    guard result.id == id, validReference(result) else { throw Failure.invalidReply }
    return result
  }

  private static func validReference(_ gist: RemoteGist) -> Bool {
    isGistID(gist.id) && gist.htmlURL.scheme == "https" && gist.htmlURL.host == "gist.github.com"
      && gist.htmlURL.user == nil && gist.htmlURL.password == nil && gist.htmlURL.lastPathComponent == gist.id
  }

  private static func read<T: Decodable>(_ url: URL, token: String) async throws -> T {
    guard !token.isEmpty, token.utf8.allSatisfy({ (33...126).contains($0) }) else { throw Failure.invalidToken }
    var request = URLRequest(url: url)
    request.timeoutInterval = 20
    request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
    request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
    request.setValue("2026-03-10", forHTTPHeaderField: "X-GitHub-Api-Version")
    let session = URLSession(configuration: .ephemeral, delegate: GistNoRedirects(), delegateQueue: nil)
    defer { session.finishTasksAndInvalidate() }
    let (url, response) = try await session.download(for: request)
    defer { try? FileManager.default.removeItem(at: url) }
    guard let response = response as? HTTPURLResponse else { throw Failure.invalidReply }
    guard response.statusCode == 200 else { throw Failure.http(response.statusCode) }
    return try JSONDecoder().decode(T.self, from: readScoped(url, maximum: 16 * 1024 * 1024))
  }

  static func publish(_ publication: GistPublication, token: String, isPublic: Bool) async throws -> GistReference {
    let (request, names) = try makeRequest(publication, token: token, isPublic: isPublic)
    let configuration = URLSessionConfiguration.ephemeral
    configuration.timeoutIntervalForRequest = 20
    configuration.timeoutIntervalForResource = 30
    let session = URLSession(configuration: configuration, delegate: GistNoRedirects(), delegateQueue: nil)
    defer { session.finishTasksAndInvalidate() }
    let (data, response) = try await session.data(for: request)
    return try decode(data, response: response, names: names, expectedID: publication.reference?.id)
  }

  static func makeRequest(_ publication: GistPublication, token: String, isPublic: Bool) throws -> (URLRequest, [String]) {
    guard !token.isEmpty, token.utf8.allSatisfy({ (33...126).contains($0) }) else { throw Failure.invalidToken }
    var endpoint = URL(string: "https://api.github.com/gists")!
    if let reference = publication.reference {
      guard isGistID(reference.id) else { throw Failure.invalidReference }
      endpoint.appendPathComponent(reference.id)
    }

    var files: [String: Payload.File?] = [:]
    var usedNames = Set<String>()
    for (index, fragment) in publication.entry.fragments.enumerated() where !fragment.content.isEmpty {
      let fileExtension = fileExtensions[fragment.language] ?? "txt"
      let title = fragment.title.components(separatedBy: CharacterSet.controlCharacters
        .union(CharacterSet(charactersIn: "/\\:"))).joined(separator: "-")
        .trimmingCharacters(in: .whitespacesAndNewlines)
      let initial = title.isEmpty ? "fragment-\(index + 1)" : String(title.prefix(80))
      let stem = initial.lowercased().hasSuffix("." + fileExtension)
        ? String(initial.dropLast(fileExtension.count + 1)) : initial
      var name = "\(stem).\(fileExtension)"
      var duplicate = 2
      while !usedNames.insert(name.lowercased()).inserted {
        name = "\(stem)-\(duplicate).\(fileExtension)"
        duplicate += 1
      }
      files[name] = Payload.File(content: fragment.content)
    }
    guard !files.isEmpty else { throw Failure.emptySnippet }
    let names = files.keys.sorted()
    for previous in publication.reference?.fileNames ?? [] where !names.contains(previous) {
      files.updateValue(nil, forKey: previous)
    }

    let payload = Payload(description: publication.entry.title,
                          isPublic: publication.reference == nil ? isPublic : nil, files: files)
    var request = URLRequest(url: endpoint)
    request.httpMethod = publication.reference == nil ? "POST" : "PATCH"
    request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
    request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
    request.setValue("2026-03-10", forHTTPHeaderField: "X-GitHub-Api-Version")
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.httpBody = try JSONEncoder().encode(payload)
    return (request, names)
  }

  static func decode(_ data: Data, response: URLResponse, names: [String], expectedID: String?) throws -> GistReference {
    guard let response = response as? HTTPURLResponse else { throw Failure.invalidReply }
    guard response.statusCode == (expectedID == nil ? 201 : 200) else { throw Failure.http(response.statusCode) }
    let result = try JSONDecoder().decode(RemoteGist.self, from: data)
    guard validReference(result), expectedID == nil || expectedID == result.id else { throw Failure.invalidReply }
    return GistReference(id: result.id, url: result.htmlURL, isPublic: result.isPublic, fileNames: names)
  }

  private static func isGistID(_ id: String) -> Bool {
    !id.isEmpty && id.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
  }

  private static let fileExtensions = [
    "Markdown": "md", "Shell": "sh", "Swift": "swift", "Kotlin": "kt", "Python": "py",
    "JavaScript": "js", "TypeScript": "ts", "HTML": "html", "CSS": "css", "JSON": "json",
    "YAML": "yaml", "Go": "go", "Rust": "rs", "SQL": "sql", "Java": "java", "C": "c",
    "C++": "cpp", "C#": "cs", "Ruby": "rb", "PHP": "php", "Dart": "dart"
  ]
}

private final class GistNoRedirects: NSObject, URLSessionTaskDelegate {
  func urlSession(_ session: URLSession, task: URLSessionTask,
                  willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                  completionHandler: @escaping (URLRequest?) -> Void) {
    completionHandler(nil)
  }
}
