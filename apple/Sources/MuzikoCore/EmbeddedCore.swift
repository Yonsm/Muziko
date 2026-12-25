import Foundation

@_silgen_name("MuzikoOpenService")
private func c_muziko_open(
    _ musicDir: UnsafePointer<CChar>
) -> UnsafeMutablePointer<CChar>?

@_silgen_name("MuzikoInvoke")
private func c_muziko_invoke(
    _ handle: UnsafePointer<CChar>,
    _ op: UnsafePointer<CChar>,
    _ args: UnsafePointer<CChar>
) -> UnsafeMutablePointer<CChar>?

@_silgen_name("MuzikoReadLibraryPic")
private func c_muziko_read_library_pic(
    _ handle: UnsafePointer<CChar>,
    _ file: UnsafePointer<CChar>,
    _ outLen: UnsafeMutablePointer<Int32>?
) -> UnsafeMutablePointer<CChar>?

@_silgen_name("MuzikoCloseService")
private func c_muziko_close(_ handle: UnsafePointer<CChar>)

@_silgen_name("MuzikoFreeString")
private func c_muziko_free_string(_ ptr: UnsafeMutablePointer<CChar>?)

/// 进程内内置 Go 核心：直接调用服务层，不启动 HTTP 服务。
public final class EmbeddedCoreManager: @unchecked Sendable {
    public static let shared = EmbeddedCoreManager()

    private struct UncheckedJSONBox: @unchecked Sendable {
        let value: [String: Any]
    }

    private let lock = NSLock()
    private let openLock = NSLock()
    private let ioQueue = DispatchQueue(
        label: "me.muziko.io",
        qos: .userInitiated,
        attributes: .concurrent
    )
    private let picQueue: OperationQueue = {
        let q = OperationQueue()
        q.name = "me.muziko.pic"
        q.qualityOfService = .userInitiated
        q.maxConcurrentOperationCount = 4
        return q
    }()
    private var handle: String = ""
    private var activeMusicDir: String = ""

    private init() {}

    public var currentMusicDir: String {
        lock.lock()
        defer { lock.unlock() }
        return activeMusicDir
    }

    public var isRunning: Bool {
        lock.lock()
        defer { lock.unlock() }
        return !handle.isEmpty
    }

    public static func defaultMusicDir() -> String {
        let fm = FileManager.default
        #if os(macOS)
        if let music = fm.urls(for: .musicDirectory, in: .userDomainMask).first {
            try? fm.createDirectory(at: music, withIntermediateDirectories: true)
            return music.path
        }
        #endif
        let base = fm.urls(for: .documentDirectory, in: .userDomainMask).first ?? fm.temporaryDirectory
        let dir = base.appendingPathComponent("Music", isDirectory: true)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.path
    }

    /// 打开进程内服务；同一曲库目录重复调用直接复用。
    @discardableResult
    public func open(musicDir: String = "") -> Result<Void, Error> {
        openLock.lock()
        defer { openLock.unlock() }
        var isDir: ObjCBool = false
        let resolved = (!musicDir.isEmpty && FileManager.default.fileExists(atPath: musicDir, isDirectory: &isDir) && isDir.boolValue)
            ? musicDir
            : Self.defaultMusicDir()

        let oldHandle: String = lock.withLock {
            if !handle.isEmpty && activeMusicDir == resolved {
                return "__REUSE__"
            }
            let prev = handle
            handle = ""
            return prev
        }
        if oldHandle == "__REUSE__" {
            return .success(())
        }
        if !oldHandle.isEmpty {
            oldHandle.withCString { c_muziko_close($0) }
        }

        let dataDir = UserStore.defaultFileURL().deletingLastPathComponent().path
        let openArg: String
        if let d = try? JSONSerialization.data(withJSONObject: ["musicDir": resolved, "dataDir": dataDir]),
           let s = String(data: d, encoding: .utf8) {
            openArg = s
        } else {
            openArg = resolved
        }
        let raw = openArg.withCString { mPtr in
            c_muziko_open(mPtr)
        }
        guard let raw else {
            return .failure(MuzikoAPIError.core(tr("内置核心初始化失败", "Built-in core init failed")))
        }
        defer { c_muziko_free_string(raw) }
        let out = String(cString: raw)
        if out.hasPrefix("ERR:") {
            return .failure(MuzikoAPIError.core(String(out.dropFirst(4))))
        }
        let replaced: String = lock.withLock {
            let prev = handle
            handle = out
            activeMusicDir = resolved
            return prev
        }
        if !replaced.isEmpty && replaced != out {
            replaced.withCString { c_muziko_close($0) }
        }
        return .success(())
    }

