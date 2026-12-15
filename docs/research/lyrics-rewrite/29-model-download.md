# 对齐模型一键下载

> 用户反馈(2026-12-15):「对齐模型随 app 附带或者允许应用内一键在线下载和安装会好一点。」
>
> 改了 App(Swift)、`scripts/audio-align`、`THIRD_PARTY_LICENSES`;引擎没动。

## 0. 结论

- **选了在线下载,不随 App 附带。** 运行时要的文件:人声分离 34 MB、Dolphin 153 MB、wav2vec2-large 631 MB(都是 float16 默认变体,
  压缩以后 31 / 139 / 584 MB;FP16 权重压不了多少)。全塞进去,dmg 从 24 MB 变成七八百 MB,每次更新都要再下一遍;只装中文歌的人
  也得背上英语那 600 MB。下载的话按需取,只下一次。
- **模型放在本仓库的 release `audio-align-models-v1`。** tag 不以 v 开头(`release.yml` 遇到 v* 会构建 App),不标 latest(App 的更新源
  读 `releases/latest`,README 的版本徽章也是)。三个许可都允许再分发:MDX Voc_FT 是 MIT、要求署名 UVR(`THIRD_PARTY_LICENSES` 第 9 条),
  Dolphin、wav2vec2 是 Apache-2.0;每个包里带着 `LICENSE` 和写明来源、改动的 `ATTRIBUTION.md`。
- **清单写死在 App 里**(`AudioAlignModelCatalog`):地址、大小、sha256。下载回来先比大小、再算 sha256,对不上就丢掉、不解压。
- **设置页**:「对齐模型」下面列出还没装的模型,每个一行(大小、状态、进度条、下载 / 取消 / 重试);缺两个以上时「对齐模型」那一行多一个
  「全部下载(大小)」。下哪种语言、人声分离又缺着,人声分离一起排上、先下。装好一个就重读模型目录,开关开着、授权给了就直接生效。
- 英语只给 large:评测里分段协议 95.7% 对 base 的 92.7%,实时窗口 80% 对 70%(`audio-align/eval-results.md`)。手动装了 base 的照样认,
  不会再让你下 large。

## 1. 打包(`scripts/audio-align/package.py`)

- 从装好的模型目录取 `metadata.json`、`LICENSE`、`ATTRIBUTION.md`、默认变体的 `.mlpackage`、`frontend/`(MDX 的 STFT 窗,Dolphin 的
  窗和梅尔滤波器)、`ctc.tokenizer_file` 指的分词表(Dolphin 的 `tokenizer.json`)。测试向量(MDX 那份 14 MB)和 int8 变体不打进去:
  运行时不读(int8 在 GPU 上慢得多,`AudioAlignModelStore` 只加载默认变体)。
- 打包前核对 `.mlpackage` 的 `sha256_tree` 跟 metadata 一致;`ditto -c -k --norsrc --noextattr --noqtn --noacl --keepParent`,包里只有普通文件,
  解开是 `<id>/`。
- metadata 原样不动(里面还列着 int8 变体;`isInstalled` 只看默认变体,`--audio-align check` 会报测试向量缺,那是开发用的)。

## 2. 安装(`AudioAlignModelInstaller`)

1. 大小 → sha256(CryptoKit,1 MB 一块流式算,600 MB 约两秒,在 utility 队列上)。
2. 解到 `<模型目录>/.install-<uuid>/`(`/usr/bin/ditto -x -k`,跟打包同一个工具;同一个卷,后面换目录不跨卷)。
3. 解出来的 `metadata.json` 能解码、`id` 跟清单一样、默认变体在,才算这个包对。
4. 同 id 的旧目录先挪进暂存目录,新目录挪进去;挪失败就把旧的挪回来。暂存目录最后整个删掉,下载的 zip 也删。
5. 退出、崩溃留下的 `.install-*`、`.download-*` 在下载器建起来时清掉。

## 3. 下载(`AudioAlignModelDownloader`)

- URLSession 下载任务,回调在主线程;一次下一个,排着的按清单顺序。
- 断线:带着 resumeData 续传。GitHub 的下载地址会跳到有时效的签名链接,续传时链接过期会拿到 4xx,这时下一次从头下。最多试 4 次,
  间隔 2、4、6 秒。
- 一个失败就不接着下后面排着的(多半是网络问题);设置页那一行显示原因和「重试」。
- 取消:停掉正在下的、清掉排着的;已经下完、正在校验安装的那一个让它装完(几秒)。
- CLI:`Cantilena --audio-align install [all | separator | zh | en] [--models <目录>]`,跟设置页同一条路。

## 4. 测试

- selftest 组 `audio-align-models`(38 条):清单格式(三个角色、id、sha256、地址在这个 release 下)、缺哪些(分离器一起排、手动装的 base
  算英语装好了)、安装(sha256 / 大小不对拒收且不留目录、装好后 `isInstalled`、同 id 换新、metadata id 不对不装、暂存目录收干净)、
  残留清理、下载器整条路(file:// 地址:按顺序装两个、重复排的只下一次、校验失败丢弃且不接着下、取消)。
- 真实下载:见 §5。

## 5. 实测(2026-12-15)

- 三个包传上去以后,GitHub 给的 digest 跟清单里的 sha256 逐个一致;`releases/latest` 还是 App 的 `cantilena-v1.15.0`,没触发 Actions。
- `--audio-align install all --models <临时目录>`:从 GitHub 下完、校验、装好三个共 143 秒(755 MB,本机网络)。装出来的 15 个文件 /
  目录跟本机原来装的逐个比 `sha256_tree`,全部一致;模型目录里没有留下 `.install-*`、`.download-*`。再跑一遍:nothing to install。
- 完整 selftest:75 组、23,117 条断言。第一遍有两条源码守卫没过(安装器里裸 `try?` 搬 / 删文件、读管道用了 `readDataToEndOfFile`),
  换成 `FileIO`、`PipeRead` 以后那三组重跑全过。
- 没在界面上点过:本机的模型都装着,设置页不会出现下载那几行。
