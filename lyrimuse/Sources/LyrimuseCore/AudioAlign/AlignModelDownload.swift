import Combine
import CryptoKit
import Foundation
import os

/// 能在 App 里一键下载的一个对齐模型。
public struct AudioAlignModelDownload: Sendable, Equatable, Identifiable {
    public var id: String
    public var role: AudioAlignModelRole
    public var url: URL
    /// zip 的 sha256(小写十六进制)。
    public var sha256: String
    /// zip 的字节数:进度的分母、校验的第一道。
    public var archiveBytes: Int64
    /// 解开以后占的空间。
    public var installedBytes: Int64

    public init(id: String, role: AudioAlignModelRole, url: URL, sha256: String, archiveBytes: Int64, installedBytes: Int64) {
        self.id = id
        self.role = role
        self.url = url
        self.sha256 = sha256
        self.archiveBytes = archiveBytes
        self.installedBytes = installedBytes
    }
}

/// 一键下载的模型清单。`scripts/audio-align/package.py` 把装好的模型打成 zip(只带运行时要读的文件和许可证、署名),
/// 传到本仓库的 release `audio-align-models-v1`(tag 不以 v 开头:release.yml 只认 v*;不标 latest:更新源读的是
/// releases/latest)。哈希和大小写死在这里:下载回来的文件对不上就丢掉,不解压。换模型:重新打包、传到新的 tag,再改这里。
public enum AudioAlignModelCatalog {
    public static let releaseTag = "audio-align-models-v1"
    public static let baseURL = URL(string: "https://github.com/ding113/lyrimuse/releases/download/\(releaseTag)/")!

    /// 下载顺序:分离器在前(少了它哪种语言都用不了)。英语只给 large:评测里比 base 准(分段 95.7% 对 92.7%),
    /// 手动装了 base 的照样认(`AudioAlignModelStore.englishIDs`)。
    public static let all: [AudioAlignModelDownload] = [
        entry(AudioAlignModelStore.separatorID, .separator,
              sha256: "bd86546b8828891070d69a4db76645940e413e8c8b757d0a5b888cf06a0a83ba",
              archiveBytes: 31_046_572, installedBytes: 34_582_585),
        entry(AudioAlignModelStore.dolphinID, .chinese,
              sha256: "6be03d4448c5065f58a9db17700b3e26b579669ee76291545380ee757204664f",
              archiveBytes: 139_297_905, installedBytes: 152_700_116),
        entry("wav2vec2-large-960h-lv60-self", .english,
              sha256: "35cca6eb13274ff6663b16b40fa7e2109acacb693f44dba4152b931cb7c474f9",
              archiveBytes: 584_470_727, installedBytes: 631_294_793),
    ]

    private static func entry(_ id: String, _ role: AudioAlignModelRole, sha256: String, archiveBytes: Int64,
                              installedBytes: Int64) -> AudioAlignModelDownload {
        AudioAlignModelDownload(id: id, role: role, url: baseURL.appendingPathComponent("\(id).zip"), sha256: sha256,
                                archiveBytes: archiveBytes, installedBytes: installedBytes)
    }

    public static func entry(for role: AudioAlignModelRole) -> AudioAlignModelDownload? { all.first { $0.role == role } }

    /// 要用 `roles` 还得下哪些(按下载顺序,已经装了这个角色的不算)。要了哪种语言、分离器又缺着,分离器一起下。
    public static func needed(for roles: [AudioAlignModelRole], installed: (AudioAlignModelRole) -> Bool) -> [AudioAlignModelDownload] {
        var want = Set(roles)
        if want.contains(where: { $0 != .separator }) { want.insert(.separator) }
        return all.filter { want.contains($0.role) && !installed($0.role) }
    }

    /// 同上,按模型目录现读(读 metadata,别在主线程上用;设置页用服务已经读好的 `models`)。
    public static func needed(for roles: [AudioAlignModelRole], store: AudioAlignModelStore) -> [AudioAlignModelDownload] {
        needed(for: roles) { store.installedID(for: $0) != nil }
    }
}

/// 校验下载回来的 zip、解开、换进模型目录。不碰网络。
public enum AudioAlignModelInstaller {
    public enum InstallError: Error, Equatable, CustomStringConvertible {
        /// 大小或 sha256 跟清单对不上(下载坏了,或者不是那个文件)。
        case checksum
        case unpack(String)
        case badArchive(String)
        case move(String)

        public var description: String {
            switch self {
            case .checksum: return "checksum mismatch"
            case .unpack(let s): return "unpack failed: \(s)"
            case .badArchive(let s): return "archive does not hold the model: \(s)"
            case .move(let s): return "cannot move the model into place: \(s)"
            }
        }
    }

