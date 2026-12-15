import Foundation

/// An attempt downloads either one complete file or the ordered parts of one mirror.
/// A partial download is never mixed with data from a different source.
struct ModelSource {
  let parts: [URL]
  var catalogue: URL? = nil

  static func sources(for model: ModelInfo) -> [ModelSource] {
    guard let original = URL(string: model.address) else { return [] }
    var sources = [ModelSource(parts: [original])]
    // The full-size Norwegian model exceeds the 2 GiB limit per release asset.
    let mirror = URL(string: "https://github.com/thirmoen-coder/fonem/releases/download/models-v1/")!
    let names = model.id == "nb-large" ? [model.fileName + ".part1", model.fileName + ".part2"] : [model.fileName]
    sources.append(ModelSource(parts: names.map { mirror.appendingPathComponent($0) }))
    // If a file moved, look for its digest in the upstream repository.
    let repo = original.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let latest = repo.appendingPathComponent("resolve/main").appendingPathComponent(original.lastPathComponent)
    let catalogue = URL(string: "https://huggingface.co/api/models" + repo.path + "?blobs=true")
    sources.append(ModelSource(parts: [latest], catalogue: catalogue))
    return sources
  }

  /// A catalogue may locate an existing model but never specify a new digest,
  /// origin or type of file. If metadata is unavailable, try the known name.
  func resolvedParts(for model: ModelInfo) async -> [URL] {
    guard let catalogue, let fallback = parts.first,
          let expected = ModelIntegrity.expected(model.id) else { return parts }
    let session = URLSession(configuration: .ephemeral)
    defer { session.invalidateAndCancel() }
    guard let (data, response) = try? await session.data(for: URLRequest(url: catalogue, timeoutInterval: 12)),
          (response as? HTTPURLResponse)?.statusCode == 200,
          let listing = try? JSONDecoder().decode(Listing.self, from: data) else { return parts }
    guard listing.siblings.contains(where: { $0.lfs?.sha256 != nil }) else { return parts }
    guard let match = listing.siblings.first(where: {
      $0.lfs?.sha256 == expected.sha256 && $0.size == expected.size
    }) else { return [] }
    var url = fallback.deletingLastPathComponent()
    for piece in match.rfilename.components(separatedBy: "/") {
      guard !piece.isEmpty, piece != ".", piece != "..",
            piece.range(of: #"^[a-zA-Z0-9._-]+$"#, options: .regularExpression) != nil else { return [] }
      url.appendPathComponent(piece)
    }
    return [url]
  }

  private struct Listing: Decodable {
    struct Entry: Decodable {
      struct File: Decodable { let sha256: String }
      let rfilename: String
      let size: Int64?
      let lfs: File?
    }
    let siblings: [Entry]
  }
}

final class ModelDownloader {
  static let shared = ModelDownloader()
  private init() {}

  private(set) var active: String?
  private(set) var progress: Double = 0
  private(set) var usingBackup = false
  private(set) var failure: String?
  /// All published state, cancellation and final installation are serialized on the main queue.
  var onChanged: (() -> Void)?
  /// Only for --test-nedlasting. A local test must never contact the production sources.
  var testSources: [ModelSource]?

  private var job: Task<Void, Never>?
  private var attempt = UUID()
  private var lastReported = Date.distantPast

  func start(_ id: String) {
    guard active == nil, let model = ModelCatalog.find(id), !ModelCatalog.isInstalled(model) else { return }
    let sources = testSources ?? ModelSource.sources(for: model)
    active = id
    progress = 0
    usingBackup = false
    failure = nil
    job = Task { @MainActor in
      var problem = t("Ingen av kildene kunne levere riktig modellfil. Prøv igjen senere.")
      for (index, source) in sources.enumerated() {
        guard !Task.isCancelled else { return }
        let token = UUID()
        attempt = token
        usingBackup = index > 0
        progress = 0
        lastReported = .distantPast
        onChanged?()
        do {
          let file = try await Self.retrieve(source, model: model) { fraction in
            DispatchQueue.main.async {
              let current = ModelDownloader.shared
              guard current.attempt == token else { return }
              current.progress = fraction
              if Date().timeIntervalSince(current.lastReported) > 0.2 {
                current.lastReported = Date()
                current.onChanged?()
              }
            }
          }
          defer { try? FileManager.default.removeItem(at: file) }
          guard !Task.isCancelled, token == attempt else { return }
          let destination = ModelCatalog.path(model)
          if FileManager.default.fileExists(atPath: destination.path) {
            _ = try FileManager.default.replaceItemAt(destination, withItemAt: file)
          } else {
            try FileManager.default.moveItem(at: file, to: destination)
          }
          finish(nil)
          return
        } catch {
          guard !Task.isCancelled, token == attempt else { return }
          // Local write failures won't be fixed by changing servers.
          if (error as NSError).domain == NSCocoaErrorDomain {
            finish(t("Kunne ikke lagre modellen: \(error.localizedDescription)"))
            return
          }
          if let network = error as? URLError, network.code == .notConnectedToInternet {
            finish(t("Nedlastingen stoppet: \(network.localizedDescription)"))
            return
          }
          // Keep trying other sources on network, HTTP and integrity failures.
          if let network = error as? URLError {
            problem = t("Nedlastingen stoppet: \(network.localizedDescription)")
          }
        }
      }
      if !Task.isCancelled { finish(problem) }
    }
    onChanged?()
  }

