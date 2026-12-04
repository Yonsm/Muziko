#if os(iOS)
import Foundation
import UniformTypeIdentifiers
import MuzikoCore

/// iOS / iPadOS 专属「文件」音频安全导入服务（与 JSON 个人数据备份完全隔离）：
/// - 严格配对 startAccessingSecurityScopedResource / stopAccessingSecurityScopedResource
/// - 通过 NSFileCoordinator 读取本机 Files 与 iCloud Drive 文件
/// - 先写入同目录隐藏临时文件（以 '.' 开头，Go 扫描器自动忽略），完整落盘且未取消后才原子改名入库
/// - 同名永不覆盖，自动追加 (2)/(3) 后缀；取消或读盘失败不留下任何正式残件
enum iOSAudioImportService {
    /// 与 Go 核心 server/library/library.go 保持完全一致的音频扩展名集合
    static let supportedExtensions: Set<String> = [
        "mp3", "flac", "m4a", "aac", "ogg", "opus", "wav", "ape"
    ]

    static var allowedContentTypes: [UTType] {
        var types: [UTType] = [.folder, .audio, .mp3, .mpeg4Audio, .wav]
        for ext in ["flac", "aac", "ogg", "opus", "ape", "m4a"] {
            if let ut = UTType(filenameExtension: ext), !types.contains(ut) {
                types.append(ut)
            }
        }
        return types
    }

    struct ImportSummary: Sendable {
        let importedCount: Int
        let renamedCount: Int
        let skippedUnsupportedCount: Int
        let failedCount: Int
        let cancelled: Bool

        var toastMessage: String {
            if cancelled {
                if importedCount > 0 {
                    return tr("已取消剩余导入（已安全入库 \(importedCount) 首）", "Import cancelled (\(importedCount) imported)")
                }
                return tr("已取消导入音频", "Audio import cancelled")
            }
            if importedCount == 0 {
                if skippedUnsupportedCount > 0 && failedCount == 0 {
                    return tr("所选文件不是受支持的音频格式（已跳过 \(skippedUnsupportedCount) 个）", "Unsupported audio format (\(skippedUnsupportedCount) skipped)")
                }
                if failedCount > 0 {
                    return tr("音频导入失败（\(failedCount) 个文件读取或写入失败）", "Audio import failed (\(failedCount) failed)")
                }
                return tr("未导入任何音频文件", "No audio files imported")
            }
            var parts = [tr("已导入 \(importedCount) 首音频", "Imported \(importedCount) tracks")]
            if renamedCount > 0 { parts.append(tr("重命名防覆盖 \(renamedCount) 首", "\(renamedCount) renamed")) }
            if skippedUnsupportedCount > 0 { parts.append(tr("跳过不支持 \(skippedUnsupportedCount) 个", "\(skippedUnsupportedCount) skipped")) }
            if failedCount > 0 { parts.append(tr("失败 \(failedCount) 个", "\(failedCount) failed")) }
            return parts.joined(separator: tr("，", ", "))
        }
    }

    static func importAudioFiles(_ urls: [URL], into targetDirPath: String) async -> ImportSummary {
        let worker = Task.detached(priority: .userInitiated) {
            importAudioFilesSync(urls, into: targetDirPath)
        }
        return await withTaskCancellationHandler {
            await worker.value
        } onCancel: {
            worker.cancel()
        }
    }

