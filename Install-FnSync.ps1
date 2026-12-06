param([string]$PotPlayerDirectory)

$ErrorActionPreference = 'Stop'
$executables = @('PotPlayerMini64.exe', 'PotPlayer64.exe')
$statistics = 'Extension\Playback\Statistics'
$files = @(
    "$statistics\PlaybackStatistics - FnSync.as"
    "$statistics\FnSync.example.json"
    'Extension\Lib\FnSyncSeek.dll'
)

function Resolve-PlayerDirectory([string]$Candidate) {
    if ([string]::IsNullOrWhiteSpace($Candidate)) { return }
    $path = [Environment]::ExpandEnvironmentVariables($Candidate.Trim().Trim('"'))
    if (Test-Path -LiteralPath $path -PathType Leaf) {
        $path = Split-Path -LiteralPath $path
    }
    if (-not (Test-Path -LiteralPath $path -PathType Container)) { return }
    foreach ($exe in $executables) {
        if (Test-Path -LiteralPath (Join-Path $path $exe) -PathType Leaf) {
            (Get-Item -LiteralPath $path).FullName
            return
        }
    }
}

function Find-PlayerDirectories {
    $candidates = @(Get-Process -Name PotPlayerMini64,PotPlayer64 -ErrorAction SilentlyContinue |
        ForEach-Object Path)
    foreach ($root in 'HKCU:\Software', 'HKLM:\Software', 'HKLM:\Software\WOW6432Node') {
        foreach ($exe in $executables) {
            $key = Get-Item -LiteralPath "$root\Microsoft\Windows\CurrentVersion\App Paths\$exe" -ErrorAction SilentlyContinue
            if ($key) { $candidates += $key.GetValue('') }
        }
        $entries = Get-ItemProperty -Path "$root\Microsoft\Windows\CurrentVersion\Uninstall\*" -ErrorAction SilentlyContinue
        foreach ($entry in $entries | Where-Object DisplayName -Like '*PotPlayer*') {
            $candidates += $entry.InstallLocation
            if ($entry.DisplayIcon -match '^\s*"?(.+?\.exe)"?(?:\s*,\s*-?\d+)?\s*$') {
                $candidates += $Matches[1]
            }
        }
    }
    foreach ($root in @($env:ProgramFiles, $env:ProgramW6432, [Environment]::GetEnvironmentVariable('ProgramFiles(x86)'), $env:LOCALAPPDATA)) {
        if ($root) {
            $candidates += Join-Path $root 'DAUM\PotPlayer'
            $candidates += Join-Path $root 'PotPlayer'
        }
    }
    $candidates | ForEach-Object { Resolve-PlayerDirectory $_ } | Select-Object -Unique
}

function Select-PlayerDirectory {
    if ($PotPlayerDirectory) {
        $verified = Resolve-PlayerDirectory $PotPlayerDirectory
        if (-not $verified) { throw '指定路径中找不到 64 位 PotPlayer 可执行文件。' }
        return $verified
    }
    $found = @(Find-PlayerDirectories)
    if ($found.Count -gt 0) {
        Write-Host '找到以下 PotPlayer 64 位安装目录：'
        for ($i = 0; $i -lt $found.Count; $i++) {
            Write-Host ('  {0}. {1}' -f ($i + 1), $found[$i])
        }
        Write-Host '  0. 手动输入其他路径'
        while ($true) {
            $answer = Read-Host '选择编号 [1]'
            if ($answer -eq '') { return $found[0] }
            $number = 0
            if ([int]::TryParse($answer, [ref]$number)) {
                if ($number -eq 0) { break }
                if ($number -ge 1 -and $number -le $found.Count) { return $found[$number - 1] }
            }
            Write-Host '请输入列表中的编号。'
        }
    }
    while ($true) {
        $answer = Read-Host '输入 PotPlayer 安装目录或 64 位 exe 路径，直接回车退出'
        if ([string]::IsNullOrWhiteSpace($answer)) { return }
        $verified = Resolve-PlayerDirectory $answer
        if ($verified) { return $verified }
        Write-Host '此路径中找不到 PotPlayerMini64.exe 或 PotPlayer64.exe。'
    }
}

