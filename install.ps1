# Voice Context one-line installer for Windows (PowerShell).
# Automatically prepares a private portable Node.js 22 LTS runtime if Node.js 20+
# is not already installed, then launches `npx --yes voice-context`.
#
# Pure ASCII source (Japanese strings use JSON \uXXXX escapes) so `irm ... | iex`
# works reliably on Windows PowerShell 5.1 regardless of HTTP charset or BOM.
# Wrapped in `& { ... }` without `exit` so `iex` never closes the caller's window.
#
# Usage:
#   irm https://maaa2005.github.io/voice-context-support/install.ps1 | iex
#   $env:VOICE_CONTEXT_ARGS='status'; irm https://maaa2005.github.io/voice-context-support/install.ps1 | iex

& {
  $ErrorActionPreference = 'Stop'
  try {
    [Console]::OutputEncoding = [System.Text.Encoding]::UTF8
  } catch {
    # Ignore when no console handle is attached.
  }
  try {
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
  } catch {
    # Ignore on newer .NET runtimes where TLS 1.2/1.3 is system-managed.
  }

  $isJa = [System.Globalization.CultureInfo]::CurrentUICulture.Name -like 'ja*'

  function Decode-VcJa([string]$jsonLiteral) {
    return [string](ConvertFrom-Json $jsonLiteral)
  }

  function Write-VcInfo([string]$jaJson, [string]$en) {
    Write-Host ($(if ($isJa) { Decode-VcJa $jaJson } else { $en }))
  }

  function Fail-Vc([string]$jaJson, [string]$en, [string]$suffix = '') {
    $msg = if ($isJa) { (Decode-VcJa $jaJson) + $suffix } else { $en + $suffix }
    throw $msg
  }

  function Get-NodeMajor([string]$nodeExe) {
    try {
      $ver = (& $nodeExe -v 2>$null)
      if ($ver -match '^v(\d+)\.') {
        return [int]$Matches[1]
      }
    } catch {
      # Treat unreadable node binary as unusable.
    }
    return 0
  }

  function Get-WindowsNodeArch {
    try {
      $arch = [System.Runtime.InteropServices.RuntimeInformation]::OSArchitecture.ToString()
      if ($arch -eq 'Arm64') { return 'win-arm64' }
      if ($arch -eq 'X64') { return 'win-x64' }
    } catch {
      # Fall back to environment variable on older PowerShell 5.1 builds.
    }
    $envArch = $env:PROCESSOR_ARCHITECTURE
    if ($envArch -eq 'ARM64') { return 'win-arm64' }
    if ($envArch -eq 'AMD64') { return 'win-x64' }
    Fail-Vc '"\u672a\u5bfe\u5fdc\u306eCPU\u30a2\u30fc\u30ad\u30c6\u30af\u30c1\u30e3\u3067\u3059: "' 'Unsupported CPU architecture: ' $envArch
  }

  function Test-IsReparsePoint([string]$targetPath) {
    if (-not (Test-Path -LiteralPath $targetPath)) { return $false }
    $item = Get-Item -LiteralPath $targetPath -Force
    return [bool]($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint)
  }

  function Assert-ManagedPathsSafe([string]$root, [string]$nodeDir) {
    $checks = @(
      $root,
      $nodeDir,
      (Join-Path $nodeDir 'node.exe'),
      (Join-Path $nodeDir 'npx.cmd')
    )
    foreach ($candidate in $checks) {
      if (Test-IsReparsePoint $candidate) {
        $msg = if ($isJa) { $candidate + (Decode-VcJa '" \u304c\u30ea\u30f3\u30af\u306e\u305f\u3081\u4e2d\u6b62\u3057\u307e\u3057\u305f\u3002"') } else { 'Refusing to use linked path: ' + $candidate }
        throw $msg
      }
    }
  }

  if ([string]::IsNullOrWhiteSpace($env:USERPROFILE)) {
    Fail-Vc '"\u30e6\u30fc\u30b6\u30fc\u30d5\u30a9\u30eb\u30c0\uff08USERPROFILE\uff09\u304c\u898b\u3064\u304b\u308a\u307e\u305b\u3093\u3002"' 'USERPROFILE is not set.'
  }

  $runtimeRoot = Join-Path $env:USERPROFILE '.voice-context-runtime'
  $managedNodeDir = Join-Path $runtimeRoot 'node'
  $nodeBinDir = $null
  $npxPath = $null

  # 1. Reuse system Node.js >= 20 if both node and npx are available.
  $sysNode = Get-Command node.exe -ErrorAction SilentlyContinue
  $sysNpx = Get-Command npx.cmd -ErrorAction SilentlyContinue
  if ($sysNode -and $sysNpx -and (Get-NodeMajor $sysNode.Source) -ge 20) {
    $nodeBinDir = Split-Path -Parent $sysNode.Source
    $npxPath = $sysNpx.Source
  }

  # 2. Otherwise reuse our previously downloaded portable Node.js >= 20 (after link check).
  if (-not $nodeBinDir) {
    Assert-ManagedPathsSafe $runtimeRoot $managedNodeDir
    $managedNodeExe = Join-Path $managedNodeDir 'node.exe'
    $managedNpxCmd = Join-Path $managedNodeDir 'npx.cmd'
    if ((Test-Path -LiteralPath $managedNodeExe) -and (Test-Path -LiteralPath $managedNpxCmd)) {
      if ((Get-NodeMajor $managedNodeExe) -ge 20) {
        $nodeBinDir = $managedNodeDir
        $npxPath = $managedNpxCmd
      }
    }
  }

  # 3. Otherwise download official portable Node.js 22 LTS with SHA-256 verification.
  if (-not $nodeBinDir) {
    Assert-ManagedPathsSafe $runtimeRoot $managedNodeDir

    $nodeArch = Get-WindowsNodeArch
    $null = New-Item -ItemType Directory -Force -Path $runtimeRoot

    Write-VcInfo `
      '"Node.js \u304c\u5165\u3063\u3066\u3044\u306a\u3044\u305f\u3081\u3001\u81ea\u52d5\u3067\u6e96\u5099\u3057\u3066\u3044\u307e\u3059\uff08\u521d\u56de\u306e\u307f\u6570\u5341\u79d2\u304b\u304b\u308a\u307e\u3059\uff09..."' `
      'Node.js 20+ was not found. Preparing a private Node.js runtime (first time only)...'

    $baseUrl = 'https://nodejs.org/dist/latest-v22.x'
    $tmpDir = Join-Path $runtimeRoot ('.tmp-' + [Guid]::NewGuid().ToString('N'))
    $null = New-Item -ItemType Directory -Force -Path $tmpDir

    try {
      $shasumsResponse = Invoke-WebRequest -Uri "$baseUrl/SHASUMS256.txt" -UseBasicParsing
      $shasumsText = if ($shasumsResponse.Content -is [byte[]]) {
        [System.Text.Encoding]::UTF8.GetString($shasumsResponse.Content)
      } else {
        [string]$shasumsResponse.Content
      }

      $pattern = "^([0-9a-fA-F]{64})\s+(node-v22\.\d+\.\d+-$([Regex]::Escape($nodeArch))\.zip)$"
      $expectedSha = $null
      $zipName = $null
      foreach ($line in ($shasumsText -split "`r?`n")) {
        if ($line -match $pattern) {
          $expectedSha = $Matches[1].ToLowerInvariant()
          $zipName = $Matches[2]
          break
        }
      }
      if (-not $expectedSha -or -not $zipName) {
        Fail-Vc '"\u3053\u306eWindows\u5411\u3051\u306eNode.js\u30d1\u30c3\u30b1\u30fc\u30b8\u304c\u898b\u3064\u304b\u308a\u307e\u305b\u3093\u3067\u3057\u305f\u3002"' 'Could not find a matching Node.js package for ' $nodeArch
      }

      $zipPath = Join-Path $tmpDir $zipName
      Invoke-WebRequest -Uri "$baseUrl/$zipName" -OutFile $zipPath -UseBasicParsing

      $actualSha = (Get-FileHash -Algorithm SHA256 -LiteralPath $zipPath).Hash.ToLowerInvariant()
      if ($actualSha -ne $expectedSha) {
        Fail-Vc `
          '"\u30c0\u30a6\u30f3\u30ed\u30fc\u30c9\u3057\u305f\u30d5\u30a1\u30a4\u30eb\u306e\u691c\u8a3c\uff08SHA-256\uff09\u306b\u5931\u6557\u3057\u307e\u3057\u305f\u3002\u4e2d\u6b62\u3057\u307e\u3059\u3002"' `
          'SHA-256 verification failed for downloaded Node.js archive. Aborting.'
      }

      $extractDir = Join-Path $tmpDir 'extract'
      Expand-Archive -LiteralPath $zipPath -DestinationPath $extractDir -Force

      $extractedRoot = Join-Path $extractDir ($zipName -replace '\.zip$', '')
      if (-not (Test-Path -LiteralPath (Join-Path $extractedRoot 'node.exe')) -or -not (Test-Path -LiteralPath (Join-Path $extractedRoot 'npx.cmd'))) {
        Fail-Vc '"Node.js \u306e\u5c55\u958b\u306b\u5931\u6557\u3057\u307e\u3057\u305f\u3002"' 'Failed to extract Node.js runtime.'
      }

      if (Test-Path -LiteralPath $managedNodeDir) {
        Remove-Item -LiteralPath $managedNodeDir -Recurse -Force
      }
      Move-Item -LiteralPath $extractedRoot -Destination $managedNodeDir

      $nodeBinDir = $managedNodeDir
      $npxPath = Join-Path $managedNodeDir 'npx.cmd'

      Write-VcInfo '"\u6e96\u5099\u304c\u3067\u304d\u307e\u3057\u305f\u3002Voice Context \u3092\u8d77\u52d5\u3057\u307e\u3059..."' 'Runtime ready. Starting Voice Context...'
    } finally {
      if (Test-Path -LiteralPath $tmpDir) {
        Remove-Item -LiteralPath $tmpDir -Recurse -Force -ErrorAction SilentlyContinue
      }
    }
  }

  $extraArgs = @()
  if (-not [string]::IsNullOrWhiteSpace($env:VOICE_CONTEXT_ARGS)) {
    $extraArgs = @($env:VOICE_CONTEXT_ARGS -split '\s+' | Where-Object { $_ -ne '' })
  }

  # Run from USERPROFILE against the official npm registry so local project files or .npmrc are never picked up.
  $prevPath = $env:PATH
  Push-Location -LiteralPath $env:USERPROFILE
  try {
    $env:PATH = "$nodeBinDir;$prevPath"
    & $npxPath --yes --registry=https://registry.npmjs.org voice-context @extraArgs
  } finally {
    $env:PATH = $prevPath
    Pop-Location
  }
}
