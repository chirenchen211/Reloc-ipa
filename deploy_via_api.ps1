<#
.SYNOPSIS
    纯 GitHub REST API 把 Reloc 源码发布到仓库 → 触发 Actions → 下载 ipa 产物。
    不需要本机装 git。

.DESCRIPTION
    需要的 token 权限（二选一）：
      A. Classic PAT：勾 repo + workflow
      B. Fine-grained PAT：Repository permissions 里
           Contents        = Read and write
           Actions         = Read and write
           Workflows       = Write
           Metadata        = Read-only（自动带）
         并在 "Repository access" 里允许目标仓库（或选 All repositories）

.EXAMPLE
    .\deploy_via_api.ps1 -Token ghp_xxxxxxxx -Repo Reloc-ipa

.EXAMPLE
    # 私有仓库 + 指定版本号
    .\deploy_via_api.ps1 -Token ghp_xxx -Repo Reloc-ipa -Private -Version 1.0.7
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string]$Token,

    [string]$Repo = 'Reloc-ipa',

    [switch]$Private,

    [ValidateSet('unsigned', 'development')]
    [string]$Sign = 'unsigned',

    [string]$Version = '',

    [string]$SourceDir = $PSScriptRoot,

    # 触发后最多等多久（秒）
    [int]$WaitSeconds = 1800
)

$ErrorActionPreference = 'Stop'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

$Api = 'https://api.github.com'
$H = @{
    Authorization          = "Bearer $Token"
    Accept                 = 'application/vnd.github+json'
    'X-GitHub-Api-Version' = '2022-11-28'
    'User-Agent'           = 'reloc-ipa-build'
}

function Step($n, $m) { Write-Host "`n[$n] $m" -ForegroundColor Cyan }
function Ok($m)       { Write-Host "  [+] $m" -ForegroundColor Green }
function Warn($m)     { Write-Host "  [!] $m" -ForegroundColor Yellow }

function Invoke-GH {
    param(
        [string]$Method = 'GET',
        [string]$Path,
        $Body = $null,
        [hashtable]$Extra = @{}
    )
    $p = @{ Method = $Method; Uri = "$Api$Path"; Headers = $H } + $Extra
    if ($null -ne $Body) {
        $p['Body'] = ($Body | ConvertTo-Json -Depth 10 -Compress)
        $p['ContentType'] = 'application/json; charset=utf-8'
    }
    return Invoke-RestMethod @p
}

# ---------- 0. 校验 ----------
Step 0 '校验 token 与本地源码'
$me = Invoke-GH -Path '/user'
$Owner = $me.login
Ok "登录身份：$Owner"

$scopes = ''
try {
    $r = Invoke-WebRequest -Uri "$Api/user" -Headers $H -UseBasicParsing
    $scopes = $r.Headers['x-oauth-scopes']
} catch { }
if ($scopes) {
    Ok "token scopes：$scopes"
    if ($scopes -notmatch 'repo') { Warn 'classic token 缺 repo scope，创建私有仓库/写文件会失败' }
    if ($scopes -notmatch 'workflow') { Warn 'classic token 缺 workflow scope，写 .github/workflows 会被拒' }
} else {
    Warn '读不到 x-oauth-scopes（fine-grained token 正常），按 fine-grained 权限继续'
}

if (-not $SourceDir -or -not (Test-Path -LiteralPath $SourceDir)) {
    $SourceDir = Split-Path -Parent $MyInvocation.MyCommand.Path
}
if (-not $SourceDir -or -not (Test-Path -LiteralPath $SourceDir)) {
    throw "无法确定源码目录，请显式传 -SourceDir"
}
Set-Location -LiteralPath $SourceDir
if (-not (Test-Path 'project.yml')) { throw "不在 Reloc 仓库根：$SourceDir" }
if (-not (Test-Path '.github/workflows/build-ipa.yml')) { throw '缺 .github/workflows/build-ipa.yml' }

# ---------- 1. 仓库 ----------
Step 1 "准备仓库 $Owner/$Repo"
$full = "$Owner/$Repo"
$exists = $true
try { Invoke-GH -Path "/repos/$full" | Out-Null } catch { $exists = $false }

if (-not $exists) {
    $body = @{
        name        = $Repo
        private     = [bool]$Private
        auto_init   = $true
        description = 'Reloc iOS build (IPA via GitHub Actions)'
    }
    Invoke-GH -Method POST -Path '/user/repos' -Body $body | Out-Null
    Ok "已创建 $full（auto_init，默认分支 main）"
    Start-Sleep -Seconds 3
} else {
    Ok "仓库已存在，复用 $full"
}

$repoInfo = Invoke-GH -Path "/repos/$full"
$Branch = $repoInfo.default_branch
if (-not $Branch) { $Branch = 'main' }
Ok "默认分支：$Branch"

