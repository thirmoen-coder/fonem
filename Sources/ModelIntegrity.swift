import Foundation
import CryptoKit

/// Metadata checks are cheap enough for the model picker. Hashing belongs only on
/// the speech or download queue. Keep results in memory until the file changes.
enum ModelIntegrity {
  private struct Stamp: Equatable {
    let device: dev_t
    let inode: ino_t
    let size: off_t
    let seconds: Int
    let nanoseconds: Int

    init?(_ file: URL) {
      var info = stat()
      guard stat(file.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else { return nil }
      device = info.st_dev
      inode = info.st_ino
      size = info.st_size
      seconds = info.st_ctimespec.tv_sec
      nanoseconds = info.st_ctimespec.tv_nsec
    }
  }

  private static let lock = NSLock()
  private static var cache: [String: (Stamp, Bool)] = [:]

  // Several Q5 files have identical lengths. Filenames and GGML headers
  // alone cannot distinguish a specialist model from a multilingual model.
  static func expected(_ id: String) -> (size: Int64, sha256: String)? {
    switch id {
    case "nb-large-q5": return (1_081_140_203, "feb5951ae694a62cfeb81fb501f6cfa8cc50d96bcddb1e4e8215f7006bac23a2")
    case "nb-large": return (3_095_033_483, "0f2f66f22e11a7c7da3c582d8e5c89cb2c0011753ba9c7c9731e320a4ba33e76")
    case "nb-medium-q5": return (539_212_484, "18733de634af639a43b0f8c5f5a2ea0920de4c5b32a5570ec130981581c0e5e7")
    case "da-edda-q5": return (574_041_195, "9bdfd79be6fad58b0a6f273526fe7e3fdc856bea7b31c19d032c8352d0bf0197")
    case "sv-kb-q5": return (1_081_140_203, "6d2863812d7410322bb7d8647a5c7260761300fa946714c9ed66d22bb30bcb19")
    case "turbo-q5": return (574_041_195, "394221709cd5ad1f40c46e6031ca61bce88931e6e088c188294c6d5a55ffa7e2")
    case "large-v3-q5": return (1_081_140_203, "d75795ecff3f83b5faa89d1900604ad8c780abd5739fae406de19f23ecd98ad1")
    default: return nil
    }
  }

  static func accepts(_ file: URL, for m: ModelInfo, verify: Bool, cacheResult: Bool = true) -> Bool {
    guard let stamp = Stamp(file) else { return false }
    guard let expected = expected(m.id), stamp.size == expected.size else { return false }
    if let (checked, valid) = lock.withLock({ cache[m.id] }), checked == stamp { return valid }
    guard verify else { return true }
    guard let input = try? FileHandle(forReadingFrom: file) else { return false }
    defer { try? input.close() }
    var hash = SHA256()
    do {
      while try autoreleasepool(invoking: { () throws -> Bool in
        try Task.checkCancellation()
        guard let part = try input.read(upToCount: 2 * 1024 * 1024), !part.isEmpty else { return false }
        hash.update(data: part)
        return true
      }) {}
    } catch { return false }
    guard Stamp(file) == stamp else { return false }
    let valid = hash.finalize().map { String(format: "%02x", $0) }.joined() == expected.sha256
    // Verifying a temporary file must not evict the status of the installed copy.
    if cacheResult { lock.withLock { cache[m.id] = (stamp, valid) } }
    return valid
  }
}