  func cancel() {
    guard let job else { return }
    job.cancel()
    finish(nil)
  }

  private func finish(_ message: String?) {
    attempt = UUID()
    job = nil
    active = nil
    progress = 0
    usingBackup = false
    failure = message
    onChanged?()
  }

  fileprivate enum DownloadError: Error { case invalidResponse, wrongFile }

  /// This nonisolated async function streams on a worker thread. A verified file
  /// is the only thing handed back to the main queue.
  private static func retrieve(_ source: ModelSource, model: ModelInfo,
                               report: @escaping @Sendable (Double) -> Void) async throws -> URL {
    try Task.checkCancellation()
    let parts = await source.resolvedParts(for: model)
    guard let expected = ModelIntegrity.expected(model.id), !parts.isEmpty else { throw DownloadError.wrongFile }
    let config = URLSessionConfiguration.ephemeral
    config.timeoutIntervalForRequest = 30
    config.timeoutIntervalForResource = 6 * 3600
    config.waitsForConnectivity = false
    let manager = FileManager.default
    let staged = manager.temporaryDirectory.appendingPathComponent("Fonem-" + UUID().uuidString)
    var keep = false
    defer { if !keep { try? manager.removeItem(at: staged) } }
    var offset: Int64 = 0
    for url in parts {
      try Task.checkCancellation()
      let file = manager.temporaryDirectory.appendingPathComponent("Fonem-" + UUID().uuidString)
      defer { try? manager.removeItem(at: file) }
      let transfer = ModelTransfer(file: file, offset: offset, size: expected.size, report: report)
      try await transfer.download(url, configuration: config)
      try Task.checkCancellation()
      let bytes = Int64(try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0)
      guard bytes > 0, bytes <= expected.size - offset else { throw DownloadError.wrongFile }
      if offset == 0 {
        try manager.moveItem(at: file, to: staged)
      } else {
        try append(file, to: staged)
      }
      offset += bytes
    }
    try Task.checkCancellation()
    guard offset == expected.size, ModelCatalog.usableFile(staged, for: model) else { throw DownloadError.wrongFile }
    keep = true
    return staged
  }

  private static func append(_ part: URL, to file: URL) throws {
    let input = try FileHandle(forReadingFrom: part)
    defer { try? input.close() }
    let output = try FileHandle(forWritingTo: file)
    defer { try? output.close() }
    try output.seekToEnd()
    while try autoreleasepool(invoking: { () throws -> Bool in
      try Task.checkCancellation()
      guard let data = try input.read(upToCount: 2 * 1024 * 1024), !data.isEmpty else { return false }
      try output.write(contentsOf: data)
      return true
    }) {}
  }
}

/// One URLSession task. Its private serial delegate queue owns the result, and
/// is enabled only after the continuation is ready, including on early cancel.
private final class ModelTransfer: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
  private let file: URL
  private let offset: Int64
  private let size: Int64
  private let report: @Sendable (Double) -> Void
  private var completion: CheckedContinuation<Void, Error>?
  private var fileError: Error?

  init(file: URL, offset: Int64, size: Int64, report: @escaping @Sendable (Double) -> Void) {
    self.file = file
    self.offset = offset
    self.size = size
    self.report = report
  }

  func download(_ url: URL, configuration: URLSessionConfiguration) async throws {
    let queue = OperationQueue()
    queue.maxConcurrentOperationCount = 1
    queue.isSuspended = true
    let session = URLSession(configuration: configuration, delegate: self, delegateQueue: queue)
    defer { session.finishTasksAndInvalidate() }
    let task = session.downloadTask(with: url)
    try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { continuation in
        completion = continuation
        task.resume()
        queue.isSuspended = false
      }
    } onCancel: { task.cancel() }
  }

  func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                  totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
    let remaining = size - offset
    guard totalBytesWritten <= remaining, totalBytesExpectedToWrite <= remaining else {
      fileError = ModelDownloader.DownloadError.wrongFile
      downloadTask.cancel()
      return
    }
    report(min(0.99, Double(offset + totalBytesWritten) / Double(size)))
  }

  func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
    if let http = downloadTask.response as? HTTPURLResponse, http.statusCode != 200 {
      fileError = ModelDownloader.DownloadError.invalidResponse
      return
    }
    do { try FileManager.default.moveItem(at: location, to: file) }
    catch { fileError = error }
  }

  func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
    if let problem = fileError ?? error { completion?.resume(throwing: problem) }
    else { completion?.resume() }
    completion = nil
  }
}
