import Combine
import CodefolioData
import Foundation
import Sparkle
import SwiftUI

@MainActor
final class ApplicationUpdates: NSObject, ObservableObject, SPUUpdaterDelegate {
  private static let sourcePreference = "codefolioUpdateSource"
  private static let checkPreference = "codefolioChecksAutomatically"

  private struct Configuration: Codable {
    let source: UpdateSource
    let githubAuthentication: Bool
  }

  @Published private(set) var source: UpdateSource?
  @Published private(set) var sessionInProgress = false
  @Published private(set) var checksAutomatically: Bool
  @Published private(set) var startupError: String?
  @Published private(set) var resolvingRelease = false
  @Published private(set) var githubAuthentication: Bool
  @Published private(set) var lastResult: String?
  @Published private(set) var checkedAt: Date?
  @Published private var updaterReady = false

  private var feedURL: URL?
  private var controller: SPUStandardUpdaterController?
  private var observations = Set<AnyCancellable>()
  private var releaseSchedule: Task<Void, Never>?
  private var releaseRelay: GitHubUpdateRelay?

  private var needsReleaseDiscovery: Bool { source?.requiresDiscovery == true }

  var canCheck: Bool {
    guard source != nil, !sessionInProgress, !resolvingRelease else { return false }
    return needsReleaseDiscovery || updaterReady
  }

  var isBusy: Bool { sessionInProgress || resolvingRelease }

  override init() {
    let preferences = UserDefaults.standard
    let stored = preferences.data(forKey: Self.sourcePreference)
    let configuration = stored.flatMap { try? JSONDecoder().decode(Configuration.self, from: $0) }
    let saved = configuration?.source ?? stored.flatMap { try? JSONDecoder().decode(UpdateSource.self, from: $0) }
    let legacy = preferences.string(forKey: "codefolioUpdateFeedURL")
      ?? Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") as? String
    let restored = saved.flatMap { UpdateSource(provider: $0.provider, text: $0.address.absoluteString) }
      ?? legacy.flatMap { UpdateSource(provider: .custom, text: $0) }
      ?? UpdateSource(provider: .github, text: "ly-wo/codefolio-macos")
    source = restored
    let authenticated = restored?.githubRepository != nil && configuration?.githubAuthentication == true
    githubAuthentication = authenticated
    feedURL = restored?.requiresDiscovery == true ? nil : restored?.feedURL
    checksAutomatically = preferences.object(forKey: Self.checkPreference) as? Bool
      ?? preferences.object(forKey: "SUEnableAutomaticChecks") as? Bool
      ?? true
    super.init()
    preferences.set(checksAutomatically, forKey: Self.checkPreference)
  }

  func start() {
    startUpdater()
    applyAutomaticChecks()
  }

  private func startUpdater() {
    guard controller == nil, feedURL != nil else { return }
    let controller = SPUStandardUpdaterController(
      startingUpdater: false, updaterDelegate: self, userDriverDelegate: nil
    )
    controller.updater.automaticallyChecksForUpdates = checksAutomatically && !needsReleaseDiscovery
    do {
      try controller.updater.start()
    } catch {
      startupError = "更新服务无法启动。请确认应用使用完整的安装包。"
      return
    }

    self.controller = controller
    startupError = nil
    let updater = controller.updater
    updater.publisher(for: \.canCheckForUpdates).sink { [weak self] value in
      self?.updaterReady = value
    }.store(in: &observations)
    updater.publisher(for: \.sessionInProgress).sink { [weak self] value in
      self?.sessionInProgress = value
    }.store(in: &observations)
  }

  func saveSource(_ provider: UpdateProvider, address: String, authenticate: Bool, token: String) throws {
    guard !isBusy else { return }
    guard let selected = UpdateSource(provider: provider, text: address) else {
      throw SourceError.invalidAddress(provider)
    }
    if authenticate {
      guard let service = Self.credentialService(for: selected) else { throw GitHubUpdateRelease.Failure.unsupportedHost }
      let credential = token.trimmingCharacters(in: .whitespacesAndNewlines)
      if credential.isEmpty {
        guard Vault.get(service) != nil else { throw SourceError.missingToken }
      } else {
        guard credential.utf8.allSatisfy({ (33...126).contains($0) }) else { throw SourceError.invalidToken }
        try Vault.set(credential, service: service)
      }
    } else if githubAuthentication, source == selected, let service = Self.credentialService(for: selected) {
      try Vault.remove(service)
    }
    guard source != selected || githubAuthentication != authenticate else {
      start()
      return
    }
    let encoded = try JSONEncoder().encode(Configuration(source: selected, githubAuthentication: authenticate))
    releaseRelay = nil
    source = selected
    githubAuthentication = authenticate
    feedURL = selected.requiresDiscovery ? nil : selected.feedURL
    startupError = nil
    lastResult = nil
    checkedAt = nil
    UserDefaults.standard.set(encoded, forKey: Self.sourcePreference)
    start()
    if !needsReleaseDiscovery { controller?.updater.resetUpdateCycle() }
  }