    public static func sha256(of file: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// 大小 → sha256 → 解到 `<root>/.install-<uuid>/` → metadata 的 id 对得上、默认变体在 → 换上去。
    /// 同 id 的旧目录先挪进暂存目录,换失败就挪回来;暂存目录最后整个删掉。`archive` 不删(调用方的文件)。
    public static func install(archive: URL, entry: AudioAlignModelDownload, store: AudioAlignModelStore) throws {
        let fm = FileManager.default
        let size = ((try? fm.attributesOfItem(atPath: archive.path))?[.size] as? NSNumber)?.int64Value
        guard size == entry.archiveBytes, try sha256(of: archive) == entry.sha256 else { throw InstallError.checksum }
        do {
            try fm.createDirectory(at: store.root, withIntermediateDirectories: true)
        } catch {
            throw InstallError.move(error.localizedDescription)
        }
        let staging = store.root.appendingPathComponent(".install-\(UUID().uuidString)", isDirectory: true)
        defer { FileIO.remove(staging) }
        try unzip(archive, into: staging)

        var unpacked = store
        unpacked.root = staging
        guard let meta = unpacked.metadata(entry.id) else { throw InstallError.badArchive("\(entry.id)/metadata.json") }
        guard meta.id == entry.id else { throw InstallError.badArchive("metadata id \(meta.id)") }
        guard unpacked.isInstalled(entry.id) else { throw InstallError.badArchive("default variant of \(entry.id)") }

        let target = store.directory(entry.id)
        let previous = staging.appendingPathComponent(".previous", isDirectory: true)
        let hadPrevious = fm.fileExists(atPath: target.path)
        do {
            if hadPrevious { try fm.moveItem(at: target, to: previous) }
            try fm.moveItem(at: unpacked.directory(entry.id), to: target)
        } catch {
            if hadPrevious, !fm.fileExists(atPath: target.path) { FileIO.move(previous, to: target) }
            throw InstallError.move(error.localizedDescription)
        }
        store.excludeFromBackup()
    }

    /// 上次装到一半留下的(退出、崩溃):`.install-*` 暂存目录、`.download-*.zip`。
    public static func sweep(store: AudioAlignModelStore) {
        guard let items = try? FileManager.default.contentsOfDirectory(at: store.root, includingPropertiesForKeys: nil) else { return }
        for url in items where url.lastPathComponent.hasPrefix(".install-") || url.lastPathComponent.hasPrefix(".download-") {
            FileIO.remove(url)
        }
    }

    /// `/usr/bin/ditto -x -k`:跟 package.py 打包用的是同一个工具。
    static func unzip(_ archive: URL, into dir: URL) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        process.arguments = ["-x", "-k", archive.path, dir.path]
        let errors = Pipe()
        process.standardError = errors
        process.standardOutput = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            throw InstallError.unpack(error.localizedDescription)
        }
        let message = String(decoding: PipeRead.toEnd(errors.fileHandleForReading), as: UTF8.self)
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw InstallError.unpack(message.trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }
}

/// 一个一个地下载、校验、安装清单里的模型。只在主线程用;URLSession 的回调也在主线程,校验和解压在后台队列。
/// 断线带着 resumeData 续传,续不上(GitHub 给的签名链接过期)就从头再下,最多试 4 次。
public final class AudioAlignModelDownloader: NSObject, ObservableObject, URLSessionDownloadDelegate {
    public enum State: Equatable {
        case queued
        case downloading(received: Int64, total: Int64)
        case installing
        case failed(Failure)
    }

    public enum Failure: Equatable {
        /// 下载回来的文件跟清单对不上,已丢弃。
        case checksum
        /// 网络或服务器(系统给的说明,或者 HTTP 状态码)。
        case network(String)
        /// 解压或挪进模型目录失败。
        case install(String)
    }

    /// 没有条目 = 没在下(装好了,或者还没点)。
    @Published public private(set) var states: [String: State] = [:]
    /// 这次运行里装好的 id。调用方重读模型目录是异步的,这期间界面按它先把那一行收起来。
    @Published public private(set) var installedIDs: Set<String> = []
    /// 装好一个就回调一次(主线程),调用方重读模型目录。
    public var onInstalled: ((AudioAlignModelDownload) -> Void)?

