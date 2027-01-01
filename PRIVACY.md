# Privacy Policy

Myune Music is a local-first, open-source music player. **We do not collect, store, sell, or transmit any personal information, analytics, crash telemetry, or usage tracking data.**

All playlists, application settings, listening statistics, lyric caches, and search indexes are stored strictly locally on your device.

## Network Requests

Myune Music does not transfer any information to other networked systems unless specifically requested by the user, with the following transparent details:

### 1. Automatic Update Check (Optional, enabled by default)

- **Behavior:** When enabled, the application sends a read-only HTTPS `GET` request to the GitHub Releases API (`https://api.github.com/repos/xiaobaimc/myune_music/releases/latest`) shortly after startup solely to check whether a newer release tag is available.
- **Data sent:** Standard HTTP request headers only (no personal information, no account data, no device identifiers, and no telemetry payloads).
- **How to disable:** Go to **Settings → General** (`设置 → 常规`) and turn off **Auto check for updates** (`自动检查更新`).
- **Third-party policy:** This request connects to GitHub's API and is subject to the [GitHub Privacy Statement](https://docs.github.com/en/site-policy/privacy-policies/github-general-privacy-statement).

### 2. Online Lyrics Fetching (Optional, disabled by default)

- **Behavior:** **Disabled by default.** Only if you explicitly enable **Fetch lyrics from network** (`从网络获取歌词`) in **Settings → General** (`设置 → 常规`), and no embedded or local lyric file is found according to your lyric priority order, the application queries your selected third-party lyric source(s) to retrieve lyrics.
- **Data sent:** Track metadata needed to match lyrics (such as song title, artist, album, and track duration). No user identity or personal files are uploaded.
- **Third-party services used when enabled:**
  - NetEase Cloud Music (`https://music.163.com`)
  - QQ Music (`https://u.y.qq.com`)
  - Kugou Music (`https://krcs.kugou.com`, `http://mobilecdn.kugou.com`, `http://lyrics.kugou.com`)
  - AMLL TTML Lyrics Database on GitHub (`https://raw.githubusercontent.com/amll-dev/amll-ttml-db`)
- **Third-party policies:** When this optional feature is enabled, requests to the providers above are governed by their respective privacy policies.

### 3. User-Initiated External Links

- Clicking links inside the **About** page (such as the GitHub repository, Apache 2.0 license, issue tracker, or MiSans font license) opens the URL in your default web browser.

## Contact

If you have any questions about this privacy policy, please open an issue at https://github.com/xiaobaimc/myune_music/issues.

---

# 隐私政策（中文说明）

Myune Music 是一款本地优先的开源音乐播放器。**本软件不收集、不存储、不出售，也不会上传任何用户个人信息、使用统计、崩溃遥测或广告追踪数据。**

所有歌单、软件设置、听歌统计与搜索索引均仅保存在你的本地设备中。

## 网络请求说明

除用户主动触发或下述可随时关闭的功能外，本软件不会向任何外部网络系统传输信息：

### 1. 自动检查更新（可选，默认开启）

- **行为说明**：启用后，应用启动约 3 秒后会向 GitHub Releases API（`https://api.github.com/repos/xiaobaimc/myune_music/releases/latest`）发送一次只读的 HTTPS `GET` 请求，仅用于比对是否存在新版本。
- **发送内容**：仅包含常规 HTTP 请求头，不携带任何个人身份信息、设备唯一标识或使用遥测数据。
- **关闭方式**：前往 **设置 → 常规**，关闭 **自动检查更新** 即可完全停止此请求。
- **第三方隐私条款**：该请求访问 GitHub API，受 [GitHub 隐私声明](https://docs.github.com/en/site-policy/privacy-policies/github-general-privacy-statement) 约束。

### 2. 从网络获取歌词（可选，默认关闭）

- **行为说明**：**默认关闭**。仅当你在 **设置 → 常规** 中手动开启 **从网络获取歌词**，且本地未匹配到内嵌或外置歌词文件时，软件才会向所选的第三方歌词源发起查询。
- **发送内容**：仅发送用于匹配歌词的曲目元数据（如歌名、歌手、专辑、时长），不会上传本地音频文件或个人隐私。
- **涉及的第三方服务（仅在启用时访问）**：
  - 网易云音乐（`https://music.163.com`）
  - QQ 音乐（`https://u.y.qq.com`）
  - 酷狗音乐（`https://krcs.kugou.com`、`http://mobilecdn.kugou.com`、`http://lyrics.kugou.com`）
  - GitHub 上的 AMLL TTML 开源歌词库（`https://raw.githubusercontent.com/amll-dev/amll-ttml-db`）
- **第三方隐私条款**：开启此功能后，对上述服务的请求受各对应服务提供方的隐私政策约束。

### 3. 用户主动打开外部链接

- 在“关于”页面手动点击 GitHub 仓库、开源协议、问题反馈或字体许可协议链接时，软件仅调用系统默认浏览器打开对应网址。

## 联系方式

如对本隐私政策有任何疑问，请前往 https://github.com/xiaobaimc/myune_music/issues 提交反馈。