    private static func importAudioFilesSync(_ urls: [URL], into targetDirPath: String) -> ImportSummary {
        let fm = FileManager.default
        let targetDir = URL(fileURLWithPath: targetDirPath, isDirectory: true)
        do {
            try fm.createDirectory(at: targetDir, withIntermediateDirectories: true)
        } catch {
            return ImportSummary(
                importedCount: 0,
                renamedCount: 0,
                skippedUnsupportedCount: 0,
                failedCount: urls.count,
                cancelled: false
            )
        }

        let targetStdPath = targetDir.resolvingSymlinksInPath().standardizedFileURL.path
        var imported = 0
        var renamed = 0
        var skipped = 0
        var failed = 0
        var cancelled = false

        func isInsideTarget(_ u: URL) -> Bool {
            let p = u.resolvingSymlinksInPath().standardizedFileURL.path
            return p == targetStdPath || p.hasPrefix(targetStdPath + "/")
        }

        func importOne(_ fileURL: URL, into destDir: URL, countUnsupported: Bool) {
            if isInsideTarget(fileURL) { return }
            let sanitized = sanitizeFilename(fileURL.lastPathComponent)
            let ext = (sanitized as NSString).pathExtension.lowercased()
            guard !sanitized.isEmpty, supportedExtensions.contains(ext) else {
                if countUnsupported { skipped += 1 }
                return
            }
            do {
                if destDir != targetDir { try fm.createDirectory(at: destDir, withIntermediateDirectories: true) }
                let didRename = try copySingleAudioAtomically(from: fileURL, preferredFilename: sanitized, into: destDir, fm: fm)
                imported += 1
                if didRename { renamed += 1 }
            } catch is CancellationError {
                cancelled = true
            } catch {
                failed += 1
            }
        }

        for url in urls {
            if Task.isCancelled || cancelled { cancelled = true; break }
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            if isInsideTarget(url) { continue }

            if (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true {
                let rootName = sanitizeFilename(url.lastPathComponent)
                let baseDest = rootName.isEmpty ? targetDir : targetDir.appendingPathComponent(rootName, isDirectory: true)
                let rootComps = url.resolvingSymlinksInPath().standardizedFileURL.pathComponents
                if let enumerator = fm.enumerator(at: url, includingPropertiesForKeys: [.isRegularFileKey, .isDirectoryKey], options: [.skipsHiddenFiles, .skipsPackageDescendants]) {
                    for case let child as URL in enumerator {
                        if Task.isCancelled || cancelled { cancelled = true; break }
                        guard (try? child.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true else { continue }
                        let relDirs = child.resolvingSymlinksInPath().standardizedFileURL.pathComponents.dropFirst(rootComps.count).dropLast().map(sanitizeFilename).filter { !$0.isEmpty }
                        let destDir = relDirs.reduce(baseDest) { $0.appendingPathComponent($1, isDirectory: true) }
                        importOne(child, into: destDir, countUnsupported: false)
                    }
                }
            } else {
                importOne(url, into: targetDir, countUnsupported: true)
            }
        }

        return ImportSummary(
            importedCount: imported,
            renamedCount: renamed,
            skippedUnsupportedCount: skipped,
            failedCount: failed,
            cancelled: cancelled
        )
    }

    private static func sanitizeFilename(_ raw: String) -> String {
        let base = (raw as NSString).lastPathComponent
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: ":", with: "_")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if base.isEmpty || base == "." || base == ".." || base.hasPrefix(".") {
            return ""
        }
        return base
    }

    private static func copySingleAudioAtomically(
        from sourceURL: URL,
        preferredFilename: String,
        into targetDir: URL,
        fm: FileManager
    ) throws -> Bool {
        let stagingURL = targetDir.appendingPathComponent(".muziko-importing-\(UUID().uuidString).part")
        defer {
            if fm.fileExists(atPath: stagingURL.path) {
                try? fm.removeItem(at: stagingURL)
            }
        }

        var coordError: NSError?
        var copyError: Error?
        var didRunCoordinatedRead = false
        let coordinator = NSFileCoordinator(filePresenter: nil)
        coordinator.coordinate(readingItemAt: sourceURL, options: [], error: &coordError) { coordinatedURL in
            didRunCoordinatedRead = true
            do {
                try streamCopy(from: coordinatedURL, to: stagingURL, fm: fm)
            } catch {
                copyError = error
            }
        }

        if let err = copyError {
            throw err
        }
        if !didRunCoordinatedRead {
            if fm.isReadableFile(atPath: sourceURL.path) {
                try streamCopy(from: sourceURL, to: stagingURL, fm: fm)
            } else if let err = coordError {
                throw err
            }
        }
        try Task.checkCancellation()

        // 原子分配不冲突的目标文件名，绝不覆盖已有曲目
        let ext = (preferredFilename as NSString).pathExtension
        let stem = (preferredFilename as NSString).deletingPathExtension
        for attempt in 1...9999 {
            try Task.checkCancellation()
            let candidateName: String
            if attempt == 1 {
                candidateName = preferredFilename
            } else {
                candidateName = "\(stem) (\(attempt)).\(ext)"
            }
            let destURL = targetDir.appendingPathComponent(candidateName)
            if fm.fileExists(atPath: destURL.path) {
                continue
            }
            do {
                try fm.moveItem(at: stagingURL, to: destURL)
                return attempt > 1
            } catch let err as NSError where err.domain == NSCocoaErrorDomain && err.code == NSFileWriteFileExistsError {
                continue
            }
        }
        throw NSError(domain: "me.muziko.import", code: 2, userInfo: [NSLocalizedDescriptionKey: tr("目标目录同名文件过多，无法分配新文件名", "Too many duplicate filenames in target folder")])
    }

    private static func streamCopy(from sourceURL: URL, to stagingURL: URL, fm: FileManager) throws {
        try Task.checkCancellation()
        if fm.fileExists(atPath: stagingURL.path) { try? fm.removeItem(at: stagingURL) }
        try fm.copyItem(at: sourceURL, to: stagingURL)
        let attrs = try fm.attributesOfItem(atPath: stagingURL.path)
        let size = (attrs[.size] as? NSNumber)?.int64Value ?? 0
        guard size > 0 else {
            throw NSError(domain: "me.muziko.import", code: 3, userInfo: [NSLocalizedDescriptionKey: tr("音频文件为空", "Audio file is empty")])
        }
    }
}
#endif
