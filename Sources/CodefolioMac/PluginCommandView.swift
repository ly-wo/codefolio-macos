import CodefolioData
import SwiftUI

struct PluginAction: Identifiable {
  let pluginID: String
  let command: PluginManifest.Command
  var id: String { pluginID + "/" + command.name }
}

struct PluginCommandView: View {
  let action: PluginAction
  @Environment(\.dismiss) private var dismiss
  @State private var arguments: [String: String] = [:]
  @State private var result: String?
  @State private var failure: String?
  @State private var running = false

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text(action.command.name).font(.headline)
      Text(action.command.description).foregroundStyle(.secondary)
      ScrollView {
        VStack(alignment: .leading, spacing: 10) {
          ForEach(action.command.parameters, id: \.name) { parameter in
            LabeledContent(parameter.name) {
              TextField(parameter.description, text: Binding(get: { arguments[parameter.name] ?? "" },
                                                          set: { arguments[parameter.name] = $0 }))
            }
          }
          if let failure { Text(failure).foregroundStyle(.red).textSelection(.enabled) }
          if let result {
            Divider()
            Text(result.isEmpty ? "空结果" : result).font(.system(.callout, design: .monospaced)).textSelection(.enabled)
              .frame(maxWidth: .infinity, alignment: .leading)
          }
        }
      }
      HStack {
        if running { ProgressView().controlSize(.small) }
        Spacer()
        Button("关闭") { dismiss() }.keyboardShortcut(.cancelAction)
        Button("运行", action: run).keyboardShortcut(.defaultAction).disabled(running)
      }
    }.padding(20).frame(width: 500, height: 320)
  }

  private func run() {
    let values = Dictionary(uniqueKeysWithValues: action.command.parameters.compactMap { parameter -> (String, String)? in
      if let value = arguments[parameter.name] { return (parameter.name, value) }
      return parameter.required ? (parameter.name, "") : nil
    })
    let helper = Bundle.main.bundleURL.appending(path: "Contents/Helpers/codefolio")
    let id = action.pluginID, name = action.command.name
    running = true
    failure = nil
    result = nil
    Task {
      defer { running = false }
      do {
        result = try await Task.detached(priority: .userInitiated) {
          try PluginInvocation.call(helper, plugin: id, command: name, arguments: values)
        }.value
      } catch { failure = error.localizedDescription }
    }
  }
}
