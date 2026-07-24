# PhotoSweep

PhotoSweep 是一个使用 SwiftUI 和 PhotoKit 编写的随机滑动式 iPhone 照片清理 App。

## 当前交互

- 照片以随机顺序逐张显示。
- 向左或向右滑：保留照片并显示下一张。
- 向上滑：加入待删除列表并显示下一张。
- 待删除列表需要再次人工检查，之后才会调用系统删除确认。
- 支持撤销上一步操作。
- 已保留和待删除进度会保存在本机；再次打开 App 不会从头开始。

## 照片显示

- Live Photo 使用系统 `PHLivePhotoView` 展示，可按住播放，并会自动播放一次动态提示。
- 卡片直接显示光圈、快门、ISO、焦距、相机以及 GPS 坐标。
- “详细 EXIF”页面显示地图、拍摄时间、文件名、尺寸、相机、镜头、曝光参数等。
- 某些经过第三方软件导出或社交软件保存的照片本身可能不含完整 EXIF。

## 运行方法

1. 从 Mac App Store 或 Apple Developer 网站安装当前版本的 Xcode。
2. 打开 `PhotoSweep.xcodeproj`。
3. 选择 **PhotoSweep** target，进入 **Signing & Capabilities**，选择你的 Apple ID Team。
4. 如果 Xcode 提示标识符不可用，请修改 `com.zzy.PhotoSweep`。
5. 连接 iPhone、信任这台 Mac、选择 iPhone 作为运行设备，然后点击 Run。
6. 第一次测试建议只授权少量、不重要的测试照片。

模拟器适合检查界面；Live Photo、EXIF 和删除流程需要使用真机测试。

## 安全设计

上划只会加入 App 内的待删除列表。点击最终删除按钮后，iOS 仍会显示系统确认；成功删除的照片会进入照片 App 的“最近删除”相簿。

如果开启了“iCloud 照片”，PhotoKit 删除的是图库资产，删除会同步到使用同一 Apple 账户的其他设备；第三方 App 不能把这个操作变成“只移除本机缓存但保留 iCloud 原件”。

## 第一版限制

- 当前只处理照片和 Live Photo，不处理普通视频。
- 地点使用照片保存的 GPS 坐标；没有 GPS 的照片不会推测地点。
- EXIF 读取可能触发系统从 iCloud 下载对应资源。
- 准备提交 App Store 前，还需要正式的 1024×1024 App 图标、测试和最终隐私文案。