# ---------- 2. 上传文件 ----------
Step 2 '上传源码（REST contents API，按文件逐个提交）'
$Root = (Get-Item $SourceDir).FullName.TrimEnd('\', '/')
$Prefix = $Root + [IO.Path]::DirectorySeparatorChar
function RelPath([string]$full) {
    if ($full.StartsWith($Prefix, [StringComparison]::OrdinalIgnoreCase)) {
        return ($full.Substring($Prefix.Length) -replace '\\', '/')
    }
    return ($full -replace '\\', '/')
}
$files = Get-ChildItem -Path $Root -Recurse -File -Force |
    Where-Object {
        $rel = RelPath $_.FullName
        $rel -notmatch '^(\.git|build|DerivedData|out)/' -and
        $rel -notmatch '(^|/)\.DS_Store$' -and
        $rel -notmatch '_t_.*\.py$'
    }

$total = $files.Count
$i = 0
$changed = 0
foreach ($f in $files) {
    $i++
    $rel = RelPath $f.FullName
    $enc = ($rel -split '/' | ForEach-Object { [uri]::EscapeDataString($_) }) -join '/'
    $uriPath = "/repos/$full/contents/$enc"

    $sha = $null
    try {
        $cur = Invoke-GH -Path $uriPath
        if ($cur -is [array]) { $cur = $cur[0] }
        $sha = $cur.sha
    } catch { }

    $b64 = [Convert]::ToBase64String([IO.File]::ReadAllBytes($f.FullName))
    $body = @{
        message = "sync: $rel"
        content = $b64
        branch  = $Branch
    }
    if ($sha) { $body.sha = $sha }

    try {
        Invoke-GH -Method PUT -Path $uriPath -Body $body | Out-Null
        $changed++
        if ($i % 10 -eq 0 -or $i -eq $total) { Write-Host ("    {0}/{1}  {2}" -f $i, $total, $rel) }
    } catch {
        Warn "上传失败 $rel : $($_.Exception.Message)"
    }
}
Ok "已同步文件：$changed / $total"

# 保证 workflow 在默认分支
$wfPath = '/repos/' + $full + '/contents/.github/workflows/build-ipa.yml'
$wfExists = $true
try {
    $wf = Invoke-GH -Path $wfPath
    if ($wf -is [array]) { $wf = $wf[0] }
    if (-not $wf) { $wfExists = $false }
} catch { $wfExists = $false }
if (-not $wfExists) { Warn 'workflow 未在默认分支上，dispatch 会 404' }

# ---------- 3. 触发 ----------
Step 3 "触发 build-ipa（sign=$Sign）"
$inputs = @{ sign = $Sign }
if ($Version) { $inputs.version = $Version }

$dispatchBody = @{ ref = $Branch; inputs = $inputs }
try {
    Invoke-GH -Method POST -Path "/repos/$full/actions/workflows/build-ipa.yml/dispatches" -Body $dispatchBody | Out-Null
    Ok 'workflow_dispatch 已提交'
} catch {
    throw "触发失败：$($_.Exception.Message)（多为 token 缺 workflow scope，或 workflow 未在 $Branch 上）"
}

# ---------- 4. 等构建 ----------
Step 4 '等待 Actions 运行'
$runId = $null
$deadline = (Get-Date).AddSeconds($WaitSeconds)
while ((Get-Date) -lt $deadline) {
    Start-Sleep -Seconds 10
    $runs = Invoke-GH -Path "/repos/$full/actions/workflows/build-ipa.yml/runs?per_page=5"
    $run = $runs.workflow_runs | Where-Object { $_.event -eq 'workflow_dispatch' } | Select-Object -First 1
    if (-not $run) { Write-Host '    等待 run 出现…'; continue }
    $runId = $run.id
    $st = $run.status; $cc = $run.conclusion
    Write-Host ("    run #{0}  status={1}  conclusion={2}" -f $run.run_number, $st, $cc)
    if ($st -eq 'completed') { break }
}
if (-not $runId) { throw '超时：没有取到 run id' }
$final = Invoke-GH -Path "/repos/$full/actions/runs/$runId"
if ($final.conclusion -ne 'success') {
    throw "构建失败：conclusion=$($final.conclusion)  查看 $($final.html_url)"
}
Ok "构建成功：$($final.html_url)"

# ---------- 5. 下载 artifact ----------
Step 5 '下载 ipa 产物'
$arts = Invoke-GH -Path "/repos/$full/actions/runs/$runId/artifacts"
$art = $arts.artifacts | Where-Object { $_.name -eq 'Reloc-ipa' } | Select-Object -First 1
if (-not $art) { throw '没找到 artifact Reloc-ipa' }

$outDir = Join-Path $SourceDir 'out'
New-Item -ItemType Directory -Force -Path $outDir | Out-Null
$zipPath = Join-Path $outDir 'Reloc-ipa.zip'

Invoke-WebRequest -Uri "$Api/repos/$full/actions/artifacts/$($art.id)/zip" -Headers $H -OutFile $zipPath -UseBasicParsing
Ok ("已下载 " + [math]::Round((Get-Item $zipPath).Length / 1MB, 2) + " MB → $zipPath")

Expand-Archive -Path $zipPath -DestinationPath $outDir -Force
$ipa = Get-ChildItem $outDir -Recurse -Filter *.ipa | Select-Object -First 1
if (-not $ipa) { throw "解压后没有 ipa，检查 $outDir" }

Write-Host ''
Write-Host '===== 产物 =====' -ForegroundColor Green
$ipa | Select-Object Name, Length, FullName | Format-List
(Get-FileHash $ipa.FullName -Algorithm SHA256).Hash | ForEach-Object { "SHA256: $_" }
Write-Host ''
Write-Host '未签名 ipa 用 Sideloadly / AltStore / TrollStore 侧载。' -ForegroundColor Cyan
Write-Host ("仓库地址：https://github.com/{0}" -f $full)
