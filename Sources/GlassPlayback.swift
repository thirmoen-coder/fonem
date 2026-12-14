import AVFoundation
import NaturalLanguage
import SwiftUI

@available(macOS 26.0, *)
enum GlassLibraryClip {
  static func levels(_ samples: [Float]) -> [CGFloat] {
    let step = max(1, samples.count / 250)
    let peaks = stride(from: 0, to: samples.count, by: step).map { index -> CGFloat in
      let peak = samples[index..<min(index + step, samples.count)].reduce(Float(0)) {
        max($0, abs($1))
      }
      return CGFloat(sqrt(peak))
    }
    let maximum = max(0.0001, peaks.max() ?? 0)
    return peaks.map { $0 / maximum }
  }
}

@available(macOS 26.0, *)
final class GlassClipPlayer: NSObject, ObservableObject, AVSpeechSynthesizerDelegate {
  @Published private(set) var reading = false
  private lazy var voice: AVSpeechSynthesizer = {
    let value = AVSpeechSynthesizer()
    value.delegate = self
    return value
  }()
  private var utterance: AVSpeechUtterance?
  func read(_ row: HistoryEntry, text: String) {
    if reading {
      stop()
      return
    }
    stop()
    let language = NLLanguageRecognizer.dominantLanguage(for: text)?.rawValue ?? Store.settings.value.language
    let identifier = SpeechLanguage.isNorwegian(language) ? "nb-NO" : language
    let speech = AVSpeechUtterance(string: text)
    guard let voice = AVSpeechSynthesisVoice(language: identifier) else {
      AppModel.shared.si(t("Fant ingen systemstemme for språket."), failure: true)
      return
    }
    speech.voice = voice
    utterance = speech
    id = row.id
    reading = true
    self.voice.speak(speech)
  }
  func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance)
  {
    if self.utterance === utterance { stop() }
  }
  func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance)
  {
    if self.utterance === utterance { stop() }
  }

  @Published var id: String?
  @Published var playing = false
  @Published var fraction: Double = 0
  private var audio: AVAudioPlayer?
  private var timer: Timer?
  func stop() {
    if reading {
      utterance = nil
      reading = false
      voice.stopSpeaking(at: .immediate)
    }
    timer?.invalidate()
    timer = nil
    audio?.stop()
    audio = nil
    id = nil
    playing = false
    fraction = 0
  }
  func bind(_ row: HistoryEntry) -> Bool {
    if id == row.id, audio != nil { return true }
    stop()
    guard row.hasAudio, let player = try? AVAudioPlayer(contentsOf: RecordingStore.path(row.id)) else {
      return false
    }
    audio = player
    id = row.id
    return true
  }
  func toggle(_ row: HistoryEntry) {
    guard bind(row), let audio else {
      AppModel.shared.si(t("Kunne ikke åpne lyden"), failure: true)
      return
    }
    if playing {
      audio.pause()
      playing = false
      timer?.invalidate()
      return
    }
    if fraction >= 0.999 { audio.currentTime = 0 }
    guard audio.play() else {
      AppModel.shared.si(t("Kunne ikke spille av"), failure: true)
      return
    }
    playing = true
    let poll = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] tick in
      guard let self, let audio = self.audio, audio.isPlaying else {
        self?.stop()
        tick.invalidate()
        return
      }
      self.fraction = audio.currentTime / max(0.01, audio.duration)
    }
    timer = poll
    RunLoop.main.add(poll, forMode: .common)
  }
  func seek(_ row: HistoryEntry, position: Double) {
    guard bind(row), let audio else { return }
    fraction = min(1, max(0, position))
    audio.currentTime = fraction * audio.duration
  }
}

@available(macOS 26.0, *)
func glassClock(_ value: Double) -> String {
  let seconds = max(0, Int(value.rounded()))
  return String(format: "%d:%02d", seconds / 60, seconds % 60)
}

@available(macOS 26.0, *)
extension GlassState {
  func canPlay(_ row: HistoryEntry) -> Bool {
    row.hasAudio && amplitudes[row.id] != nil && !pendingAudio.contains(row.id)
  }

  // Used for new entries, global dictation, and older files after relaunch.
  // Only load the waveform in focus, never the whole recording library.
  func preparePlayback(_ row: HistoryEntry) {
    let id = row.id
    guard row.hasAudio, amplitudes[id] == nil, !pendingAudio.contains(id) else { return }
    pendingAudio.insert(id)
    failedAudio.remove(id)
    audioIO.async { [weak self] in
      RecordingStore.flush()
      let url = RecordingStore.path(id)
      let duration = (try? AVAudioPlayer(contentsOf: url))?.duration ?? 0
      let levels = duration > 0 ? (try? SoundFile.read(url)).map(GlassLibraryClip.levels) : nil
      DispatchQueue.main.async { [weak self] in
        guard let self, self.pendingAudio.remove(id) != nil,
          Store.history.value.contains(where: { $0.id == id && $0.hasAudio }) else { return }
        if let levels, !levels.isEmpty {
          self.amplitudes[id] = levels
        } else {
          self.failedAudio.insert(id)
        }
      }
    }
  }

  func add(_ entry: HistoryEntry, to m: AppModel, samples: [Float]) {
    var row = entry
    let current = Store.settings.value
    let history = current.saveHistory && (captureSettings?.saveHistory ?? true)
    row.hasAudio = history && current.saveAudio && (captureSettings?.saveAudio ?? true) && !samples.isEmpty
    captureSettings = nil
    var evicted: [String] = []
    let stored = history && Store.history.commit { list in
      list.insert(row, at: 0)
      if list.count > 4000 {
        evicted = list.dropFirst(4000).filter(\.hasAudio).map(\.id)
        list.removeLast(list.count - 4000)
      }
    }
    if stored {
      for id in evicted { RecordingStore.delete(id) }
      if row.hasAudio {
        // Enqueue before returning so quit and delete always follow this write.
        RecordingStore.save(samples, id: row.id)
        preparePlayback(row)
      }
    } else {
      row.hasAudio = false
      drafts.insert(row, at: 0)
      if history {
        m.si(t("Kunne ikke lagre. Utkastet er bare i minnet. Kopier det før du avslutter."), failure: true)
      }
    }
    showAll(m)
    selected = row.id
    Store.statistics.commit(keepingDraft: true) { stats in
      let key = Statistics.key(row.timestamp)
      var day = stats.days[key] ?? Statistics.Day()
      day.word += row.word
      day.seconds += row.seconds
      day.total += 1
      stats.days[key] = day
      stats.apps[row.app, default: 0] += row.word
      stats.categories[row.category, default: 0] += row.word
    }
    m.refresh()
    announce(stored ? t("Diktering klar") : t("Utkast klart. Kopier teksten før du avslutter."))
  }
}
