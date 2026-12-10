import Combine
import Foundation
import Sparkle
import SwiftUI

@MainActor
final class ApplicationUpdates: NSObject, ObservableObject, SPUUpdaterDelegate {
  private static let feedPreference = "codefolioUpdateFeedURL"

  @Published private(set) var feedURL: URL?
  @Published private(set) var canCheck = false
  @Published private(set) var sessionInProgress = false
  @Published private(set) var checksAutomatically = false
  @Published private(set) var startupError: String?

  private var controller: SPUStandardUpdaterController?
  private var observations = Set<AnyCancellable>()

  override init() {
    feedURL = Self.validFeed(UserDefaults.standard.string(forKey: Self.feedPreference))
      ?? Self.validFeed(Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") as? String)
    super.init()
  }

  func start() {
    guard controller == nil, feedURL != nil else { return }
    let controller = SPUStandardUpdaterController(
      startingUpdater: false, updaterDelegate: self, userDriverDelegate: nil
    )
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
      self?.canCheck = value
    }.store(in: &observations)
    updater.publisher(for: \.sessionInProgress).sink { [weak self] value in
      self?.sessionInProgress = value
    }.store(in: &observations)
    updater.publisher(for: \.automaticallyChecksForUpdates).sink { [weak self] value in
      self?.checksAutomatically = value
    }.store(in: &observations)
  }

  @discardableResult
  func saveFeed(_ address: String) -> Bool {
    guard !sessionInProgress, let url = Self.validFeed(address) else { return false }
    if url != feedURL {
      let runningUpdater = controller?.updater
      feedURL = url
      UserDefaults.standard.set(url.absoluteString, forKey: Self.feedPreference)
      runningUpdater?.resetUpdateCycle()
    }
    start()
    return true
  }

  func check() {
    if canCheck { controller?.checkForUpdates(nil) }
  }

  func setAutomaticChecks(_ enabled: Bool) {
    controller?.updater.automaticallyChecksForUpdates = enabled
  }

  func feedURLString(for updater: SPUUpdater) -> String? { feedURL?.absoluteString }

  private static func validFeed(_ address: String?) -> URL? {
    guard let address,
          let components = URLComponents(string: address.trimmingCharacters(in: .whitespacesAndNewlines)),
          let host = components.host?.lowercased(), !host.isEmpty,
          components.user == nil, components.password == nil, components.fragment == nil
    else { return nil }
    return components.scheme?.lowercased() == "https" ? components.url : nil
  }
}

struct UpdateSettings: View {
  @ObservedObject var updates: ApplicationUpdates
  @State private var address = ""
  @State private var invalidAddress = false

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
        .disabled(updates.feedURL == nil || updates.startupError != nil)
        Button("检查更新…", action: updates.check)
          .disabled(!updates.canCheck)
        if let error = updates.startupError {
          Text(error).foregroundStyle(.red)
        }
      }
      Section("更新来源") {
        TextField("地址", text: $address, prompt: Text("https://…/appcast.xml"))
          .onSubmit(save)
          .onChange(of: address) { invalidAddress = false }
        Button("保存更新地址", action: save)
          .disabled(updates.sessionInProgress || address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        if invalidAddress {
          Text("请输入有效的 HTTPS 更新地址。").foregroundStyle(.red)
        } else if updates.feedURL == nil {
          Text("保存更新地址后，即可检查新版本。").foregroundStyle(.secondary)
        }
      }
    }
    .formStyle(.grouped)
    .onAppear { address = updates.feedURL?.absoluteString ?? "" }
  }

  private func save() {
    guard !updates.sessionInProgress else { return }
    invalidAddress = !updates.saveFeed(address)
    if !invalidAddress { address = updates.feedURL?.absoluteString ?? "" }
  }
}
