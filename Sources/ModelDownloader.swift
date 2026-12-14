import Foundation

// ============================================================
//  Downloads a speech model from Hugging Face and puts it in
//  ~/Library/Application Support/Fonem/Modeller/. Besides this, the
//  network is used for feedback the user sends (Feedback.swift) and
//  for asking GitHub about new versions (Updates.swift). Nothing else.
// ============================================================

final class ModelDownloader: NSObject, URLSessionDownloadDelegate {
  static let shared = ModelDownloader()

  private(set) var active: String?
  private(set) var progress: Double = 0
  private(set) var failure: String?
  /// Called on the main thread when progress, completion or error changes.
  var onChanged: (() -> Void)?

  /// Only for «--test-nedlasting»: download from this address instead of the model's own.
  var testURL: URL?

  private var session: URLSession?
  private var task: URLSessionDownloadTask?
  private var lastReported = Date.distantPast

  func start(_ id: String) {
    guard active == nil, let m = ModelCatalog.find(id), let url = testURL ?? URL(string: m.address) else { return }
    if ModelCatalog.isInstalled(m) { return }
    active = id
    progress = 0
    failure = nil
    let config = URLSessionConfiguration.default
    config.timeoutIntervalForRequest = 60
    config.timeoutIntervalForResource = 6 * 3600
    // Without network there should be a message right away, not a download stuck at 0 % for hours.
    config.waitsForConnectivity = false
    let new = URLSession(configuration: config, delegate: self, delegateQueue: nil)
    session = new
    let o = new.downloadTask(with: url)
    task = o
    o.resume()
    onChanged?()
  }

  func cancel() {
    guard let task else { return }
    task.cancel()
    done(task, failure: nil)
  }

  private func done(_ completed: URLSessionTask, failure f: String?) {
    DispatchQueue.main.async {
      guard completed === self.task else { return }
      self.session?.finishTasksAndInvalidate()
      self.session = nil
      self.task = nil
      self.active = nil
      self.progress = 0
      self.failure = f
      self.onChanged?()
    }
  }

  func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
    guard totalBytesExpectedToWrite > 0 else { return }
    let new = Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)
    DispatchQueue.main.async {
      guard downloadTask === self.task else { return }
      self.progress = new
      if Date().timeIntervalSince(self.lastReported) > 0.2 {
        self.lastReported = Date()
        self.onChanged?()
      }
    }
  }

  func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
    // The file must be moved before this function returns — the system deletes it afterwards.
    let id = DispatchQueue.main.sync { self.task === downloadTask ? self.active : nil }
    guard let id, let m = ModelCatalog.find(id) else { return }
    if let http = downloadTask.response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
      done(downloadTask, failure: t("Tjeneren svarte \(http.statusCode). Prøv igjen senere."))
      return
    }
    let template = ModelCatalog.path(m)
    do {
      guard ModelCatalog.usableFile(location, for: m) else {
        done(downloadTask, failure: t("Modellfilen bestod ikke kontrollen. Prøv å laste den ned på nytt."))
        return
      }
      // Cancellation or a different download may have won while hashing.
      guard DispatchQueue.main.sync(execute: { self.task === downloadTask && downloadTask.state != .canceling }) else { return }
      if FileManager.default.fileExists(atPath: template.path) {
        _ = try FileManager.default.replaceItemAt(template, withItemAt: location)
      } else {
        try FileManager.default.moveItem(at: location, to: template)
      }
      done(downloadTask, failure: nil)
    } catch {
      done(downloadTask, failure: t("Kunne ikke lagre modellen: \(error.localizedDescription)"))
    }
  }

  func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
    guard let error else { return }
    if (error as NSError).code == NSURLErrorCancelled { return }
    done(task, failure: t("Nedlastingen stoppet: \(error.localizedDescription)"))
  }
}
