# 网页文件管理器 2 · KOReader 快捷方式（kofb.koplugin）
# Web File Browser 2 · KOReader Shortcut (kofb.koplugin)

> 在 KOReader 里一键**启动 / 关闭** Kindle 上的「网页文件管理器 2」，用浏览器无线**传书、管理文件**，全程不用退出 KOReader。
>
> Start or stop Kindle's "Web File Browser 2" from inside KOReader with one tap, then transfer books and manage files wirelessly from any browser — **without ever leaving KOReader**.

---

## 创作初衷 / Motivation

Kindle 上原有的网页传书方式需要退出 KOReader、回到 KUAL 启动，打断阅读；而另装一套独立的 filebrowser 程序又会在设备上多驻留一份进程、多占空间。

这个插件只想做一个**轻量的快捷入口**：复用 KUAL 扩展包已有的核心程序，不捆绑、不常驻第二套服务，不回桌面、不改写屏幕帧缓冲，也不接管屏幕常亮与息屏。让「无线传书」成为阅读中随手可开、用完即关的小功能，不打断阅读、不影响省电。

The original way to transfer files over Wi-Fi meant leaving KOReader for KUAL, breaking your reading flow; installing a separate FileBrowser plugin adds another resident program and extra storage.

This plugin is meant to be a **lightweight shortcut only**: it reuses the core program already shipped in the KUAL extension, bundles no second service, never drops to the Kindle home screen, never writes to the framebuffer, and never takes over screen wake/sleep. Wireless file transfer becomes a small, on-demand feature you can open and close right inside your reading session — without interrupting reading or draining the battery.

---

## 功能介绍 / Features

- **一键启停，KOReader 保持前台**：启动与关闭都在 KOReader 菜单内完成，不退回 Kindle 桌面，不花屏。
  One-tap start/stop inside KOReader; stays in the foreground, no home screen, no framebuffer flicker.
- **浏览器无线管理**：服务启动后，在同一 WiFi 下打开 `http://<本机IP>`，即可上传、下载、管理 Kindle 里的文件，无需数据线。
  Once running, open `http://<device-IP>` in any browser on the same Wi-Fi to upload, download and manage files on the Kindle — no USB cable needed.
- **复用 KUAL 核心**：直接调用 KUAL 扩展包里的 `filebrowser` 二进制，不另装、不常驻第二套程序，也不自动下载核心。
  Reuses the `filebrowser` binary from the KUAL extension — no second resident program, no bundled or auto-downloaded core.
- **自动关闭省电**：连续约 2 分钟无网络，或连续约 5 分钟无数据传输，自动关闭服务并提示；传输进行中不会被误关。
  Auto-closes after ~2 minutes without network or ~5 minutes without data transfer, with a notice; active transfers are never interrupted.
- **网络恢复提示**：离线状态下启动后，一旦连上 WiFi 会自动弹出本机 IP。
  If started offline, the device IP is shown automatically once Wi-Fi returns.
- **界面随系统语言**：中文系统显示中文，其它显示英文；弹窗左对齐、排版简洁。
  UI follows KOReader's system language: Chinese on zh locales, English otherwise; popups are left-aligned and kept minimal.
- **可自定义绑定**：支持 KOReader Dispatcher，可把「启动 / 关闭 / 状态·IP」绑到手势、物理按键或快捷面板。
  Supports KOReader's Dispatcher: bind Start / Stop / Status·IP to gestures, hardware keys, or the quick panel.

---

## 依赖 / Dependencies

需先安装 KUAL 扩展包 **「网页文件管理器 2」**（提供核心程序 `filebrowser`）：
Install the KUAL extension **"Web File Browser 2"** first (it provides the `filebrowser` core program):

- <https://github.com/Gh9518/kindle-filebrowser-optimized>

能进入 KOReader 的设备通常已具备 KUAL 启动器；唯一额外要装的是上面的扩展包。核心缺失时点「启动」会明确提示并给出仓库地址，引导安装。
If you can already open KOReader, KUAL is in place — the extension above is the only extra install. If the core is missing, tapping **Start** shows a clear notice with the repository URL.

---

## 安装 / Install

1. 在 Release 下载 `kofb.koplugin.zip`，解压得到 `kofb.koplugin/` 文件夹。
   Download `kofb.koplugin.zip` from Releases and extract `kofb.koplugin/`.
2. 将整个 `kofb.koplugin/` 复制到 KOReader 插件目录 `koreader/plugins/`。
   Copy the whole folder into KOReader's plugins directory `koreader/plugins/`.
3. 重启 KOReader。
   Restart KOReader.

---

## 使用 / Usage

KOReader 菜单 **工具 → 网页文件管理器 2**：
KOReader menu **Tools → Web File Browser 2**:

- **启动 / Start**：后台拉起服务，菜单项右侧实时显示本机 IP；已运行时再点会弹窗显示当前 IP。
  Launches the service in the background with the device IP shown beside the menu item; tapping again while running shows the current IP in a popup.
- **关闭 / Stop**：停止服务。
  Stops the service.
- **状态 / IP / 关于**：查看运行状态、本机 IP 与依赖项目仓库地址。
  Shows runtime state, device IP, and the upstream repository link.

---

## 卸载 / Uninstall

删除 `koreader/plugins/kofb.koplugin/` 并重启 KOReader。本插件不改动 KOReader 本体，也不改动 KUAL 扩展包。
Delete `koreader/plugins/kofb.koplugin/` and restart KOReader. It does not modify KOReader itself or the KUAL extension package.

---

当前版本 / Current version: **1.2.12**。
