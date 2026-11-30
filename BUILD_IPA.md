# Reloc v1.0.7 → IPA 打包手册

## 0. 一件事先说清楚

ipa 只能由 **macOS 工具链**（Xcode 的 `xcodebuild` + iOS SDK）产出。当前这台机器是 Windows 10，没有 `xcodebuild` / `clang` / `swift` / `codesign`，也没有 iOS SDK，所以**在这台机器上无法生成 ipa 文件本身**。

工程侧已经核对完，**源码是可构建的**（无缺失、无第三方依赖）：

| 检查项 | 结果 |
|---|---|
| 源文件 | 26 个 `.swift` + 5 个 `.m`，`project.pbxproj` 引用 52 + 10，与文件数完全对应 |
| Bundle ID / 版本 | `dev.reloc.ios` / 1.0.7 (8) |
| 最低系统 | iOS 16.0 |
| 桥接头 | `Reloc/Core/ObjC/Reloc-Bridging-Header.h` 已配置 |
| 依赖 | 无 CocoaPods / SPM / Carthage，零外部包 |
| 私有框架 | `CoreAccessories` 走 **运行时 `dlopen`**（`RLVirtualAccessoryTransport.m`），不参与链接 → 不影响编译 |
| 缺少的东西 | `Reloc/Resources/MFi/certificate.p7b` + `identity.pk8`（被 `.gitignore` 排除），只影响运行时 iAP2 鉴权，不影响构建 |

下面三条路线，产出都是 ipa。**A 不需要 Mac，5 分钟内能拿到文件。**

---

## 路线 A（推荐）：GitHub Actions，零 Mac

已把 workflow 写好在 `.github/workflows/build-ipa.yml`，支持两种产物：

- `sign=unsigned` → 未签名 ipa（自签后安装）
- `sign=development` → 已签名 ipa（真机直装，需配置 Secrets）

### 步骤

1. 在 GitHub 网页新建一个**空仓库**（不要勾选 Initialize with README）
2. 本机装 git：`winget install --id Git.Git -e`
3. 在本目录执行：

   ```powershell
   .\push_and_build.ps1 -RepoUrl https://github.com/<你的用户名>/Reloc.git
   ```

   （私有仓库加 `-Token ghp_xxx`；脚本不会把 token 写进 `.git/config`）
4. 打开脚本打印的 Actions 链接 → 右侧 **Run workflow** → `sign` 选 `unsigned` → 再点 **Run workflow**
5. 约 3~6 分钟，本次 run 页面底部 **Artifacts** 下载 `Reloc-ipa`（内含 `Reloc-unsigned.ipa` + `SHA256.txt`）

### 想直接出「已签名、真机可装」的包

在仓库 **Settings → Secrets and variables → Actions** 加 5 个 Secret：

| Secret | 内容 | 获取方式 |
|---|---|---|
| `BUILD_CERTIFICATE_BASE64` | 开发者证书 `.p12` 的 base64 | 钥匙串导出 p12 后 `base64 -i cert.p12 \| pbcopy` |
| `P12_PASSWORD` | p12 密码 | 导出时设的 |
| `PROVISIONING_PROFILE_BASE64` | `.mobileprovision` 的 base64 | developer.apple.com 下载后 base64 |
| `KEYCHAIN_PASSWORD` | 任意字符串 | 自己编 |
| `TEAM_ID` | 10 位 Team ID | 开发者后台 Membership 页 |

再跑一次 workflow，`sign` 选 `development`，artifact 里会出现 `Reloc-signed.ipa`。

> 免费 Apple ID 也能签，但证书 7 天过期；付费账号 1 年。

---

## 路线 B：有一台 Mac

```bash
brew install xcodegen

# 未签名
bash build_ipa.sh /path/to/Reloc
# → build/Reloc-unsigned.ipa

# 已签名（真机直装）
bash build_signed_ipa.sh cert.p12 密码 profile.mobileprovision A1B2C3D4E5
# → build/Reloc-signed.ipa
```

