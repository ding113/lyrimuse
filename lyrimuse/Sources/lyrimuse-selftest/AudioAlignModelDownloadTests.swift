import Foundation
import LyrimuseCore

// 对齐模型一键下载(LyrimuseCore/AudioAlign/AlignModelDownload.swift):清单、缺哪些、校验安装、残留清理,
// 以及下载器整条路(file:// 地址,不走网络)。模型都是现做的假目录(一个 metadata.json 加一个空 .mlpackage),不碰真模型目录。

@MainActor
func runAudioAlignModelDownloadTests() {
    let fm = FileManager.default
    let tmp = fm.temporaryDirectory.appendingPathComponent("audio-align-models-\(UUID().uuidString)", isDirectory: true)
    defer { try? fm.removeItem(at: tmp) }

    func store(_ name: String) -> AudioAlignModelStore {
        AudioAlignModelStore(root: tmp.appendingPathComponent(name, isDirectory: true),
                             cacheRoot: tmp.appendingPathComponent("\(name)-cache", isDirectory: true))
    }

    /// `<parent>/<id>/`:metadata.json(id 可以故意写错)+ 默认变体 `<id>.mlpackage/Manifest.json` + 一个附带文件。
    @discardableResult
    func makeModel(_ id: String, in parent: URL, metadataID: String? = nil, marker: String = "v1") -> URL {
        let dir = parent.appendingPathComponent(id, isDirectory: true)
        try? fm.createDirectory(at: dir.appendingPathComponent("\(id).mlpackage"), withIntermediateDirectories: true)
        let meta = """
        {"schema_version": 1, "id": "\(metadataID ?? id)", "kind": "ctc", "languages": ["zh"],
         "variants": [{"name": "fp16", "file": "\(id).mlpackage", "default": true}], "inputs": [], "outputs": []}
        """
        try? Data(meta.utf8).write(to: dir.appendingPathComponent("metadata.json"))
        try? Data("{}".utf8).write(to: dir.appendingPathComponent("\(id).mlpackage/Manifest.json"))
        try? Data(marker.utf8).write(to: dir.appendingPathComponent("LICENSE"))
        return dir
    }

    /// 跟 package.py 一样用 ditto 打 zip,返回清单条目(哈希、大小现算)。
    func makeArchive(_ id: String, metadataID: String? = nil, marker: String = "v1") -> (URL, AudioAlignModelDownload) {
        let src = tmp.appendingPathComponent("src-\(UUID().uuidString)", isDirectory: true)
        let dir = makeModel(id, in: src, metadataID: metadataID, marker: marker)
        let zip = tmp.appendingPathComponent("\(id)-\(UUID().uuidString).zip")
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        p.arguments = ["-c", "-k", "--norsrc", "--noextattr", "--keepParent", dir.path, zip.path]
        try? p.run()
        p.waitUntilExit()
        let size = ((try? fm.attributesOfItem(atPath: zip.path))?[.size] as? NSNumber)?.int64Value ?? 0
        let sha = (try? AudioAlignModelInstaller.sha256(of: zip)) ?? ""
        return (zip, AudioAlignModelDownload(id: id, role: .chinese, url: zip, sha256: sha, archiveBytes: size, installedBytes: size))
    }

    func installError(_ archive: URL, _ entry: AudioAlignModelDownload, _ s: AudioAlignModelStore) -> AudioAlignModelInstaller.InstallError? {
        do {
            try AudioAlignModelInstaller.install(archive: archive, entry: entry, store: s)
            return nil
        } catch let error as AudioAlignModelInstaller.InstallError {
            return error
        } catch {
            return .move("\(error)")
        }
    }

    func leftovers(_ s: AudioAlignModelStore) -> [String] {
        ((try? fm.contentsOfDirectory(atPath: s.root.path)) ?? []).filter { $0.hasPrefix(".") }.sorted()
    }

    // ---- 清单 ----
    do {
        let all = AudioAlignModelCatalog.all
        expectEqual(all.map(\.role), [.separator, .chinese, .english], "对齐模型下载: 清单三个角色各一个,分离器排最前")
        expectEqual(all.map(\.id), [AudioAlignModelStore.separatorID, AudioAlignModelStore.dolphinID, AudioAlignModelStore.englishIDs[0]],
                    "对齐模型下载: 清单的 id 就是模型目录认的 id(英语是优先的 large)")
        let hex = Set("0123456789abcdef")
        expectEqual(all.allSatisfy { $0.sha256.count == 64 && $0.sha256.allSatisfy(hex.contains) }, true,
                    "对齐模型下载: 每条都有 64 位小写十六进制 sha256")
        expectEqual(all.allSatisfy { $0.url.scheme == "https" && $0.url.host == "github.com"
            && $0.url.path == "/ding113/lyrimuse/releases/download/\(AudioAlignModelCatalog.releaseTag)/\($0.id).zip" }, true,
                    "对齐模型下载: 地址是本仓库那个 release 下的 <id>.zip")
        expectEqual(AudioAlignModelCatalog.releaseTag.hasPrefix("v"), false, "对齐模型下载: release tag 不以 v 开头(release.yml 只认 v*)")
        expectEqual(all.allSatisfy { $0.archiveBytes > 0 && $0.installedBytes >= $0.archiveBytes }, true,
                    "对齐模型下载: 压缩包大小、解开后大小都填了")
    }

    // ---- 缺哪些 ----
    do {
        let s = store("needed")
        func ids(_ roles: [AudioAlignModelRole]) -> [String] { AudioAlignModelCatalog.needed(for: roles, store: s).map(\.id) }
        let sep = AudioAlignModelStore.separatorID, zh = AudioAlignModelStore.dolphinID, en = AudioAlignModelStore.englishIDs[0]
        expectEqual(ids([.chinese]), [sep, zh], "对齐模型下载: 只要中文、分离器缺着 → 分离器一起下,排前面")
        expectEqual(ids([.english, .chinese]), [sep, zh, en], "对齐模型下载: 按清单顺序下,跟点的顺序无关")
        expectEqual(ids([.separator]), [sep], "对齐模型下载: 只要分离器 → 只下分离器")
        makeModel(sep, in: s.root)
        expectEqual(ids([.chinese]), [zh], "对齐模型下载: 分离器装了 → 只下中文")
        makeModel(AudioAlignModelStore.englishIDs[1], in: s.root)
        expectEqual(ids(AudioAlignModelRole.allCases), [zh], "对齐模型下载: 手动装了英语 base → 英语算装好了,不再下 large")
    }

    // ---- 校验、安装 ----
    do {
        let s = store("install")
        let (zip, entry) = makeArchive("test-model")
        var bad = entry
        bad.sha256 = String(repeating: "0", count: 64)
        expectEqual(installError(zip, bad, s), .checksum, "对齐模型安装: sha256 对不上 → 拒收")
        var short = entry
        short.archiveBytes += 1
        expectEqual(installError(zip, short, s), .checksum, "对齐模型安装: 大小对不上 → 拒收(不算哈希)")
        expectEqual(fm.fileExists(atPath: s.directory("test-model").path), false, "对齐模型安装: 拒收时模型目录里什么都没多")

        expectEqual(installError(zip, entry, s), nil, "对齐模型安装: 对得上 → 装好")
        expectEqual(s.isInstalled("test-model"), true, "对齐模型安装: 装好以后模型目录认它(metadata + 默认变体)")
        expectEqual(leftovers(s), [], "对齐模型安装: 暂存目录收干净了")
        expectEqual(fm.fileExists(atPath: zip.path), true, "对齐模型安装: 压缩包是调用方的,不删")

        try? Data("stale".utf8).write(to: s.directory("test-model").appendingPathComponent("stale.txt"))
        let (zip2, entry2) = makeArchive("test-model", marker: "v2")
        expectEqual(installError(zip2, entry2, s), nil, "对齐模型安装: 同一个 id 再装一遍 → 换掉旧的")
        expectEqual(fm.fileExists(atPath: s.directory("test-model").appendingPathComponent("stale.txt").path), false,
                    "对齐模型安装: 换上去的是整个新目录,旧目录里多出来的文件不留")
        expectEqual(try? String(contentsOf: s.directory("test-model").appendingPathComponent("LICENSE"), encoding: .utf8), "v2",
                    "对齐模型安装: 换上去的是新版本")

        let (zip3, entry3) = makeArchive("other-model", metadataID: "something-else")
        expectEqual(installError(zip3, entry3, s), .badArchive("metadata id something-else"),
                    "对齐模型安装: 压缩包里的 metadata id 跟清单不一样 → 不装")
        expectEqual(fm.fileExists(atPath: s.directory("other-model").path), false, "对齐模型安装: 不装时不留目录")
        expectEqual(leftovers(s), [], "对齐模型安装: 失败了暂存目录也收干净")
    }

    // ---- 残留清理 ----
    do {
        let s = store("sweep")
        makeModel("kept", in: s.root)
        try? fm.createDirectory(at: s.root.appendingPathComponent(".install-old/x"), withIntermediateDirectories: true)
        try? Data().write(to: s.root.appendingPathComponent(".download-kept-1.zip"))
        AudioAlignModelInstaller.sweep(store: s)
        expectEqual(leftovers(s), [], "对齐模型安装: 上次装到一半留下的 .install-*、.download-* 清掉")
        expectEqual(s.isInstalled("kept"), true, "对齐模型安装: 清残留不碰装好的模型")
    }

    // ---- 下载器整条路(file://) ----
    do {
        let s = store("downloader")
        let (_, a) = makeArchive("model-a")
        let (_, b) = makeArchive("model-b")
        let downloader = AudioAlignModelDownloader(store: s)
        var installed: [String] = []
        downloader.onInstalled = { installed.append($0.id) }
        downloader.download([a, b, a])
        expectEqual(downloader.states["model-b"], .queued, "对齐模型下载器: 第二个排着(一次下一个)")
        let deadline = Date().addingTimeInterval(20)
        while downloader.isBusy, Date() < deadline { _ = RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.01)) }
        expectEqual(installed, ["model-a", "model-b"], "对齐模型下载器: 按顺序下完、装好,重复排的只下一次")
        expectEqual(downloader.states.isEmpty, true, "对齐模型下载器: 装好的不留状态")
        expectEqual(s.isInstalled("model-a") && s.isInstalled("model-b"), true, "对齐模型下载器: 两个都装进模型目录")
        expectEqual(leftovers(s), [], "对齐模型下载器: 下载的临时 zip 和暂存目录都删了")

        var broken = a
        broken.id = "model-c"
        broken.sha256 = String(repeating: "0", count: 64)
        downloader.download([broken, b])
        let end = Date().addingTimeInterval(20)
        while downloader.isBusy, Date() < end { _ = RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.01)) }
        expectEqual(downloader.states["model-c"], .failed(.checksum), "对齐模型下载器: 下回来的跟清单对不上 → 失败(校验),丢掉")
        expectEqual(downloader.states["model-b"], nil, "对齐模型下载器: 一个失败,后面排着的不接着下")
        expectEqual(fm.fileExists(atPath: s.directory("model-c").path), false, "对齐模型下载器: 校验失败不装")
        expectEqual(leftovers(s), [], "对齐模型下载器: 校验失败也删掉下载的文件")

        downloader.download([b])
        downloader.cancelAll()
        expectEqual(downloader.isBusy, false, "对齐模型下载器: 取消 → 不在下")
        expectEqual(downloader.states["model-b"], nil, "对齐模型下载器: 取消的那个不留状态")
        expectEqual(downloader.states["model-c"], .failed(.checksum), "对齐模型下载器: 取消不清掉别的失败提示")
    }
}