    /// 调用服务层操作并解析 JSON。
    public func invoke(_ op: String, _ args: [String: Any] = [:]) throws -> [String: Any] {
        lock.lock()
        let current = handle
        lock.unlock()
        guard !current.isEmpty else {
            throw MuzikoAPIError.core(tr("内置核心未启动", "Built-in core not started"))
        }
        var body = args
        if op != "userdata_put", !op.hasPrefix("store_"), body["lang"] == nil {
            body["lang"] = MuzikoL10n.langCode
        }
        let payload: String
        if body.isEmpty {
            payload = "{}"
        } else {
            let data = try JSONSerialization.data(withJSONObject: body, options: [])
            payload = String(data: data, encoding: .utf8) ?? "{}"
        }
        let raw = current.withCString { hPtr in
            op.withCString { oPtr in
                payload.withCString { aPtr in
                    c_muziko_invoke(hPtr, oPtr, aPtr)
                }
            }
        }
        guard let raw else {
            throw MuzikoAPIError.core(tr("内置核心无响应", "Built-in core not responding"))
        }
        defer { c_muziko_free_string(raw) }
        let text = String(cString: raw)
        guard let data = text.data(using: .utf8),
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw MuzikoAPIError.core(tr("内置核心返回了无效数据", "Built-in core returned invalid data"))
        }
        if let err = obj["error"] as? String {
            throw MuzikoAPIError.core(err)
        }
        return obj
    }

    /// 在独立并发 I/O 队列上异步调用服务层，不阻塞主线程与 Swift 协作线程池。
    public func invokeAsync(_ op: String, _ args: sending [String: Any] = [:]) async throws -> [String: Any] {
        try Task.checkCancellation()
        let boxedArgs = UncheckedJSONBox(value: args)
        let boxedResult: UncheckedJSONBox = try await withCheckedThrowingContinuation { continuation in
            ioQueue.async { [weak self] in
                guard let self else {
                    continuation.resume(throwing: MuzikoAPIError.core(tr("内置核心不可用", "Built-in core unavailable")))
                    return
                }
                do {
                    let res = try self.invoke(op, boxedArgs.value)
                    continuation.resume(returning: UncheckedJSONBox(value: res))
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
        try Task.checkCancellation()
        return boxedResult.value
    }

    /// 直接读取本地曲库封面原始二进制字节（跳过 Base64 与 JSON 编解码）。
    public func readLibraryPicAsync(file: String) async -> Data? {
        let current = lock.withLock { handle }
        guard !current.isEmpty, !file.isEmpty else { return nil }
        return await withCheckedContinuation { continuation in
            picQueue.addOperation {
                var outLen: Int32 = 0
                let raw = current.withCString { hPtr in
                    file.withCString { fPtr in
                        c_muziko_read_library_pic(hPtr, fPtr, &outLen)
                    }
                }
                guard let raw, outLen > 0 else {
                    if let raw { c_muziko_free_string(raw) }
                    continuation.resume(returning: nil)
                    return
                }
                let data = Data(bytes: raw, count: Int(outLen))
                c_muziko_free_string(raw)
                continuation.resume(returning: data)
            }
        }
    }

    public func close(timeout: TimeInterval? = nil) {
        lock.lock()
        let current = handle
        handle = ""
        lock.unlock()
        guard !current.isEmpty else { return }
        guard let timeout else {
            current.withCString { c_muziko_close($0) }
            return
        }
        let sem = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: .userInitiated).async {
            current.withCString { c_muziko_close($0) }
            sem.signal()
        }
        _ = sem.wait(timeout: .now() + timeout)
    }
}
