import Foundation

package enum PluginInvocation {
  package static func call(_ executable: URL, plugin id: String, command name: String, arguments: [String: String]) throws -> String {
    let process = Process(), input = Pipe(), output = Pipe(), errors = Pipe()
    process.executableURL = executable
    process.arguments = ["plugin", "run", id, name, "-"]
    process.standardInput = input
    process.standardOutput = output
    process.standardError = errors
    try process.run()
    let drain = DispatchGroup()
    final class Diagnostics: @unchecked Sendable { var data = Data() }
    let diagnostics = Diagnostics()
    DispatchQueue.global().async(group: drain) { diagnostics.data = errors.fileHandleForReading.readDataToEndOfFile() }
    do {
      try input.fileHandleForWriting.write(contentsOf: JSONEncoder().encode(arguments))
      try input.fileHandleForWriting.close()
    } catch {
      try? input.fileHandleForWriting.close()
      process.terminate()
      throw error
    }
    let result = output.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    drain.wait()
    guard process.terminationStatus == 0 else {
      let detail = String(decoding: diagnostics.data.prefix(2048), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
      throw PluginFailure(detail.isEmpty ? "插件超时或意外退出。" : detail)
    }
    if let string = try? JSONDecoder().decode(String.self, from: result) { return string }
    return String(decoding: result, as: UTF8.self)
  }
}