    public let store: AudioAlignModelStore
    private var queue: [AudioAlignModelDownload] = []
    private var current: AudioAlignModelDownload?
    private var task: URLSessionDownloadTask?
    private var attempts = 0
    private var lastProgress = Date.distantPast
    private lazy var session: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 60
        config.waitsForConnectivity = false
        return URLSession(configuration: config, delegate: self, delegateQueue: .main)
    }()
    private let installQueue = DispatchQueue(label: "audio-align.model-install", qos: .utility)
    static let maxAttempts = 4
    static let logger = Logger(subsystem: LyrimuseIdentity.logSubsystem, category: "audio-align")

    public init(store: AudioAlignModelStore = AudioAlignModelStore()) {
        self.store = store
        super.init()
        AudioAlignModelInstaller.sweep(store: store)
    }

    public var isBusy: Bool { current != nil }

    /// 排上要下的(已经在排或在下的跳过),没在下就开始。
    public func download(_ entries: [AudioAlignModelDownload]) {
        for entry in entries where entry.id != current?.id && !queue.contains(where: { $0.id == entry.id }) {
            queue.append(entry)
            states[entry.id] = .queued
        }
        startNext()
    }

    /// 停掉正在下的,清掉排着的。已经下完、正在校验安装的那一个让它装完(几秒);已经装好的不动。
    public func cancelAll() {
        for item in queue { states[item.id] = nil }
        queue.removeAll()
        guard let entry = current, states[entry.id] != .installing else { return }
        let running = task
        task = nil
        current = nil
        states[entry.id] = nil
        running?.cancel()
    }

    private func startNext() {
        guard current == nil, !queue.isEmpty else { return }
        let entry = queue.removeFirst()
        current = entry
        attempts = 0
        start(entry, resumeData: nil)
    }

    private func start(_ entry: AudioAlignModelDownload, resumeData: Data?) {
        attempts += 1
        states[entry.id] = .downloading(received: 0, total: entry.archiveBytes)
        let next = resumeData.map { session.downloadTask(withResumeData: $0) } ?? session.downloadTask(with: entry.url)
        task = next
        Self.logger.notice("audio-align: downloading \(entry.id, privacy: .public) (attempt \(self.attempts), resume \(resumeData != nil))")
        next.resume()
    }

    private func finish(_ entry: AudioAlignModelDownload, _ state: State?) {
        guard current?.id == entry.id else { return }
        task = nil
        current = nil
        states[entry.id] = state
        if state == nil {
            installedIDs.insert(entry.id)
            onInstalled?(entry)
        }
        if case .some(.failed) = state {
            // 一个失败就不往下接:多半是网络问题,接着下别的也是白等。
            for item in queue { states[item.id] = nil }
            queue.removeAll()
        }
        startNext()
    }

    // MARK: URLSessionDownloadDelegate(delegateQueue 是 main)

    public func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                           totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard downloadTask === task, let entry = current else { return }
        let now = Date()
        guard now.timeIntervalSince(lastProgress) >= 0.25 else { return }
        lastProgress = now
        let total = totalBytesExpectedToWrite > 0 ? totalBytesExpectedToWrite : entry.archiveBytes
        states[entry.id] = .downloading(received: totalBytesWritten, total: total)
    }

    public func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard downloadTask === task, let entry = current else { return }
        // 只查 HTTP 的状态码;file:// 这类没有状态码的照样往下走(selftest 用它)。
        let status = (downloadTask.response as? HTTPURLResponse)?.statusCode ?? 200
        guard (200..<300).contains(status) else {
            // 续传时 GitHub 给的签名链接可能已经过期(4xx):这次不带 resumeData,下一次从头下。
            task = nil
            retryOrFail(entry, failure: .network("HTTP \(status)"), resumeData: nil)
            return
        }
        // 系统的临时文件回调一返回就删,先挪到模型目录旁边(同一个卷,后面解压、换目录都不跨卷)。
        let saved = store.root.appendingPathComponent(".download-\(entry.id)-\(UUID().uuidString).zip")
        do {
            try FileManager.default.createDirectory(at: store.root, withIntermediateDirectories: true)
            try FileManager.default.moveItem(at: location, to: saved)
        } catch {
            task = nil
            finish(entry, .failed(.install(error.localizedDescription)))
            return
        }
        task = nil
        states[entry.id] = .installing
        let store = self.store
        installQueue.async { [weak self] in
            let result = Result { try AudioAlignModelInstaller.install(archive: saved, entry: entry, store: store) }
            FileIO.remove(saved)
            DispatchQueue.main.async {
                guard let self else { return }
                switch result {
                case .success:
                    Self.logger.notice("audio-align: installed \(entry.id, privacy: .public)")
                    self.finish(entry, nil)
                case .failure(let error as AudioAlignModelInstaller.InstallError) where error == .checksum:
                    Self.logger.error("audio-align: \(entry.id, privacy: .public) checksum mismatch, discarded")
                    self.finish(entry, .failed(.checksum))
                case .failure(let error):
                    Self.logger.error("audio-align: installing \(entry.id, privacy: .public) failed: \(String(describing: error), privacy: .public)")
                    self.finish(entry, .failed(.install(String(describing: error))))
                }
            }
        }
    }

    public func urlSession(_ session: URLSession, task finished: URLSessionTask, didCompleteWithError error: Error?) {
        guard finished === task, let entry = current, let error else { return }
        task = nil
        let nsError = error as NSError
        if nsError.domain == NSURLErrorDomain, nsError.code == NSURLErrorCancelled { return }
        let resumeData = nsError.userInfo[NSURLSessionDownloadTaskResumeData] as? Data
        retryOrFail(entry, failure: .network(error.localizedDescription), resumeData: resumeData)
    }

    private func retryOrFail(_ entry: AudioAlignModelDownload, failure: Failure, resumeData: Data?) {
        guard attempts < Self.maxAttempts else {
            Self.logger.error("audio-align: downloading \(entry.id, privacy: .public) failed: \(String(describing: failure), privacy: .public)")
            finish(entry, .failed(failure))
            return
        }
        let delay = Double(attempts) * 2
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, self.current?.id == entry.id, self.task == nil else { return }
            self.start(entry, resumeData: resumeData)
        }
    }
}
