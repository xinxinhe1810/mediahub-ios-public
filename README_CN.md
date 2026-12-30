# MediaHub iOS（P1 自用客户端）

Flutter iOS 客户端；个人使用，免费 Apple ID 自签（7 天续签）。已完成 P1：主壳、31 个源切换、列表、详情、图集查看器、HLS 播放器、抖阴竖屏上滑、右上角蒙层与全套手势。

## 环境要求（Mac）

- macOS + Xcode（App Store 安装）
- Flutter **3.50.4**（Dart 3.14.4）
- CocoaPods（`brew install cocoapods` 或已有）
- iPhone 15 + USB 数据线；手机已开启 **开发者模式**
  - 设置 → 隐私与安全性 → 开发者模式 → 打开并重启

## 首次运行

在 Mac 终端进入本项目目录：

```bash
flutter --version          # 需要 Flutter 3.50.4
flutter pub get
cd ios && pod install && cd ..
open ios/Runner.xcworkspace
```

Xcode 里：

1. 左侧选 **Runner** target → **Signing & Capabilities**
2. 勾选 Automatically manage signing
3. Team → Add an Account → 登录你的普通 Apple ID（免费 Personal Team）
4. Bundle Identifier 改成一个唯一的，例如 `com.example.mediahub`（不要和别人的冲突）
5. 数据线连接 iPhone，顶部设备选你的 iPhone，点击 Run（▶）

也可以命令行：

```bash
flutter run --release -d <你的iPhone设备ID>
```

免费账号限制：7 天后 App 会打不开，需要重新 Run 一次；最多同时装 3 个自签 App。

## 配置 MediaHub 地址

代码默认 API：

```text
http://<你的服务端地址>:8890
```

可在 `lib/api/mediahub_api.dart` 的 `baseUrl` 修改，或运行时用：

```bash
flutter run --dart-define=MH_API=http://<你的服务端地址>:8890
```

iOS 已配置 `NSAllowsArbitraryLoads` 与本地网络权限，用来访问本地 HTTP 服务；只用于个人局域网使用。

## 当前已实现（P1）

- 「暮山青」主题与基础设计 Token
- 主壳：左上角源名胶囊 → 半屏「切换来源」Sheet（最近使用/分组/搜索）；记住每个源上次 tab/滚动位置
- 源站 UI Schema：App 启动拉取 MediaHub `GET /api/s/ui`（服务端 `config/source_ui.json`，新增源只需改 NAS / 重启服务），无接口时回退内置 31 源表
- 列表：视频 16:9、图片/图文 3:4 卡片；状态 tag（下载中/已入库/可播放/追更中/洗版/有码/无码/中字/图文/时长/集数）；分页、下拉刷新、重试、论坛标题流；本地短片支持两级目录 chips + 当前路径/数量
- 详情页：标题、标签、简介、选集、图片九宫格、相关推荐；打开详情后预热 m3u8
- 图片查看器：左右切图、双指/双击缩放、**下滑关闭**、左上返回、右上角原图/更多蒙层（4 秒淡出）；缩放中不误触关闭
- 播放器：`video_player`（AVPlayer）播放 MediaHub `playUrl`（local 走 `/api/ls/play`，其余 `/api/s/m3u8`）；**右上角蒙层（直连/线路/更多）进入显示，4 秒后淡出，轻点重新呼出**；**锁屏按钮**（锁定后禁用关闭手势）；下滑关闭；左上返回
- 抖阴：全屏竖屏 `PageView` 真实视频播放：上滑切下一条、下滑上一条、点空白暂停/继续、双击喜欢、长按 2x、预加载下一条、释放远端 controller
- iOS 交互式边缘右滑返回（所有 push 用 `CupertinoPageRoute`）
- 后端新增 `GET /api/s/ui`（`config/source_ui.json`）

## 后续（P2+）

- `media_kit` 播放内核 + 预热/预取，对齐 Yui 播放速度；保留 AVPlayer 兜底
- HPP 兼容 JS 源（JavaScriptCore 沙箱）作为本地源逃生口
- 本地 AV 演员/片商/风格二级 chips、下载/追更/收藏状态接入、离线缓存
- 右上角蒙层扩展到详情/列表；更多菜单实际动作
