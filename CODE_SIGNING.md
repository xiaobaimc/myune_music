# Code signing policy

> **Current status:** Pending approval by SignPath Foundation. Until approval is granted and signed releases are published, Windows release binaries remain unsigned.

Once approved:

> Free code signing provided by [SignPath.io](https://about.signpath.io), certificate by [SignPath Foundation](https://signpath.org).

## Scope

This policy covers official Windows release artifacts distributed through the [GitHub Releases](https://github.com/xiaobaimc/myune_music/releases) page of `xiaobaimc/myune_music`, including:

- Windows installer packages (`MyuneMusic_v*_setup_windows-x64.exe`)
- Project-built Windows executables (`myune_music.exe` and project-compiled binaries inside official Windows releases)

Third-party upstream libraries (such as Flutter engine DLLs and `libmpv` libraries) are not signed with this project's certificate; they may be bundled unmodified inside the signed installer or release archive.

Linux packages (`.deb`, `.rpm`, `.tar.xz`) are currently distributed unsigned via GitHub Releases.

## Build and signing integrity

- All official release artifacts are built exclusively from this public repository using GitHub-hosted runners (`windows-latest`) in [`.github/workflows/release.yml`](.github/workflows/release.yml).
- Local developer builds are never submitted for code signing.
- Private signing keys are managed inside SignPath's Hardware Security Module (HSM) and are never exported or stored by project maintainers.
- Every production signing request requires explicit manual approval by a designated Approver after verifying the repository, tag/commit, build run, and artifact metadata.

## Team roles

This project is currently maintained by a single core maintainer. Multi-factor authentication (MFA/2FA) is enabled for both GitHub and SignPath accounts.

- **Authors** (committers trusted to modify source code in this repository):
  - [`xiaobaimc`](https://github.com/xiaobaimc)
- **Reviewers** (all pull requests submitted by non-committers must be reviewed before merging):
  - [`xiaobaimc`](https://github.com/xiaobaimc)
- **Approvers** (trusted to approve each production signing request):
  - [`xiaobaimc`](https://github.com/xiaobaimc)

## Privacy policy

Please see [PRIVACY.md](PRIVACY.md) for full details on how Myune Music handles network requests and user data. In short, Myune Music is a local-first music player that does not collect or transmit personal data, analytics, or telemetry.

## Reporting issues

If you suspect a signed artifact has been tampered with or violates the SignPath Foundation Code of Conduct, please report it via:

- GitHub Issues: https://github.com/xiaobaimc/myune_music/issues
- SignPath Foundation abuse/violation report: support@signpath.io

---

# 代码签名策略（中文说明）

> **当前状态：** 正在申请 SignPath Foundation 免费开源代码签名，待审核通过。获批并发布首个签名版本之前，Windows 发行版仍为未签名状态。

获批后：

> 免费代码签名服务由 [SignPath.io](https://about.signpath.io) 提供，代码签名证书由 [SignPath Foundation](https://signpath.org) 颁发。

## 签名范围

本策略适用于通过 `xiaobaimc/myune_music` 的 [GitHub Releases](https://github.com/xiaobaimc/myune_music/releases) 发布的官方 Windows 正式版本产物，包括：

- Windows 安装程序（`MyuneMusic_v*_setup_windows-x64.exe`）
- 本项目源码编译生成的 Windows 可执行产物（`myune_music.exe` 等）

上游第三方开源依赖库（如 Flutter 引擎 DLL、`libmpv` 库等）不会使用本项目证书单独签名，仅以原样打包在安装程序或发布压缩包中。

## 构建与签名完整性

- 所有官方发布产物均通过本公开仓库的 GitHub Actions 托管环境（`windows-latest`，见 [`.github/workflows/release.yml`](.github/workflows/release.yml)）自动构建，不接受本地手动打包提交签名。
- 签名私钥由 SignPath 云端硬件安全模块（HSM）托管，维护者无法导出私钥。
- 每次正式发布签名均需批准者在核对源码提交、版本标签与构建产物后人工批准。

## 团队角色

本项目目前由单一核心维护者维护，GitHub 与 SignPath 账号均已启用多因素认证（MFA/2FA）：

- **提交者（Authors）**：[`xiaobaimc`](https://github.com/xiaobaimc)
- **审核者（Reviewers）**：[`xiaobaimc`](https://github.com/xiaobaimc)（所有外部 Pull Request 合并前均由维护者审查）
- **批准者（Approvers）**：[`xiaobaimc`](https://github.com/xiaobaimc)（每次正式签名请求均需维护者人工批准）

## 隐私政策

关于网络请求与用户数据处理的完整说明，请参阅 [PRIVACY.md](PRIVACY.md)。Myune Music 是一款本地优先的音乐播放器，不收集或上传任何用户个人信息、统计埋点或遥测数据。