  func check() {
    guard canCheck else { return }
    if needsReleaseDiscovery {
      resolveReleaseAndCheck(manually: true)
    } else {
      startupError = nil
      lastResult = nil
      controller?.checkForUpdates(nil)
    }
  }

  func setAutomaticChecks(_ enabled: Bool) {
    checksAutomatically = enabled
    UserDefaults.standard.set(enabled, forKey: Self.checkPreference)
    applyAutomaticChecks()
  }

  private func applyAutomaticChecks() {
    releaseSchedule?.cancel()
    releaseSchedule = nil
    let discoversRelease = needsReleaseDiscovery
    controller?.updater.automaticallyChecksForUpdates = checksAutomatically && !discoversRelease
    guard checksAutomatically && discoversRelease else { return }
    releaseSchedule = Task { [weak self] in
      while !Task.isCancelled {
        self?.resolveReleaseAndCheck(manually: false)
        try? await Task.sleep(for: .seconds(86_400))
      }
    }
  }

  private func resolveReleaseAndCheck(manually: Bool) {
    guard let source, needsReleaseDiscovery, !isBusy else { return }
    resolvingRelease = true
    startupError = nil
    lastResult = nil
    Task {
      defer { resolvingRelease = false }
      do {
        if githubAuthentication {
          guard let service = Self.credentialService(for: source), let token = Vault.get(service) else {
            throw SourceError.missingToken
          }
          let release = try await GitHubUpdateRelease.prepare(source: source, token: token)
          let relay = try await GitHubUpdateRelay.open(release: release)
          releaseRelay = relay
          feedURL = relay.feedURL
        } else {
          switch try await source.discoverFeed() {
          case .legacy(let url):
            releaseRelay = nil
            feedURL = url
          case .signed(let bytes):
            let relay = try await GitHubUpdateRelay.open(feed: bytes)
            releaseRelay = relay
            feedURL = relay.feedURL
          }
        }
        guard manually || checksAutomatically else {
          releaseRelay = nil
          return
        }
        startUpdater()
        guard let controller else { return }
        if manually {
          controller.checkForUpdates(nil)
        } else if checksAutomatically {
          controller.updater.checkForUpdatesInBackground()
        }
      } catch {
        checkedAt = .now
        startupError = error.localizedDescription
      }
    }
  }

  func feedURLString(for updater: SPUUpdater) -> String? { feedURL?.absoluteString }

  func updater(_ updater: SPUUpdater, shouldProceedWithUpdate item: SUAppcastItem,
               updateCheck: SPUUpdateCheck) throws {
    guard githubAuthentication, !item.isInformationOnlyUpdate else { return }
    guard releaseRelay?.containsPackage(at: item.fileURL) == true else { throw GitHubUpdateRelease.Failure.missingPackage }
  }

  func updater(_ updater: SPUUpdater, willDownloadUpdate item: SUAppcastItem, with request: NSMutableURLRequest) {
    if githubAuthentication { request.url = releaseRelay?.authorizePackage(at: item.fileURL) }
  }

  func updater(_ updater: SPUUpdater, shouldDownloadReleaseNotesForUpdate item: SUAppcastItem) -> Bool {
    !githubAuthentication
  }

  func updater(_ updater: SPUUpdater, didFindValidUpdate item: SUAppcastItem) {
    startupError = nil
    lastResult = "发现新版本 \(item.displayVersionString)"
  }

  func updaterDidNotFindUpdate(_ updater: SPUUpdater, error: Error) {
    startupError = nil
    lastResult = "当前已是可用的最新版本。"
  }

  func updater(_ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck, error: Error?) {
    checkedAt = .now
    if let error {
      let failure = error as NSError
      if failure.domain != SUSparkleErrorDomain || failure.code != SUError.noUpdateError.rawValue {
        startupError = error.localizedDescription
      }
    }
    if needsReleaseDiscovery {
      releaseRelay = nil
      feedURL = nil
    }
  }