function Test-TargetWriteAccess([string]$Directory) {
    $parents = foreach ($relative in @($statistics, 'Extension\Lib')) {
        $parent = Join-Path $Directory $relative
        while (-not (Test-Path -LiteralPath $parent -PathType Container)) {
            $parent = Split-Path -LiteralPath $parent
        }
        $parent
    }
    foreach ($parent in $parents | Select-Object -Unique) {
        $probe = Join-Path $parent ('.fnsync-' + [guid]::NewGuid().ToString('N') + '.tmp')
        try {
            $stream = [IO.FileStream]::new($probe, [IO.FileMode]::CreateNew, [IO.FileAccess]::Write, [IO.FileShare]::None, 4096, [IO.FileOptions]::DeleteOnClose)
            $stream.Dispose()
        } catch {
            if ($_.Exception.GetBaseException() -is [UnauthorizedAccessException]) { return $false }
            throw
        }
    }
    return $true
}

function Read-Default([string]$Prompt, [string]$Default) {
    $label = if ($Default) { "$Prompt [$Default]" } else { $Prompt }
    $value = (Read-Host $label).Trim()
    if ($value) { return $value }
    return $Default
}

function Read-FnSyncSettings($Existing) {
    $url = [string]$Existing.server_url
    while ($true) {
        $url = (Read-Default '飞牛影视 HTTPS 地址（例如 https://nas.example.com:5667）' $url).TrimEnd('/')
        $parsed = $null
        if ($url -cmatch '^https://[A-Za-z0-9.-]+(?::[0-9]{1,5})?$' -and
            [Uri]::TryCreate($url, [UriKind]::Absolute, [ref]$parsed) -and $parsed.Port -gt 0) { break }
        Write-Host '请输入可在浏览器打开的 HTTPS 域名地址，可带端口。'
    }

    do { $username = Read-Default '飞牛影视账号' $Existing.username } while (-not $username)

    $prefix = if ($Existing.source_prefix) { [string]$Existing.source_prefix } else { 'Z:\' }
    while ($true) {
        $prefix = (Read-Default '视频路径前缀（盘符路径或 SMB 共享路径）' $prefix).Replace('/', '\')
        if ($prefix -match '^[A-Za-z]:$') { $prefix += '\' }
        if ($prefix -match '^(?:[A-Za-z]:\\|\\\\[^\\]+\\[^\\]+(?:\\|$))') { break }
        Write-Host '请输入 Z:\、Z:\影视 或 \\NAS\影视 这样的路径。'
    }
    $prefix = $prefix.TrimEnd('\') + '\'

    do {
        $nasRoot = Read-Default 'NAS 上对应的绝对目录（可留空，输入 - 清空）' $Existing.nas_root
        if ($nasRoot -eq '-') { $nasRoot = '' }
    } while ($nasRoot -and -not $nasRoot.StartsWith('/'))

    $defaultMode = if ($Existing.dry_run -eq $true) { '2' } else { '1' }
    do {
        $mode = Read-Default '模式（1 正式同步，2 预览并显示调试日志）' $defaultMode
    } while ($mode -notin @('1', '2'))
    $preview = $mode -eq '2'

    Write-Host '密码输入时不会显示，并保存在 PotPlayer 安装目录下的 FnSync.json 中。'
    do {
        $password = Read-Host '飞牛影视密码（原始密码）' -AsSecureString
        if ($password.Length -eq 0) { $password.Dispose(); $password = $null }
    } while ($null -eq $password)
    try {
        [ordered]@{
            server_url = $url
            username = $username
            password = [System.Net.NetworkCredential]::new('', $password).Password
            source_prefix = $prefix
            nas_root = $nasRoot
            dry_run = $preview
            debug = $preview
            restore_remote = ($Existing.restore_remote -ne $false)
            sync_on_seek = ($Existing.sync_on_seek -ne $false)
        } | ConvertTo-Json -Depth 4
    } finally {
        $password.Dispose()
    }
}

function Write-InstallFile([string]$Destination, [byte[]]$Bytes) {
    $parent = Split-Path -LiteralPath $Destination
    [void][IO.Directory]::CreateDirectory($parent)
    $temporary = Join-Path $parent ('.fnsync-' + [guid]::NewGuid().ToString('N') + '.tmp')
    try {
        [IO.File]::WriteAllBytes($temporary, $Bytes)
        if ([IO.File]::Exists($Destination)) {
            [IO.File]::Replace($temporary, $Destination, [NullString]::Value)
        } else {
            [IO.File]::Move($temporary, $Destination)
        }
    } finally {
        if ([IO.File]::Exists($temporary)) { [IO.File]::Delete($temporary) }
    }
}

try {
    $player = Select-PlayerDirectory
    if (-not $player) { exit 0 }
    foreach ($relative in $files) {
        if (-not (Test-Path -LiteralPath (Join-Path $PSScriptRoot $relative) -PathType Leaf)) {
            throw "安装包缺少 $relative。请完整解压仓库后重新运行。"
        }
    }
    if (Get-Process -Name PotPlayerMini64,PotPlayer64 -ErrorAction SilentlyContinue) {
        Write-Host '请完全退出 PotPlayer（包括托盘中的进程），然后回到这里。'
        [void](Read-Host '关闭后按回车继续')
        if (Get-Process -Name PotPlayerMini64,PotPlayer64 -ErrorAction SilentlyContinue) {
            throw 'PotPlayer 仍在运行。退出后请重新运行安装脚本。'
        }
    }

    if (-not (Test-TargetWriteAccess $player)) {
        $principal = [Security.Principal.WindowsPrincipal]::new([Security.Principal.WindowsIdentity]::GetCurrent())
        if ($principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
            throw "无法写入 $player。请检查目录权限。"
        }
        Write-Host '该目录需要管理员权限，请在 Windows 提示框中允许此次安装。'
        $scriptArg = $PSCommandPath.Replace("'", "''")
        $playerArg = $player.Replace("'", "''")
        $command = "& '$scriptArg' -PotPlayerDirectory '$playerArg'"
        $encoded = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($command))
        $arguments = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-EncodedCommand', $encoded)
        $admin = Start-Process -FilePath (Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe') -Verb RunAs -Wait -PassThru -ArgumentList $arguments
        if ($admin.ExitCode -ne 0) { throw '管理员安装窗口返回失败。请检查该窗口中的错误信息。' }
        Write-Host '安装完成。请打开 PotPlayer，在 F5 → 扩展功能 → 播放统计中勾选 FnSync。'
        exit 0
    }

    $config = Join-Path $player "$statistics\FnSync.json"
    $configExists = Test-Path -LiteralPath $config -PathType Leaf
    $configText = $null
    Write-Host "安装位置：$player"
    if (-not $configExists -or (Read-Host '已存在 FnSync.json，重新填写并替换？ [y/N]') -match '^(y|yes)$') {
        $existing = $null
        if ($configExists) {
            try { $existing = Get-Content -LiteralPath $config -Raw -Encoding UTF8 | ConvertFrom-Json }
            catch { Write-Host '现有配置无法读取，下面会重新填写。' }
        }
        $configText = Read-FnSyncSettings $existing
    }

    foreach ($relative in $files) {
        $content = [IO.File]::ReadAllBytes((Join-Path $PSScriptRoot $relative))
        Write-InstallFile (Join-Path $player $relative) $content
    }
    if ($null -ne $configText) {
        $configBytes = [Text.Encoding]::UTF8.GetBytes($configText + [Environment]::NewLine)
        Write-InstallFile $config $configBytes
    }

    Write-Host '安装完成。请打开 PotPlayer，在 F5 → 扩展功能 → 播放统计中勾选 FnSync。'
    Write-Host "配置文件：$config"
    exit 0
} catch {
    Write-Host ('安装未完成：' + $_.Exception.Message) -ForegroundColor Red
    exit 1
}
