import Combine
import CodefolioData
import Foundation

@MainActor
final class LibraryTools: ObservableObject {
  @Published private(set) var launcherEnabled = UserDefaults.standard.bool(forKey: "launcherSharing")
  @Published private(set) var automaticBackups = UserDefaults.standard.bool(forKey: "automaticBackups")
  @Published private(set) var backups: [LocalBackup] = []
  @Published private(set) var manualBackupInProgress = false
  private var automaticBackupInProgress = false
  @Published private var customBackupPath = UserDefaults.standard.string(forKey: "backupDirectory")
  var lastBackup: Date? { backups.first?.date }
  @Published var error: String?
  private weak var model: LibraryModel?
  private var subscription: AnyCancellable?
  private var periodicBackup: AnyCancellable?

  var backupDirectory: URL? {
    customBackupPath.map { URL(fileURLWithPath: $0) }
      ?? model?.defaultLibraryURL.deletingLastPathComponent().appending(path: "Backups")
  }

  private var launcherFile: URL? {
    model?.defaultLibraryURL.deletingLastPathComponent().appending(path: "Launcher/snippets-v1.json")
  }

  func attach(_ model: LibraryModel) {
    guard self.model !== model else { return }
    self.model = model
    readBackups()
    update(model.ledger)
    periodicBackup = Timer.publish(every: 1_200, on: .main, in: .common).autoconnect().sink { [weak self, weak model] _ in
      if let ledger = model?.ledger { self?.automaticBackup(ledger) }
    }
    subscription = model.$ledger
      .map(\.entries).removeDuplicates()
      .debounce(for: .milliseconds(300), scheduler: RunLoop.main)
      .sink { [weak self, weak model] _ in
        if let ledger = model?.ledger { self?.update(ledger) }
      }
  }

  func setLauncherEnabled(_ enabled: Bool) {
    guard let file = launcherFile, let model else { return }
    do {
      if enabled { try writeIndex(model.ledger, to: file) }
      else if FileManager.default.fileExists(atPath: file.path) { try FileManager.default.removeItem(at: file) }
      launcherEnabled = enabled
      UserDefaults.standard.set(enabled, forKey: "launcherSharing")
    } catch { self.error = error.localizedDescription }
  }

  func setAutomaticBackups(_ enabled: Bool) {
    automaticBackups = enabled
    UserDefaults.standard.set(enabled, forKey: "automaticBackups")
    if let ledger = model?.ledger { automaticBackup(ledger) }
  }

