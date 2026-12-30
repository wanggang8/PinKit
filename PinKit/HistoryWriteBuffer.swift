import Darwin
import Foundation

enum HistoryWriteError: LocalizedError {
  case full
  var errorDescription: String? { tr("写入队列已满。") }
}

// No contents are written until the temporary file has been unlinked. Its last
// mapping releases the file, including on cancellation or process exit.
private func stageHistoryClip(_ clip: Clip) throws -> Clip {
  try Task.checkCancellation()
  var path = Array(
    FileManager.default.temporaryDirectory.appending(path: "PinKit-pending.XXXXXX").path.utf8CString
  )
  let fd = mkstemp(&path)
  guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
  defer { Darwin.close(fd) }
  guard unlink(path) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
  let writer = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
  let data = clip.data
  for offset in stride(from: 0, to: data.count, by: HistoryText.blockSize) {
    try Task.checkCancellation()
    let index = data.startIndex + offset
    try writer.write(contentsOf: data[index..<min(index + HistoryText.blockSize, data.endIndex)])
  }
  try Task.checkCancellation()
  guard let address = mmap(nil, data.count, PROT_READ, MAP_PRIVATE, fd, 0), address != MAP_FAILED
  else {
    throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
  }
  let mapped = Data(bytesNoCopy: address, count: data.count, deallocator: .unmap)
  return Clip(
    kind: clip.kind, data: mapped, created: clip.created, canRecord: clip.canRecord,
    source: clip.source,
    recognized: clip.recognized, indexableCapture: clip.indexableCapture)
}

@MainActor final class HistoryWriteBuffer {
  struct Limits {
    var memory = 32 * 1024 * 1024
    var temporary = 256 * 1024 * 1024
    var count = 1024
  }
  private enum Payload {
    case memory(Clip)
    case file(Task<Clip, Error>)
  }
  private struct Write {
    let task: Task<Void, Never>
    let cancelTransfer: () -> Void
  }
  private let limits: Limits
  private var pending = [UInt64: Write]()
  private var ticket: UInt64 = 0
  private var tail: Task<Void, Never>?
  private(set) var memoryBytes = 0
  private(set) var stagingBytes = 0
  private(set) var temporaryBytes = 0
  var isEmpty: Bool { pending.isEmpty }
  var count: Int { pending.count }

  init(limits: Limits = Limits()) { self.limits = limits }

  func enqueue(
    _ clip: Clip, diskLimit: Int,
    write: @escaping @MainActor (Result<Clip, Error>) async -> Void
  ) throws {
    let bytes = clip.data.count
    guard bytes > 0, bytes <= diskLimit else { throw HistoryError.capacity }
    guard count < limits.count else { throw HistoryWriteError.full }
    // A single oversized copy can go directly to the store when there is no backlog.
    let direct = isEmpty || memoryBytes + bytes <= limits.memory
    let payload: Payload
    if direct {
      memoryBytes += bytes
      payload = .memory(clip)
    } else {
      guard stagingBytes + bytes <= limits.memory,
        temporaryBytes + bytes <= min(limits.temporary, diskLimit)
      else { throw HistoryWriteError.full }
      stagingBytes += bytes
      temporaryBytes += bytes
      payload = .file(Task.detached(priority: .userInitiated) { try stageHistoryClip(clip) })
    }
    ticket &+= 1
    let id = ticket
    let task = Task { [previous = tail] in
      let prepared: Result<Clip, Error>
      switch payload {
      case .file(let transfer):
        prepared = await transfer.result
        stagingBytes -= bytes
      case .memory(let clip):
        prepared = .success(clip)
      }
      await previous?.value
      if !Task.isCancelled { await write(prepared) }
      if direct { memoryBytes -= bytes } else { temporaryBytes -= bytes }
      pending[id] = nil
      if pending.isEmpty { tail = nil }
    }
    pending[id] = Write(task: task) {
      if case .file(let transfer) = payload { transfer.cancel() }
    }
    tail = task
  }

  func flush() async { await tail?.value }

  func cancel() {
    for item in pending.values {
      item.task.cancel()
      item.cancelTransfer()
    }
  }
}
