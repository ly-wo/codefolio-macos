import CodefolioData
import CryptoKit
import Foundation

struct Failure: LocalizedError {
  let errorDescription: String?
  init(_ message: String) { errorDescription = message }
}

func run(_ program: String, _ arguments: [String]) throws -> String {
  let process = Process(), pipe = Pipe()
  process.executableURL = URL(fileURLWithPath: program)
  process.arguments = arguments
  process.standardOutput = pipe
  try process.run()
  let data = pipe.fileHandleForReading.readDataToEndOfFile()
  process.waitUntilExit()
  guard process.terminationStatus == 0 else { throw Failure("\(program) 执行失败。") }
  return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
}

func prepare() throws {
  let args = Array(CommandLine.arguments.dropFirst())
  guard args.count == 3 || (args.count == 4 && args.last == "--legacy"),
        let download = URL(string: args[1]), download.scheme == "https", download.host != nil,
        download.query == nil, download.pathExtension.lowercased() == "zip",
        ![ReleaseManifest.filename, "appcast.xml"].contains(download.lastPathComponent) else {
    throw Failure("用法：codefolio-release <Codefolio.app> <安装包的完整 HTTPS .zip 地址> <新输出目录> [--legacy]")
  }
  let app = URL(fileURLWithPath: args[0]).standardizedFileURL
  let destination = URL(fileURLWithPath: args[2]).standardizedFileURL
  let files = FileManager.default
  guard !files.fileExists(atPath: destination.path) else { throw CocoaError(.fileWriteFileExists) }
  guard let bundle = Bundle(url: app), bundle.bundleIdentifier == "app.codefolio.native.mac",
        let version = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
        let number = bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String, let build = Int(number),
        let minimum = bundle.object(forInfoDictionaryKey: "LSMinimumSystemVersion") as? String,
        let encoded = bundle.object(forInfoDictionaryKey: "SUPublicEDKey") as? String,
        let key = Data(base64Encoded: encoded), let executable = bundle.executableURL else {
    throw Failure("请选择完整的 Codefolio.app 构建产物。")
  }
  _ = try run("/usr/bin/codesign", ["--verify", "--deep", "--strict", app.path])
  let archs = Set(try run("/usr/bin/lipo", ["-archs", executable.path]).split(separator: " ").map(String.init))
  guard archs.contains("arm64") else { throw Failure("发布工具支持 Apple silicon 或通用安装包。") }

  let env = ProcessInfo.processInfo.environment
  let signer = env["SPARKLE_SIGN_UPDATE"] ?? ".build/artifacts/codefolio-macos/Sparkle/bin/sign_update"
  let credentials = env["SPARKLE_KEY_FILE"].map { ["--ed-key-file", $0] }
    ?? ["--account", env["SPARKLE_KEY_ACCOUNT"] ?? "app.codefolio.native.mac"]
  let parent = destination.deletingLastPathComponent()
  try files.createDirectory(at: parent, withIntermediateDirectories: true)
  let stage = parent.appending(path: ".release-" + UUID().uuidString)
  try files.createDirectory(at: stage, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
  defer { try? files.removeItem(at: stage) }
  let archive = stage.appendingPathComponent(download.lastPathComponent)
  _ = try run("/usr/bin/ditto", ["-c", "-k", "--sequesterRsrc", "--keepParent", app.path, archive.path])
  let archiveSignature = try run(signer, credentials + ["-p", archive.path])
  let bytes = try Data(contentsOf: archive, options: .mappedIfSafe)
  guard let signature = Data(base64Encoded: archiveSignature),
        try Curve25519.Signing.PublicKey(rawRepresentation: key).isValidSignature(signature, for: bytes) else {
    throw Failure("签名密钥与应用内置的更新公钥不匹配。")
  }
  var manifest = ReleaseManifest(version: version, build: build, minimumSystemVersion: minimum,
                                appleSiliconOnly: archs == ["arm64"], downloadURL: args[1],
                                size: bytes.count, archiveSignature: archiveSignature)
  let payload = stage.appending(path: "signing.bin")
  try manifest.signingBytes().write(to: payload)
  manifest.signature = try run(signer, credentials + ["-p", payload.path])
  try files.removeItem(at: payload)
  let encoder = JSONEncoder()
  encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
  let data = try encoder.encode(manifest)
  let verified = try JSONDecoder().decode(ReleaseManifest.self, from: data).signedFeed(publicKey: key)
  try data.write(to: stage.appending(path: ReleaseManifest.filename))
  if args.last == "--legacy" { try verified.write(to: stage.appending(path: "appcast.xml")) }
  try files.moveItem(at: stage, to: destination)
  print(destination.path)
}

do { try prepare() }
catch { FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8)); exit(1) }