  func setBackupDirectory(_ directory: URL?) throws {
    if let directory { try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true) }
    customBackupPath = directory?.path
    UserDefaults.standard.set(customBackupPath, forKey: "backupDirectory")
    readBackups()
    if let ledger = model?.ledger { automaticBackup(ledger) }
  }

  func backupNow() {
    guard !manualBackupInProgress, let model else { return }
    Task {
      do { try await saveManualBackup(LibraryBackup(ledger: model.ledger)) }
      catch { self.error = error.localizedDescription }
    }
  }

  func saveManualBackup(_ snapshot: LibraryBackup) async throws {
    guard !manualBackupInProgress else { throw CocoaError(.fileWriteUnknown) }
    manualBackupInProgress = true
    defer { manualBackupInProgress = false }
    try await backup(snapshot, prefix: "Codefolio-manual-", priority: .userInitiated)
  }

  private func update(_ ledger: Ledger) {
    do { if launcherEnabled, let file = launcherFile { try writeIndex(ledger, to: file) } }
    catch { self.error = error.localizedDescription }
    automaticBackup(ledger)
  }

  private func automaticBackup(_ ledger: Ledger) {
    guard automaticBackups, !automaticBackupInProgress, !ledger.entries.isEmpty,
          backups.first(where: \.automatic).map({ Date.now.timeIntervalSince($0.date) >= 1_200 }) ?? true
    else { return }
    let snapshot = LibraryBackup(ledger: ledger)
    let directory = backupDirectory
    automaticBackupInProgress = true
    Task {
      defer { automaticBackupInProgress = false }
      do {
        try await backup(snapshot, prefix: "Codefolio-auto-", priority: .utility)
        if directory == backupDirectory { try pruneAutomaticBackups() }
      } catch { self.error = error.localizedDescription }
    }
  }

  private func backup(_ snapshot: LibraryBackup, prefix: String, priority: TaskPriority) async throws {
    guard let backupDirectory else { throw CocoaError(.fileNoSuchFile) }
    try FileManager.default.createDirectory(at: backupDirectory, withIntermediateDirectories: true,
                                            attributes: [.posixPermissions: 0o700])
    let stamp = timestamp().replacingOccurrences(of: ":", with: "-")
    let name = prefix + stamp + "-" + identifier().prefix(8) + "." + LibraryBackup.fileExtension
    try await BackupFile.write(snapshot, to: backupDirectory.appending(path: name), priority: priority)
    readBackups()
  }

  func readBackups() {
    let keys: Set<URLResourceKey> = [.contentModificationDateKey, .isRegularFileKey, .isSymbolicLinkKey]
    guard let backupDirectory,
          let urls = try? FileManager.default.contentsOfDirectory(at: backupDirectory,
            includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles]) else { backups = []; return }
    backups = urls.compactMap { url in
      let name = url.lastPathComponent
      guard [LibraryBackup.fileExtension, "json"].contains(url.pathExtension.lowercased()),
            ["Codefolio-auto-", "Codefolio-manual-", "自动-", "手动-"].contains(where: name.hasPrefix),
            let values = try? url.resourceValues(forKeys: keys), values.isRegularFile == true, values.isSymbolicLink != true,
            let date = values.contentModificationDate else { return nil }
      return LocalBackup(url: url, date: date, automatic: name.hasPrefix("Codefolio-auto-"))
    }.sorted { $0.date > $1.date }
  }

  private func pruneAutomaticBackups() throws {
    let now = Date.now
    let calendar = Calendar(identifier: .iso8601)
    var retained = Set<Date>()
    for item in backups where item.automatic {
      let age = now.timeIntervalSince(item.date)
      let key: Date?
      if age < 21_600 {
        key = Date(timeIntervalSince1970: floor(item.date.timeIntervalSince1970 / 1_200) * 1_200)
      } else if age < 86_400 { key = calendar.dateInterval(of: .hour, for: item.date)?.start }
      else if item.date > (calendar.date(byAdding: .month, value: -1, to: now) ?? now) {
        key = calendar.startOfDay(for: item.date)
      } else if item.date > (calendar.date(byAdding: .month, value: -6, to: now) ?? now) {
        key = calendar.dateInterval(of: .weekOfYear, for: item.date)?.start
      } else if item.date > (calendar.date(byAdding: .year, value: -2, to: now) ?? now) {
        key = calendar.dateInterval(of: .month, for: item.date)?.start
      } else { key = nil }
      if let key, retained.insert(key).inserted { continue }
      try FileManager.default.removeItem(at: item.url)
    }
    readBackups()
  }

  private func writeIndex(_ ledger: Ledger, to file: URL) throws {
    let items = ledger.entries.values.filter { $0.kind == "snippet" && !$0.deleted }
      .sorted { $0.modified > $1.modified }
      .flatMap { entry in
        entry.fragments.map { fragment in
          LauncherItem(id: entry.id, partID: fragment.id, title: entry.title, fragment: fragment.label,
                       language: fragment.language, content: fragment.content, tags: entry.tags)
        }
      }
    try write(Ledger.encode(LauncherSnapshot(items: items)), to: file)
  }

  private func write(_ data: Data, to file: URL) throws {
    try FileManager.default.createDirectory(at: file.deletingLastPathComponent(),
                                            withIntermediateDirectories: true,
                                            attributes: [.posixPermissions: 0o700])
    try data.write(to: file, options: .atomic)
    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
  }

  private struct LauncherSnapshot: Encodable {
    var version = 1
    let items: [LauncherItem]
  }

  private struct LauncherItem: Encodable {
    let id: String
    let partID: String
    let title: String
    let fragment: String
    let language: String
    let content: String
    let tags: [String]
  }
}


struct LocalBackup: Identifiable, Equatable {
  var id: URL { url }
  let url: URL
  let date: Date
  let automatic: Bool
}