  private static func credentialService(for source: UpdateSource) -> String? {
    source.githubRepository.map { "app.codefolio.native.mac.updates.github." + $0.lowercased() }
  }

  private enum SourceError: LocalizedError {
    case invalidAddress(UpdateProvider), missingToken, invalidToken

    var errorDescription: String? {
      switch self {
      case .invalidAddress(let provider):
        provider == .custom ? "请输入有效的 HTTPS 更新清单地址。" : "请输入有效的 HTTPS 仓库或 Release 地址。"
      case .missingToken: "请输入具有仓库 Contents 读取权限的 GitHub 访问令牌。"
      case .invalidToken: "GitHub 访问令牌不能包含空格或控制字符。"
      }
    }
  }
}

struct UpdateSettings: View {
  @ObservedObject var updates: ApplicationUpdates
  @State private var provider = UpdateProvider.custom
  @State private var address = ""
  @State private var authenticate = false
  @State private var token = ""
  @State private var saveError: String?

  private var version: String {
    let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—"
    guard let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String else { return version }
    return "\(version)（\(build)）"
  }

  var body: some View {
    Form {
      Section("应用版本") {
        LabeledContent("当前版本", value: version)
        Toggle("自动检查更新", isOn: Binding(
          get: { updates.checksAutomatically }, set: updates.setAutomaticChecks
        ))
        .disabled(updates.source == nil)
        Button("检查更新…", action: updates.check)
          .disabled(!updates.canCheck)
        if updates.resolvingRelease { ProgressView("读取最新 Release…").controlSize(.small) }
        if let error = updates.startupError {
          Text(error).foregroundStyle(.red)
        } else if let result = updates.lastResult {
          Text(result).foregroundStyle(.secondary)
        }
        if let checkedAt = updates.checkedAt {
          LabeledContent("上次检查", value: checkedAt.formatted(date: .abbreviated, time: .shortened))
        }
      }
      Section("更新来源") {
        Picker("来源", selection: $provider) {
          ForEach(UpdateProvider.allCases) { Text($0.title).tag($0) }
        }
        .onChange(of: provider) {
          address = updates.source?.provider == provider ? updates.source?.address.absoluteString ?? "" : ""
          authenticate = provider == .github && updates.githubAuthentication
          token = ""
          saveError = nil
        }
        .disabled(updates.isBusy)
        TextField(provider == .custom ? "更新清单" : "仓库地址", text: $address, prompt: Text(provider.example))
          .onSubmit(save)
          .onChange(of: address) { saveError = nil }
          .disabled(updates.isBusy)
        if provider == .github {
          Toggle("私有仓库", isOn: $authenticate).disabled(updates.isBusy)
          if authenticate {
            SecureField("GitHub 访问令牌", text: $token)
              .onSubmit(save)
              .disabled(updates.isBusy)
            Text("使用具有该仓库 Contents 读取权限的令牌。令牌存放在 macOS 钥匙串中。")
              .foregroundStyle(.secondary)
          }
        }
        if provider != .custom {
          Text("从最新正式 Release 获取版本和安装包，并验证发布签名。")
            .foregroundStyle(.secondary)
        }
        Button("保存更新来源", action: save)
          .disabled(updates.isBusy || address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        if let saveError {
          Text(saveError).foregroundStyle(.red)
        }
      }
    }
    .formStyle(.grouped)
    .onAppear {
      provider = updates.source?.provider ?? .custom
      address = updates.source?.address.absoluteString ?? ""
      authenticate = updates.githubAuthentication
    }
  }

  private func save() {
    guard !updates.isBusy else { return }
    do {
      try updates.saveSource(provider, address: address, authenticate: provider == .github && authenticate, token: token)
      address = updates.source?.address.absoluteString ?? ""
      token = ""
      saveError = nil
    } catch {
      saveError = error.localizedDescription
    }
  }
}

private extension UpdateProvider {
  var title: String {
    switch self {
    case .custom: "自定义链接"
    case .github: "GitHub Release"
    case .gitea: "Gitea / Forgejo Release"
    case .gitlab: "GitLab Release"
    }
  }

  var example: String {
    switch self {
    case .custom: "https://…/codefolio-update.json"
    case .github: "https://github.com/owner/repository"
    case .gitea: "https://git.example.com/owner/repository"
    case .gitlab: "https://gitlab.com/group/project"
    }
  }
}
