import CoreAudio
import Foundation
import os

// ============================================================
//  Which microphone Fonem listens to while you are in a call.
//
//  Bluetooth headphones have two modes: music (good sound, no microphone) and call (microphone,
//  and poor sound in both ears). They go to call mode the moment ANY app opens their microphone.
//  macOS makes AirPods the default input when they connect, so «use the default microphone» ruined
//  the sound for people who had chosen the Mac's own microphone in the meeting.
//
//  So in a call Fonem uses the microphone the meeting app uses, and never makes headphones you are
//  listening to change mode. When you switch microphone in the meeting, Fonem comes along.
// ============================================================

/// Notes about calls in the Mac's own log (Console, «app.fonem.Fonem»). Names of apps and microphones, never window titles or speech.
let callLog = Logger(subsystem: "app.fonem.Fonem", category: "samtale")

enum CallMicrophone {
  /// What the choice is made from.
  struct Situation {
    /// Chosen in Settings. Empty: the Mac's choice.
    var chosen = ""
    /// The Mac's default microphone.
    var system: String?
    /// In use by the call app now.
    var call: [String] = []
    /// In use by any other app now. Headphones among these are in call mode already.
    var busy: [String] = []
    /// What sound is played on.
    var outputs: [String] = []
    /// The one Fonem uses now, when a recording is in progress.
    var current: String?
    var all: [MicChoice.Candidate] = []
    var lidClosed = false
    /// You are in a call. Not using a microphone there means nobody is supposed to hear you.
    var inCall = false
  }

  /// «F8-73-…-77:input» and «F8-73-…-77:output» are the same headphones.
  static func hardware(_ uid: String) -> String {
    for end in [":input", ":output"] where uid.hasSuffix(end) { return String(uid.dropLast(end.count)) }
    return uid
  }

  /// Would opening this microphone make the sound worse in headphones somebody is listening to?
  static func ruinsSound(_ c: MicChoice.Candidate, _ s: Situation) -> Bool {
    c.isSlow && !c.isPhone && !s.busy.contains(c.uid) && !s.call.contains(c.uid)
      && s.outputs.contains { hardware($0) == hardware(c.uid) }
  }

  /// None: only headphones that are being listened to have a microphone, and it is off in the call.
  static func choose(_ s: Situation) -> String? {
    let usable = s.all.filter { !(s.lidClosed && $0.isInLid) }
    let harmless = usable.filter { !ruinsSound($0, s) }
    func has(_ uid: String?) -> Bool { harmless.contains { $0.uid == uid } }
    if has(s.chosen) { return s.chosen }
    // The microphone the meeting hears you through. A virtual one may be silent for others, so it is left out.
    let inCall = harmless.filter { s.call.contains($0.uid) && !$0.isVirtual }
    if let c = inCall.first(where: { $0.uid == s.current }) ?? inCall.first { return c.uid }
    // Nothing to follow (muted, or no call app): stay where we are.
    if has(s.current) { return s.current }
    let own = harmless.filter { !$0.isPhone && !$0.isVirtual }
    if let c = own.first(where: { $0.uid == s.system && !$0.isSlow }) ?? own.first(where: \.builtIn) ?? own.first(where: { !$0.isSlow }) ?? own.first { return c.uid }
    if s.inCall, !s.all.isEmpty { return nil }
    // A meeting in the room, and only the headphones have a microphone (a Mac with the lid closed, for example).
    return MicChoice.wanted(s.chosen, system: s.system, all: s.all, lidClosed: s.lidClosed)
  }

  // MARK: With the devices on this Mac

  static func situation(chosen: String, current: String? = nil) -> Situation {
    let others = AudioProcesses.all().filter { $0.pid != getpid() }
    let call = others.filter { $0.usesMicrophone && CallWatcher.isCallApp($0.bundleID) }
    var outputs = others.flatMap(\.speakers)
    if let d = AudioDevices.defaultOutputUID() { outputs.append(d) }
    return Situation(
      chosen: chosen, system: AudioDevices.defaultInput()?.uid, call: call.flatMap(\.microphones), busy: others.flatMap(\.microphones),
      outputs: outputs, current: current, all: MicChoice.candidates(), lidClosed: MicChoice.isLidClosed,
      inCall: !call.isEmpty || CallWatcher.shared.active != nil)
  }

  /// For a dictation: as set in Settings, except in the middle of a call, where the sound of the others comes first.
  static func forDictation(_ chosen: String) -> (uid: String, inCall: Bool) {
    // A call that has only just begun is not announced yet, so the audio system is asked too.
    let s = situation(chosen: chosen)
    guard s.inCall || MeetingRecorder.shared.isRecording else { return (chosen, false) }
    return (choose(s) ?? chosen, true)
  }
}
