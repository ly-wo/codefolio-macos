import AppKit
import CodefolioData
import SwiftUI
import UniformTypeIdentifiers

struct BackupPreferences: View {
  @ObservedObject var model: LibraryModel
  @ObservedObject var tools: LibraryTools
  let openUpdates: () -> Void
  @AppStorage("localDiagnostics") private var diagnostics = false
  @AppStorage("diagnosticLaunchCount") private var launchCount = 0
  @State private var choosingDirectory = false
  @State private var importing = false
  @State private var browse = false
  @State private var selected: URL?
  @State private var pendingRestore: LibraryBackup?
  @State private var inspected: LibraryBackup?
  @State private var inspectedName = ""
  @State private var loading = false
  @State private var restoring = false
  @State private var result: String?
  @State private var checkedBackup: LocalBackup?
  @State private var contents: LibraryBackup?

  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      PreferenceRow("备份") {
        VStack(alignment: .leading, spacing: 5) {
          Toggle("自动备份", isOn: Binding(get: { tools.automaticBackups }, set: tools.setAutomaticBackups))
          Text("资料库备份包包含正文和原始附件。自动备份按时间分层保留，手动备份会长期保留。")
            .font(.caption).foregroundStyle(.secondary)
        }
      }
      PreferenceRow("上次备份") {
        HStack {
          Text(tools.lastBackup?.formatted(date: .abbreviated, time: .shortened) ?? "暂无备份")
          Spacer(minLength: 10)
          if let latest = tools.backups.first, latest == checkedBackup {
            if let contents {
              if contents.matchesContents(of: model.ledger) {
                Label("已是最新", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
              } else {
                Text("有未备份的更改").foregroundStyle(.secondary)
              }
            } else {
              Text("无法验证备份").foregroundStyle(.secondary)
            }
          }
        }
      }
      PreferenceRow("位置") {
        HStack {
          if let location = tools.backupDirectory {
            Label(location.path, systemImage: "folder").lineLimit(1).truncationMode(.middle).help(location.path)
          }
          Spacer(minLength: 8)
          Menu {
            Button("在 Finder 中打开", action: openDirectory)
            Button("更改备份位置…") { choosingDirectory = true }
            Button("还原为默认位置") { run { try tools.setBackupDirectory(nil) } }
          } label: { Image(systemName: "gearshape") }.menuStyle(.borderlessButton)
            .fixedSize().accessibilityLabel("备份位置选项")
        }
      }
      PreferenceRow("") {
        HStack {
          Button("立即备份", action: tools.backupNow).disabled(tools.manualBackupInProgress || restoring)
          if tools.manualBackupInProgress || loading || restoring { ProgressView().controlSize(.small) }
          Spacer()
          Button("浏览与恢复…") {
            inspected = nil
            tools.readBackups()
            browse = true
          }.disabled(loading || restoring)
        }
      }
      if let result { PreferenceRow("恢复结果") { Text(result).foregroundStyle(.secondary) } }
      Divider()
      PreferenceRow("诊断") {
        VStack(alignment: .leading, spacing: 6) {
          Toggle("在本机收集诊断统计", isOn: $diagnostics)
          Text("报告仅包含版本、系统版本和启动次数。通过分享操作自行选择接收方。")
            .font(.caption).foregroundStyle(.secondary)
          if diagnostics { ShareLink(item: report) { Text("分享诊断报告…") } }
        }
      }
      Divider()
      PreferenceRow("应用更新") { Button("版本更新…", action: openUpdates) }
    }
    .onAppear(perform: tools.readBackups)
    .task(id: tools.backups.first) {
      let latest = tools.backups.first
      checkedBackup = nil
      contents = nil
      guard let latest else { return }
      let snapshot = try? await BackupFile.read(latest.url)
      guard !Task.isCancelled else { return }
      contents = snapshot
      checkedBackup = latest
    }
    .sheet(isPresented: $browse) { backupBrowser }
    .fileImporter(isPresented: $choosingDirectory, allowedContentTypes: [.folder]) { selection in
      run {
        let url = try selection.get()
        let scope = url.startAccessingSecurityScopedResource()
        defer { if scope { url.stopAccessingSecurityScopedResource() } }
        try tools.setBackupDirectory(url)
      }
    }
    .fileImporter(isPresented: $importing, allowedContentTypes: BackupFile.readableTypes) { selection in
      run { selectBackup(try selection.get()) }
    }
    .alert("恢复所选资料库备份？", isPresented: Binding(
      get: { pendingRestore != nil }, set: { if !$0 { pendingRestore = nil } }
    )) {
      Button("取消", role: .cancel) { pendingRestore = nil }
      Button("恢复资料库", role: .destructive) {
        guard let backup = pendingRestore else { return }
        pendingRestore = nil
        restore(backup)
      }
    } message: {
      Text("已有片段会按备份恢复，其后新增的条目会移到回收站。启用同步时，恢复结果会同步到其他设备。")
    }
  }

  @ViewBuilder private var backupBrowser: some View {
    if let inspected {
      VStack(alignment: .leading, spacing: 11) {
        HStack {
          Button { self.inspected = nil } label: { Label("返回", systemImage: "chevron.left") }
          Text(inspectedName).font(.headline).lineLimit(1)
          Spacer()
        }
        BackupInspector(backup: inspected).frame(minHeight: 300)
        HStack {
          Text("\(inspected.entries.count) 个条目 · \(inspected.attachmentCount) 个附件")
            .font(.caption).foregroundStyle(.secondary)
          Spacer()
          Button("关闭") { browse = false }.keyboardShortcut(.cancelAction)
          Button("恢复此备份…") {
            browse = false
            DispatchQueue.main.async { pendingRestore = inspected }
          }.disabled(tools.manualBackupInProgress || restoring)
        }
      }.padding(18).frame(width: 665, height: 424)
    } else {
      backupHistory
    }
  }

  private var backupHistory: some View {
    VStack(alignment: .leading, spacing: 11) {
      Text("浏览与恢复").font(.headline)
      if tools.backups.isEmpty {
        ContentUnavailableView("暂无备份", systemImage: "clock.arrow.circlepath")
          .frame(maxWidth: .infinity, maxHeight: .infinity)
      } else {
        List(selection: $selected) {
          ForEach(tools.backups) { item in
            HStack {
              Image(systemName: item.automatic ? "clock" : "doc")
              Text(item.date, format: .dateTime.year().month().day().hour().minute())
              Spacer()
              Text(item.url.pathExtension.lowercased() == "json" ? "旧版 JSON" : item.automatic ? "自动" : "手动")
                .foregroundStyle(.secondary)
            }.tag(item.url)
          }
        }.frame(height: 205)
      }
      HStack {
        Button("选择备份文件…") {
          browse = false
          DispatchQueue.main.async { importing = true }
        }.disabled(loading)
        Spacer()
        if loading { ProgressView().controlSize(.small) }
        Button("关闭") { browse = false }.keyboardShortcut(.cancelAction)
        Button("查看所选备份") {
          guard let selected else { return }
          selectBackup(selected)
        }.keyboardShortcut(.defaultAction).disabled(selected == nil || loading)
      }
    }.padding(20).frame(width: 480, height: 325)
  }

  private var report: String {
    let version = (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "未知"
    return "Codefolio \(version)\n\(ProcessInfo.processInfo.operatingSystemVersionString)\n诊断启用后的启动次数 \(launchCount)"
  }

  private func selectBackup(_ url: URL) {
    guard !loading else { return }
    loading = true
    Task {
      defer { loading = false }
      do {
        inspected = try await BackupFile.read(url)
        inspectedName = url.deletingPathExtension().lastPathComponent
        browse = true
      } catch { tools.error = error.localizedDescription }
    }
  }

  private func restore(_ backup: LibraryBackup) {
    restoring = true
    let entriesBeforeRestore = model.ledger.entries
    let safetyCopy = LibraryBackup(ledger: model.ledger)
    Task {
      defer { restoring = false }
      do {
        try await tools.saveManualBackup(safetyCopy)
        guard entriesBeforeRestore == model.ledger.entries else {
          tools.error = "资料库在备份期间发生了更改，尚未恢复。请重新选择备份后重试。"
          return
        }
        let changes = try model.restoreBackup(backup)
        result = "已恢复 \(changes) 项，恢复前已保存手动备份。"
      } catch { tools.error = error.localizedDescription }
    }
  }

  private func openDirectory() {
    guard let folder = tools.backupDirectory else { return }
    run {
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      NSWorkspace.shared.open(folder)
    }
  }

  private func run(_ work: () throws -> Void) {
    do { try work() }
    catch { tools.error = error.localizedDescription }
  }
}
