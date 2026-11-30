<#
.SYNOPSIS
    把 Reloc 源码推到你的 GitHub 仓库，然后在 Actions 里一键出 ipa（零 Mac）。

.EXAMPLE
    # 第一次：先装 git（任选其一）
    winget install --id Git.Git -e
    # 或下载便携版 https://git-scm.com/download/win

    # 推送到已有仓库（仓库需先在 GitHub 网页上建好，空仓库、不要初始化 README）
    .\push_and_build.ps1 -RepoUrl https://github.com/<你的用户名>/Reloc.git

.EXAMPLE
    # 带 token（私有仓库 / 免交互）
    .\push_and_build.ps1 -RepoUrl https://github.com/me/Reloc.git -Token ghp_xxx
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string]$RepoUrl,

    [string]$Token = '',

    [string]$Branch = 'main',

    [string]$Message = 'Reloc v1.0.7 + IPA CI',

    # 默认就是本脚本所在目录
    [string]$SourceDir = $PSScriptRoot
)

$ErrorActionPreference = 'Stop'

function Info($m) { Write-Host "[*] $m" -ForegroundColor Cyan }
function Ok($m)   { Write-Host "[+] $m" -ForegroundColor Green }
function Warn($m) { Write-Host "[!] $m" -ForegroundColor Yellow }

# 0) 前置
$git = Get-Command git -ErrorAction SilentlyContinue
if (-not $git) {
    Warn '未检测到 git。先执行：winget install --id Git.Git -e   （或装便携版后把 git.exe 加入 PATH）'
    exit 1
}
Info ("git: " + (git --version))

Set-Location $SourceDir
if (-not (Test-Path 'project.yml')) {
    Warn "当前目录不是 Reloc 仓库根（缺 project.yml）：$SourceDir"
    exit 1
}
if (-not (Test-Path '.github/workflows/build-ipa.yml')) {
    Warn '缺少 .github/workflows/build-ipa.yml，Actions 不会触发'
    exit 1
}

# 1) 仓库准备
if (-not (Test-Path '.git')) {
    Info 'git init'
    git init -b $Branch | Out-Null
} else {
    Info '已有 .git，跳过 init'
}

git add -A
$status = git status --porcelain
if ($status) {
    git -c user.name="reloc-build" -c user.email="reloc@local" commit -m $Message | Out-Null
    Ok '已提交'
} else {
    Ok '无变更可提交'
}

# 2) 远端
$hasOrigin = (git remote) -contains 'origin'
if ($hasOrigin) {
    Info '更新 origin'
    git remote set-url origin $RepoUrl
} else {
    Info '添加 origin'
    git remote add origin $RepoUrl
}

# 3) 推送（token 走一次性 URL，不落到 .git/config）
$pushUrl = $RepoUrl
if ($Token) {
    if ($RepoUrl -match '^https://github\.com/([^/]+)/(.+?)(\.git)?$') {
        $pushUrl = "https://x-access-token:$Token@github.com/$($Matches[1])/$($Matches[2]).git"
    }
}

Info "推送到 $RepoUrl ($Branch)"
git push -u $pushUrl "HEAD:$Branch"

# 4) 打印后续
$web = $RepoUrl -replace '\.git$', ''
$actions = "$web/actions/workflows/build-ipa.yml"
Write-Host ''
Ok '推送完成'
Write-Host ''
Write-Host '下一步（只需点两下）：' -ForegroundColor Cyan
Write-Host "  1) 打开 $actions"
Write-Host "  2) 右侧 Run workflow → 分支 $Branch → sign 选 unsigned → Run workflow"
Write-Host '  3) 约 3~6 分钟后，本次 run 页面底部 Artifacts 下载 Reloc-ipa'
Write-Host ''
Write-Host '产物说明：' -ForegroundColor Cyan
Write-Host '  unsigned → 未签名 ipa，用 Sideloadly / AltStore / TrollStore 侧载'
Write-Host '  需要真机直装的已签名包 → 在仓库 Settings → Secrets 里加 5 个值（见 BUILD_IPA.md），再选 sign=development'