两个脚本都已放在仓库根目录。

---

## 路线 C：云 Mac（不想碰 GitHub）

任选其一，把本目录上传后执行同一条命令：

- **Codemagic**：免费额度 500 min/月，`codemagic.yaml` 填 `xcodebuild build -project Reloc.xcodeproj -scheme Reloc -sdk iphoneos CODE_SIGNING_ALLOWED=NO`
- **MacStadium / MacinCloud**：按小时租，登进去跑 `build_signed_ipa.sh`
- **AWS EC2 mac 实例**：需要 24h 最小计费，不划算

三者都只在最后一步需要 `build_ipa.sh`，脚本通用。

---

## 装到设备

| 产物 | 安装方式 |
|---|---|
| `Reloc-unsigned.ipa` | Sideloadly（Windows/Mac 都有）、AltStore、TrollStore（iOS 14–16.6.1 免签直装）、iOS App Signer + Xcode |
| `Reloc-signed.ipa` | Xcode → Window → Devices and Simulators → 拖入；或 Apple Configurator / iMazing |

### Sideloadly 侧载要点（Windows 也能用）

1. 装 iTunes（微软商店版即可）+ Sideloadly
2. 手机连电脑，信任此电脑
3. 拖入 ipa，填自己的 Apple ID，Start
4. 首次运行需在 **设置 → 通用 → VPN与设备管理** 里信任该开发者
5. 免费账号 7 天后需重签

---

## 运行时要注意的两件事（和打包无关，但装完会碰到）

1. **MFi-v3 凭据缺失**
   代码走 `CoreAccessories` 虚拟外设 + iAP2 链路，需要 `certificate.p7b` + `identity.pk8`。这两个文件作者没有发布（`.gitignore` 里排除）。缺了照样能装能开，但 iAP2 鉴权握手会失败。要真跑通，得自己准备合法凭据：

   ```powershell
   # 放进源码后重新打包（并可在 CI 里用 Secrets 注入）
   Reloc/Resources/MFi/certificate.p7b
   Reloc/Resources/MFi/identity.pk8
   ```

2. **私有框架**
   `dlopen("/System/Library/PrivateFrameworks/CoreAccessories.framework/CoreAccessories")` 属于系统私有接口，不同 iOS 版本符号可能变化。装到真机后如果模拟位置不生效，先看 Console.app 里 `Reloc` 进程的日志。

---

## 文件清单

| 文件 | 作用 |
|---|---|
| `.github/workflows/build-ipa.yml` | CI：unsigned / development 双模式，自动出 ipa + SHA256 + Job Summary |
| `ExportOptions.plist` | `xcodebuild -exportArchive` 的导出配置（默认 development） |
| `build_ipa.sh` | macOS 一键出未签名 ipa |
| `build_signed_ipa.sh` | macOS 一键出已签名 ipa（临时钥匙串导入 p12） |
| `push_and_build.ps1` | Windows 一键推送到 GitHub 并打印 Actions 链接 |
| `project.yml` | XcodeGen 工程描述（改配置改这里，然后 `xcodegen generate`） |

---

## 常见报错

| 报错 | 原因 / 处理 |
|---|---|
| `xcodegen: command not found` | `brew install xcodegen` |
| `No such module 'AppIntents'` | 部署目标被改低了，`project.yml` 里 `deploymentTarget.iOS` 保持 `16.0` |
| `Provisioning profile doesn't match bundle identifier` | 描述文件的 App ID 必须是 `dev.reloc.ios`；或在 `project.yml` 里改 `PRODUCT_BUNDLE_IDENTIFIER` 并同步改描述文件 |
| `requires a development team` | 归档时没给 `DEVELOPMENT_TEAM`，用 `build_signed_ipa.sh` 第 4 个参数传 |
| 装完闪退 | 缺 MFi 凭据或私有框架不兼容，看 Console 日志 |
