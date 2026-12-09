import Foundation

// ============================================================
//  Henter en talemodell fra Hugging Face og legger den i
//  ~/Library/Application Support/Fonem/Modeller/. Dette er den
//  eneste gangen appen bruker nettet.
// ============================================================

final class Modellnedlasting: NSObject, URLSessionDownloadDelegate {
  static let delt = Modellnedlasting()

  private(set) var aktiv: String?
  private(set) var andel: Double = 0
  private(set) var feil: String?
  /// Kalles på hovedtråden når framdrift, slutt eller feil endrer seg.
  var vedEndring: (() -> Void)?

  /// Bare for «--test-nedlasting»: hent fra denne adressen i stedet for modellens egen.
  var testadresse: URL?

  private var okt: URLSession?
  private var oppgave: URLSessionDownloadTask?
  private var sistMeldt = Date.distantPast

  func start(_ id: String) {
    guard aktiv == nil, let m = Modellkatalog.finn(id), let url = testadresse ?? URL(string: m.adresse) else { return }
    if Modellkatalog.erInstallert(m) { return }
    aktiv = id
    andel = 0
    feil = nil
    let oppsett = URLSessionConfiguration.default
    oppsett.timeoutIntervalForRequest = 60
    oppsett.timeoutIntervalForResource = 6 * 3600
    // Uten nett skal det komme en melding med en gang, ikke en nedlasting som står på 0 % i timevis.
    oppsett.waitsForConnectivity = false
    let ny = URLSession(configuration: oppsett, delegate: self, delegateQueue: nil)
    okt = ny
    let o = ny.downloadTask(with: url)
    oppgave = o
    o.resume()
    vedEndring?()
  }

  func avbryt() {
    oppgave?.cancel()
    ferdig(feil: nil)
  }

  private func ferdig(feil f: String?) {
    DispatchQueue.main.async {
      self.okt?.finishTasksAndInvalidate()
      self.okt = nil
      self.oppgave = nil
      self.aktiv = nil
      self.andel = 0
      self.feil = f
      self.vedEndring?()
    }
  }

  func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
    guard totalBytesExpectedToWrite > 0 else { return }
    let ny = Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)
    DispatchQueue.main.async {
      self.andel = ny
      if Date().timeIntervalSince(self.sistMeldt) > 0.2 {
        self.sistMeldt = Date()
        self.vedEndring?()
      }
    }
  }

  func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
    // Fila må flyttes før denne funksjonen returnerer — systemet sletter den etterpå.
    let id = DispatchQueue.main.sync { self.aktiv }
    guard let id, let m = Modellkatalog.finn(id) else { return }
    if let http = downloadTask.response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
      ferdig(feil: t("Tjeneren svarte \(http.statusCode). Prøv igjen senere."))
      return
    }
    let mal = Modellkatalog.sti(m)
    do {
      let storrelse = (try FileManager.default.attributesOfItem(atPath: location.path)[.size] as? NSNumber)?.int64Value ?? 0
      guard storrelse > Int64(m.megabyte) * 900_000 else {
        ferdig(feil: t("Nedlastingen ble ikke hel. Prøv igjen."))
        return
      }
      if FileManager.default.fileExists(atPath: mal.path) { try FileManager.default.removeItem(at: mal) }
      try FileManager.default.moveItem(at: location, to: mal)
      ferdig(feil: nil)
    } catch {
      ferdig(feil: t("Kunne ikke lagre modellen: \(error.localizedDescription)"))
    }
  }

  func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
    guard let error else { return }
    if (error as NSError).code == NSURLErrorCancelled { return }
    ferdig(feil: t("Nedlastingen stoppet: \(error.localizedDescription)"))
  }
}
