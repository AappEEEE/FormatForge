# FormatForge · 格式转换

[![Build unsigned IPA](https://github.com/AappEEEE/FormatForge/actions/workflows/build-ipa.yml/badge.svg)](https://github.com/AappEEEE/FormatForge/actions/workflows/build-ipa.yml)

iOS 端的视频 / 音频 / 图片 / 实况照片转换工厂：界面纯 SwiftUI，主引擎走 AVFoundation 硬件编解码，FFmpeg 与 LAME 作为格式补充（二进制编进包内，运行时**零网络请求**，文件不出设备）。

仓库自带 GitHub Actions 流水线：**Public 仓库、不要证书、不要 Apple 开发者账号**，push 即产出可自签安装的未签名 `.ipa`（约 10 MB，含 arm64 原生代码与 xcframework）。

> **直接下载**：[Releases · latest](https://github.com/AappEEEE/FormatForge/releases/latest) → `FormatForge-unsigned.ipa`（main 每次构建成功都会自动覆盖更新这个 release）。
>
> 也可以在 [Actions](https://github.com/AappEEEE/FormatForge/actions/workflows/build-ipa.yml) → 某次绿色运行 → Artifacts 里取同一份包（保留 90 天）。

---

## 先说调研：GitHub 上有没有能直接拿来用的成品？

有库，没有能直接 fork 出 App 的成品。2026-12 的实测结果：

| 项目 | ★ | 协议 | 状态 | 能不能直接用 |
| --- | --- | --- | --- | --- |
| [kingslay/KSPlayer](https://github.com/kingslay/KSPlayer) | 1.7k | LGPL | 活跃 | 播放器内核（FFmpeg + AVPlayer），不含转换 UI |
| [NextLevel/NextLevelSessionExporter](https://github.com/NextLevel/NextLevelSessionExporter) | 280 | MIT | 活跃 | 只是 AVFoundation 导出的封装，能力比 `AVAssetExportSession` 多一点点 |
| [starkdmi/MediaToolSwift](https://github.com/starkdmi/MediaToolSwift) | 149 | MPL-2.0 | 活跃 | 最接近需求的库：无损裁剪/旋转、H.264/HEVC/ProRes 转码、AAC/FLAC/ALAC/PCM 音频，**但不支持 MP3 输出** |
| [arthenica/ffmpeg-kit-next](https://github.com/arthenica/ffmpeg-kit-next) | 218 | LGPL-3.0 | 活跃 | 全格式，但**官方不发布预编译包**，必须 Nix/MSYS2 本地构建，CI 里拉不到 |
| [nnathan/Gauss](https://github.com/nnathan/Gauss) | 6 | GPL-3.0 | 活跃 | iOS 16+ 的压缩/裁剪 App，只做体积压缩，格式矩阵很窄 |
| [aalemoro/Verto](https://github.com/aalemoro/Verto) | 6 | MIT | 活跃 | SwiftUI 零依赖，图片/视频/音频/PDF 转换，工程规模小、音频只到 m4a |
| [kewlbear/FFmpeg-iOS](https://github.com/kewlbear/FFmpeg-iOS) | 312 | LGPL | 2023 停更 | 老 FFmpeg 交叉编译脚本，接进来成本高 |
| arthenica/ffmpeg-kit | — | LGPL | 已归档 | 原版，已停止维护 |

**结论**：想要"一次 `git push` 就出 ipa"，最稳的是不引 SPM 重依赖。FFmpeg 系会在 CI 里卡在构建预编译包上；MediaToolSwift 会把编译目标抬到 iOS 15+ 并带入 MPL 约束，而且它也不解决你真正遇到的那个问题——容器。所以这个项目自己写了 `ContainerDoctor`，把"文件看着是 mp4 但 iOS 打不开"这一类问题就地解决，其余走 AVFoundation 原生能力。

## 你遇到的那个问题：容器不对，不是编码不对

iOS 上打不开的「mp4/mov」，绝大多数是下面几种，**一个字节的码流都不用改，重写容器头就能修**：

| 症状 | 真实原因 | 处理 |
| --- | --- | --- |
| 时长显示 0:00 / 进度条拖不动 | `moov` 在文件末尾（未做 faststart） | 原样封装时加 `shouldOptimizeForNetworkUse`，`moov` 前移 |
| 完全无法预览 | 分片 MP4（`moof`/`mvex`），QuickTime 系不认 | 重封装为普通 MP4 |
| 有画面没声音，或直接黑屏 | HEVC 被标成 `hev1`（参数集内嵌），Apple 只认 `hvc1` | 重封装时按 `hvc1` 写 sample entry |
| 播放器秒退 | 视频编码是 AV1 / VP9、音频是 Opus 塞在 mp4 里 | 只能转码，App 会直接告诉你 |

`ContainerDoctor` 会手写扫描顶层 box、`ftyp` 品牌、`moov→trak→mdia→minf→stbl→stsd` 取 sample entry fourcc，给出「容器正常 / 可无损修复 / 需要转码」三态结论，并在可修复时给一个 **「切到原样封装」** 按钮——走 `AVAssetExportPresetPassthrough`，秒级完成，画质零损失。

## 三套引擎，按任务自动选

| 引擎 | 负责 | 特点 |
| --- | --- | --- |
| 原生 AVFoundation | MP4 / MOV / M4V、M4A / WAV / AIFF / CAF、GIF ↔ 视频、原样封装 | VideoToolbox 硬件编解码，最快；装不下 MKV / WEBM / AVI / FLV / TS |
| FFmpeg（FFmpegKit） | MKV / WEBM / AVI / TS / FLV 容器、FLAC / ALAC / OGG / Opus / WMA / AC-3 | 全格式兜底；能流拷贝就绝不重编码 |
| LAME | MP3 输出 | 系统没有 MP3 编码器，由 LAME 编，32–320 kbps |

路由规则（`Sources/App/Engine/EngineRouter.swift`）：

1. `原样封装` → 能直通就直通，秒级完成，画质零损失。
2. 容器原生写不出来、但源文件系统能播 → **先硬件转码到 MP4，再由 FFmpeg 换容器**，速度接近纯原生。
3. 源文件系统解不开（MKV 里的 HEVC、AVI 里的老编码）→ FFmpeg 直接解码，必要时软编。
4. 目标容器不吃 H.264（AVI / WebM）→ 先试直通，失败自动重编码。

设置里可以切「自动 / 原生优先 / FFmpeg 优先」；转换面板顶部会实时显示这次任务走哪个引擎、可能踩什么坑，不可行时按钮直接变灰并说明原因。

## 主打能力：实况照片（Live Photo）

大多数号称「视频转实况照片」的工具只能把文件塞进相册，**设成锁屏壁纸就露馅**：画面会先静止、再跳一下、然后才动。原因是实况照片不是「一张图 + 一段视频」这么简单，它有两份元数据必须严丝合缝地对齐。

本项目把这几个坑逐个填了：

| 坑 | 后果 | 这里的做法 |
| --- | --- | --- |
| 静帧不是播放首帧 | 设壁纸解锁时，画面从静帧位置突然跳到首帧 | 壁纸模式强制静帧落在剪辑段第 0 帧，并把它作为短片起播点 |
| still-image-time 写的是"想要"的时间 | 系统按这个时间去定位，偏几帧就跳 | 用 AVAssetImageGenerator 精确解码（equestedTimeTolerance 归零），拿**真实 PTS** 写进关键帧轨 |
| 标识符只写在 asset 级 | 相册不认，长按不动 | 同时写 asset 级与视频轨级 com.apple.quicktime.content.identifier，并在导出后回读校验 |
| 静帧只写 EXIF UserComment | 部分系统版本读不到，配对失败 | 优先写 IPTC Extension ContentIdentifier，MakerApple / EXIF 作为兜底 |
| 横屏视频直接当壁纸 | 锁屏被裁掉或留黑边 | 壁纸模式按机型屏幕分辨率（16 Pro Max / 16 Pro / 15·16 / Plus）输出竖屏满屏，可选铺满裁切或完整留边 |
| 关键帧太稀疏 | 锁屏滑动时定位漂、播放不跟手 | 壁纸模式走重编码，而不是流拷贝，保证首帧是关键帧且间隔可控 |
| 没有关键帧轨 | 系统不知道"哪一帧是静帧" | 用 CMMetadataFormatDescriptionCreateWithMetadataSpecifications 建 mebx 轨，写入单条 mdta/com.apple.quicktime.still-image-time |

反向（实况照片 → 普通视频）同样是精确处理：剥掉关键帧轨与标识符，按目标容器流拷贝或重编码，导出的文件在任何播放器里都不会被误认成半张实况照片。

**壁纸预设**：面板里选「壁纸尺寸」（iPhone 16 Pro Max / 16 Pro / 15·16 / Plus），输出会按目标机型屏幕像素（1320×2868 / 1206×2622 / 1179×2556 / 1290×2796）重编码成竖屏满屏，静帧自动锚定首帧；可选「铺满裁切」或「完整留边」。壁纸模式故意不用流拷贝，就是为了让首帧成为关键帧。

**从相册取实况照片**：素材页「导入实况照片」直接读 PHAssetResource（still + pairedVideo），配对资源原样导出到素材目录，进来就能转成普通视频或重新做壁纸。
**用法**：素材库里选一段视频 → 输出类型选「实况照片」→ 时长 3 秒、静帧位置留 0 秒 → 转换完成自动成对写入相册 → 设置 → 墙纸 → 选这张照片 → 锁屏长按就有动效。
## 格式矩阵

- **视频输出**：`mp4 mov m4v mkv webm avi ts flv`
- **音频输出**：`m4a mp3 wav aiff caf flac alac ogg opus ac3 wma`
- **图片输出**：`jpeg png heic heif tiff bmp webp avif`（能不能出 WebP / AVIF 取决于系统 ImageIO，不支持时那两档会自动隐藏）
- **动图输出**：`gif`（视频 → GIF）或 `mp4`（GIF → 视频）
- **实况照片**：视频 → 实况照片（1–5 秒，静帧格式 HEIC / JPEG），实况照片 → 普通视频
- **画质预设**：原样封装 / 源分辨率 / 1080p / 720p / 540p / 480p / 360p
- **输入**：不限。系统解不开的交给 FFmpeg 解；导入时探测不到时长也会明确提示，不会塞一个空任务进去。

## 功能

| 能力 | 说明 |
| --- | --- |
| 无损封装 | `原样封装` 预设：只重写容器与编码标记，不重编码；可选去音轨、可裁剪 |
| 视频转视频 | 8 种容器 × 7 档画质，可选去音轨、精确裁剪 |
| 视频转音频 | 11 种音频格式，码率 / 采样率 / 声道可调（MP3 走 LAME，其余走原生或 FFmpeg） |
| 音频转音频 | 全格式互转，包括 FLAC / ALAC / OGG / Opus |
| GIF ↔ 视频 | 视频转 GIF（帧率/宽度/片段可调）；GIF 转 MP4 |
| 图片转图片 | 8 种格式互转，质量滑杆、长边缩放（原尺寸/4096/2048/1024）、保留透明、保留 EXIF/GPS；解码期就按 EXIF 方向摆正，不会出现躺着的大头照 |
| 批量队列 | 串行执行、实时进度、单任务取消/重试/删除、后台保活、状态持久化 |
| 素材库 | 文件/相册导入、缩略图缓存、重命名、删除，结果一键存相册或分享 |
| 容器体检 | 导入视频后自动分析容器结构，解释"为什么 iOS 打不开"，能无损修复就一键切过去 |
| **实况照片** | 视频 → 实况照片（精确到帧的静帧对齐、双轨标识符、still-image-time 关键帧轨），实况照片 → 普通视频；壁纸预设按 iPhone 屏幕分辨率输出竖屏满屏 |

## 用 GitHub Actions 出 ipa

1. 把本仓库推到你自己的 **Public** 仓库（或先 Fork）。
2. **Actions** → `Build unsigned IPA` → **Run workflow**；push 到 `main` 会自动触发。
3. 等 `macos-26` runner 跑完（首次约 6–10 分钟：要 `brew install xcodegen`，还要拉 60 MB 的 FFmpeg 二进制）。
4. 产物两个出口，内容一样：
   - **Releases**：`main` 每构建成功一次就**单开一个 release**，标题 `格式转换 build #<构建号>`、tag `build-<构建号>`，页面里带提交 SHA、工具链版本、包大小与 SHA-256；
   - **Artifacts**：本次运行页面底部 `FormatForge-unsigned-ipa`（保留 90 天）。

   ipa 文件名**永远叫 `FormatForge-unsigned.ipa`**，版本只体现在 release 标题与 tag 上，自签脚本不用改路径。

发正式版：`git tag v1.0.0 && git push origin v1.0.0` → 会额外生成一个以该 tag 命名、带自动更新说明的 Release，同时把 ipa 挂上去。

流水线：`xcodegen generate` → `xcodebuild -sdk iphoneos CODE_SIGNING_ALLOWED=NO` → 取 `Release-iphoneos/FormatForge.app` 装进 `Payload/` → `zip` 成 ipa。**不签名，也不需要账号**。

如果 FFmpeg / LAME 的二进制在这台 runner 上拉不下来（网络或链接问题），流水线会**自动把 `project.minimal.yml` 覆盖成 `project.yml` 再编一次**——这时出的是精简包：MP4/MOV/M4V + M4A/WAV/AIFF/CAF + GIF↔视频全可用，其余格式在界面上显示为"引擎不可用"。日志里会有一条 `::warning::完整工程构建失败` 提醒。

runner 会优先挑 `/Applications/Xcode_26*.app`（拿 iOS 26 SDK）。如果 `macos-26` 镜像暂时不可用，把 workflow 里 `runs-on` 改成 `macos-15` 也能构建——玻璃效果用 `#if compiler(>=6.2)` 做了条件编译，旧工具链会跳过，其余功能不受影响。

## 自签安装

ipa 里的二进制没签名，装真机前自己签一次：

- **Sideloadly / AltStore / SideStore**：ipa 拖进去，登自己的 Apple ID，工具自动重签安装。免费账号 7 天有效期，到期续签。
- **TrollStore**（支持的版本）：直接装，无需证书、不掉签。
- **命令行**：

```bash
unzip FormatForge-unsigned.ipa -d work
codesign -f -s "Apple Development: YOUR_NAME (TEAMID)" \
  --entitlements entitlements.plist work/Payload/FormatForge.app
cd work && zip -qry ../FormatForge-signed.ipa Payload
```

Bundle ID 是 `com.formatforge.app`，可以随意改。同一免费账号下最多 3 个自签 App。

## 本地构建（macOS）

```bash
brew install xcodegen
xcodegen generate
open FormatForge.xcodeproj      # 选自己的 Team 跑真机
```

## 目录结构

```
.
├─ .github/workflows/build-ipa.yml   # 未签名 ipa 流水线
├─ Config/Info.plist                 # 中文名、相册权限、文件共享、后台音频、Dark 模式
├─ Resources/Assets.xcassets         # AppIcon（单尺寸 1024）+ AccentColor
├─ Sources/App
│  ├─ FormatForgeApp.swift           # 入口
│  ├─ Models.swift                   # MediaFile / ConversionRequest / ConversionJob / MediaKind / VideoPreset
│  ├─ Engine
│  │  ├─ EngineRouter.swift           # 三引擎路由：原生 / FFmpeg / LAME，含可行性判断
│  │  ├─ MetadataKeeper.swift         # 元数据搬运：AVFoundation 项回写 + WAV/AIFF chunk + ID3v2
│  │  ├─ ContainerDoctor.swift        # MP4 box 扫描 + 容器体检 + 无损重封装（ContainerRepair）
│  │  ├─ FFmpegEngine.swift           # 全容器转码；流拷贝优先，失败自动软编重试
│  │  ├─ MP3Encoder.swift             # AVAssetReader 解码 → LAME 编码
│  │  ├─ MediaProbe.swift             # 时长 / 分辨率 / 帧率 / 缩略图 / GIF 帧信息
│  │  ├─ VideoExporter.swift          # 预设转码、去音轨、裁剪
│  │  ├─ AudioExporter.swift          # AAC 直转；PCM 容器两段式中转
│  │  └─ GifExporter.swift            # 视频→GIF、GIF→MP4
│  ├─ Store
│  │  ├─ JobStore.swift               # 串行队列 + 引擎编排 + 后台保活 + 持久化
│  │  └─ LibraryStore.swift           # 素材/产物目录、缩略图缓存
│  ├─ Support                        # Theme / LiquidGlass / Formatters / Pickers / AppSettings
│  └─ Views                          # RootView / HomeView / JobsView / SettingsView / FormatSheet …
├─ project.yml                       # XcodeGen 工程定义（含 FFmpegKit + LAME 两个 SPM 包）
├─ project.minimal.yml               # 精简工程：CI 拉不到二进制时自动回退到这个
└─ tools/make_icon.py                # 生成 1024 图标
```

## 元数据怎么保

标题、作者、GPS、拍摄设备、创建时间、封面、语言标记——转换后留不留得住，取决于**走哪个引擎、输出什么容器**。下表是实际行为：

| 模式 | 输出 | 元数据 |
|---|---|---|
| 原生转码（VideoExporter） | MP4 / MOV / M4V | QuickTime 与 Common 项原样回写，旋转矩阵随轨道一起保留 |
| 原生去音轨 / 裁剪 | 同上 | 同上；裁剪不改变标签 |
| 无损重封装（ContainerRepair） | MP4 / MOV | 直通导出也显式回写，GPS、设备、时间不丢 |
| AAC 提取（AudioExporter） | M4A | QuickTime 项回写；ID3 键空间过滤掉（混进 MP4 会让导出失败） |
| PCM 容器 | WAV / AIFF | AVFoundation 没有 metadata 通道，手写 chunk：WAV 写 `LIST/INFO`（INAM/IART/ICMT/ICRD/ISFT），AIFF 写 `NAME/AUTH/ANNO` |
| CAF | CAF | 没有通用文本标签方案，输出裸文件（音频数据完全相同） |
| MP3（LAME） | MP3 | 编码完写 ID3v2.3（TIT2/TPE1/TIT3/TYER/TSSE），UTF-16 带 BOM，中文不乱码 |
| FFmpeg 全格式 | 任意 | `-map_metadata 0` 全量搬；MP4/MOV 额外 `+use_metadata_tags`，MP3 `-id3v2_version 3`；章节只在 mp4/mov/mkv 写 |
| 视频 → GIF | GIF | GIF 只有注释块，不写（GIF 本身没有元数据标准） |
| GIF → MP4 | MP4 | 带上标题与创建时间 |

三条硬限制，代码绕不过：

1. **转码必然重算时间戳**。`creation_time` 保留源值，但设备型号这类字段只能靠回写源项。
2. **不同容器的标签集合不同**：MP4 用 `©xyz` 原子、MKV 用任意键值、WAV 用 RIFF chunk，跨家族没有无损一一映射，只能保住语义相同的部分。
3. **源文件本身没写标签，输出也不会有**，`-map_metadata 0` 不会凭空造信息。

入口只有一个：`Engine/MetadataKeeper.swift`。以后新增引擎只要调 `snapshot(of:)` + `portableItems(_:allowID3Metadata:)`，纯容器再补一个 `writeSidecarTags` 分支。

## iOS 26 Liquid Glass

`Support/LiquidGlass.swift` 里统一封装：

- `ffGlassCard(cornerRadius:)` → `.glassEffect(.regular, in: .rect(cornerRadius:))`
- `GlassEffectContainer` 包裹相邻玻璃元素，避免采样相互打架
- `GlassButtonStyle` 在 iOS 26 用 `.glass` / `.glassProminent`，旧系统回退到深色药丸按钮
- 全部走 `#if compiler(>=6.2)` + `if #available(iOS 26.0, *)`，在 Xcode 16 或 iOS 15–18 上自动降级成半透明卡片，不会白屏

## 关于 FFmpeg 这一层

用的是 `jaywcjlove/ffmpeg-kit` 1.7.0（SwiftPM binaryTarget，LGPL-3.0，仓库里自带 iOS/macOS 的 xcframework，CI 不需要自己编 FFmpeg）。它打的是 **FFmpeg core only** 构建，所以我只用了 core 里一定有的编码器：

- 视频：`-c:v copy`（首选）或 `-c:v mpeg4`
- 音频：`aac`、`pcm_s16le/be`、`flac`、`alac`、`ac3`、`wmav2`、`vorbis`/`opus`（native）

**没有** x264 / libvpx / LAME / libopus。所以：

- 想要 H.264 编码 → 走原生 VideoToolbox（`VideoExporter`），质量与速度都更好；
- 想要 VP8/VP9（WebM）→ 目前只支持直通，源不是 VP9 时会失败，界面会提前提示改用 MKV；
- MP3 → 由 `pro100andrey/lame` 1.2.6 单独提供。

要 full 构建（含 x264/libvpx/libopus 等外部库）得自己在 macOS 上跑 `./ios.sh --full --enable-gpl` 产 xcframework，再替换 `project.yml` 里的包地址；那时注意 GPL 条款。

## 可选增强

1. **上 full FFmpeg**：在 macOS 上跑 `./ios.sh --full --enable-gpl` 产出含 x264 / libvpx / libopus 的 xcframework，替掉 `project.yml` 里的 `jaywcjlove/ffmpeg-kit`，再在 `FFmpegEngine` 的 `appendVideoArguments` 里把 `mpeg4` 换成 `libx264`、`appendAudioArguments` 里换成 `libopus`/`libvorbis`，WebM / AVI 就能真正编码。
2. **更好的原生封装层**：`starkdmi/MediaToolSwift`（MPL-2.0）覆盖无损裁剪 / 旋转 / 更多编码参数，可以直接顶掉 `VideoExporter`。
3. **多音轨与字幕**：现在只 `-map 0:v:0` + `0:a:0?`，要音轨选择和字幕烧录，改 `FFmpegEngine.appendVideoArguments` 的 map 参数即可，界面加一个 track 选择器。

## 已知限制

- 原生转码走 `AVAssetExportSession`，硬件编码，速度与画质由系统决定；不支持两遍编码、自定义 GOP。
- FFmpeg 只有 core 编码器（`mpeg4` / `aac` / `flac` / `alac` / `ac3` / `wmav2` / native `vorbis`·`opus`），没有 x264 / libvpx / libopus —— 需要 H.264 时一律走原生 VideoToolbox，需要 VP9 时只能直通。
- WebM 仅在源本身是 VP8/VP9 时能成功；AVI 的 H.264 直通不稳定，面板会提示改档位软编。
- 后台转码用 `beginBackgroundTask`，被系统回收后任务会标记为「App 重启，任务已中断」，可从任务页一键重试。
- 只有一个转换任务在跑（iPhone 上并发只会触发 jetsam）。
- FFmpeg/LAME 的二进制靠 CI 联网拉取；拉不到时会自动出精简包（原生格式全可用）。

## 免责

仅供个人学习与自用。转换自己拥有版权的内容。
