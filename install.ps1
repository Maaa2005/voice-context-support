# Voice Context one-line installer for Windows (PowerShell).
# Automatically prepares a private portable Node.js 22 LTS runtime if Node.js 20+
# is not already installed, registers the `voice-context` command on the user PATH
# (%USERPROFILE%\.voice-context\bin), then launches `npx --yes voice-context`.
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

  # Tells running programs (Explorer, so that newly opened windows) that the user environment changed.
  function Send-VcEnvironmentChange {
    try {
      $signature = '[DllImport("user32.dll", SetLastError = true, CharSet = CharSet.Auto)] public static extern IntPtr SendMessageTimeout(IntPtr hWnd, uint Msg, UIntPtr wParam, string lParam, uint fuFlags, uint uTimeout, out UIntPtr lpdwResult);'
      try {
        Add-Type -Namespace VcNative -Name Broadcast -MemberDefinition $signature -ErrorAction Stop
      } catch {
        # Already added earlier in this session.
      }
      $result = [UIntPtr]::Zero
      # 0xFFFF = HWND_BROADCAST, 0x001A = WM_SETTINGCHANGE, 2 = SMTO_ABORTIFHUNG.
      [void][VcNative.Broadcast]::SendMessageTimeout([IntPtr]0xffff, 0x001A, [UIntPtr]::Zero, 'Environment', 2, 5000, [ref]$result)
    } catch {
      # New windows still see the change after the next sign-in.
    }
  }

  # Adds a folder to the user PATH once. The stored value is read as it is (with any %VAR% left
  # unexpanded) and written back with its own type, so existing entries are never flattened.
  # Returns $true when something was added.
  function Add-VcUserPath([string]$directory) {
    $normalize = { param([string]$entry) ([Environment]::ExpandEnvironmentVariables($entry.Trim())).TrimEnd('\').ToLowerInvariant() }
    $wanted = & $normalize $directory
    $key = [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey('Environment', $true)
    if ($null -eq $key) { throw 'cannot open the user environment' }
    try {
      $raw = [string]$key.GetValue('Path', '', [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)
      $kind = [Microsoft.Win32.RegistryValueKind]::ExpandString
      if ($null -ne $key.GetValue('Path', $null)) { $kind = $key.GetValueKind('Path') }
      foreach ($entry in ($raw -split ';')) {
        if ($entry.Trim() -ne '' -and ((& $normalize $entry) -eq $wanted)) { return $false }
      }
      $updated = if ($raw.Trim() -eq '') { $directory } else { $raw.TrimEnd(';') + ';' + $directory }
      $key.SetValue('Path', $updated, $kind)
    } finally {
      $key.Close()
    }
    return $true
  }

  # Writes %USERPROFILE%\.voice-context\bin\voice-context.cmd and puts that folder on the user PATH.
  # It uses the private Node.js runtime when present, else any Node.js 20+ on PATH. Plain ASCII with
  # CRLF line ends (Out-File would write UTF-16, which cmd cannot read).
  function Register-VcCommand([string]$commandDir) {
    $stateDir = Split-Path -Parent $commandDir
    $cmdPath = Join-Path $commandDir 'voice-context.cmd'
    foreach ($candidate in @($stateDir, $commandDir, $cmdPath)) {
      if (Test-IsReparsePoint $candidate) { throw ('linked path: ' + $candidate) }
    }
    $null = New-Item -ItemType Directory -Force -Path $commandDir
    $lines = @(
      '@echo off',
      'setlocal DisableDelayedExpansion',
      'rem voice-context command, written by the Voice Context installer.',
      'rem node.exe runs npm''s npx-cli.js directly: no "call", so % and ^ in arguments stay as typed.',
      'set "VC_NODE_EXE="',
      'set "VC_CLI="',
      'set "VC_NODE_DIR=%USERPROFILE%\.voice-context-runtime\node"',
      'if exist "%VC_NODE_DIR%\node.exe" if exist "%VC_NODE_DIR%\node_modules\npm\bin\npx-cli.js" goto private',
      'rem No private runtime: find node.exe from the system folder (a cmd search starts in the current folder).',
      'pushd "%SystemRoot%\System32"',
      'for /f "delims=" %%I in (''where node.exe 2^>nul'') do if not defined VC_NODE_EXE set "VC_NODE_EXE=%%I"',
      'popd',
      'if not defined VC_NODE_EXE goto missing',
      'for %%J in ("%VC_NODE_EXE%") do set "VC_CLI=%%~dpJnode_modules\npm\bin\npx-cli.js"',
      'if exist "%VC_CLI%" goto run',
      ':missing',
      'echo voice-context: Node.js 20 or newer was not found. Run the installer again: irm https://maaa2005.github.io/voice-context-support/install.ps1 ^| iex',
      'exit /b 1',
      ':private',
      'set "VC_NODE_EXE=%VC_NODE_DIR%\node.exe"',
      'set "VC_CLI=%VC_NODE_DIR%\node_modules\npm\bin\npx-cli.js"',
      ':run',
      'pushd "%USERPROFILE%"',
      '"%VC_NODE_EXE%" "%VC_CLI%" --yes --registry=https://registry.npmjs.org voice-context %*',
      'set "VC_EXIT=%ERRORLEVEL%"',
      'popd',
      'endlocal & exit /b %VC_EXIT%'
    )
    $content = ($lines -join "`r`n") + "`r`n"
    $tmpPath = Join-Path $commandDir ('.voice-context-' + [Guid]::NewGuid().ToString('N') + '.tmp')
    try {
      [System.IO.File]::WriteAllText($tmpPath, $content, [System.Text.Encoding]::ASCII)
      Move-Item -LiteralPath $tmpPath -Destination $cmdPath -Force
    } finally {
      if (Test-Path -LiteralPath $tmpPath) { Remove-Item -LiteralPath $tmpPath -Force -ErrorAction SilentlyContinue }
    }
    if (Add-VcUserPath $commandDir) { Send-VcEnvironmentChange }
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

  # 4. Register the `voice-context` command so it also works from a new window without typing `npx`.
  # Optional: a failure only prints a note and never stops the installation.
  $commandDir = Join-Path (Join-Path $env:USERPROFILE '.voice-context') 'bin'
  $commandRegistered = $false
  try {
    Register-VcCommand $commandDir
    $commandRegistered = $true
  } catch {
    Write-VcInfo `
      '"\u30e1\u30e2: voice-context \u30b3\u30de\u30f3\u30c9\u306e\u767b\u9332\u306f\u3067\u304d\u307e\u305b\u3093\u3067\u3057\u305f\uff08\u30a4\u30f3\u30b9\u30c8\u30fc\u30eb\u306f\u7d9a\u3051\u307e\u3059\uff09\u3002\u5f8c\u3067 npx voice-context \u3068\u5165\u529b\u3057\u3066\u3082\u540c\u3058\u3067\u3059\u3002"' `
      'Note: could not register the voice-context command (the installation continues). npx voice-context works the same.'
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

  if ($commandRegistered) {
    # The window that ran this script can use the command right away.
    if (-not (($env:PATH -split ';') -contains $commandDir)) { $env:PATH = "$commandDir;$env:PATH" }
    Write-VcInfo `
      '"\u6b21\u56de\u304b\u3089: \u65b0\u3057\u304f\u958b\u3044\u305f PowerShell / \u30b3\u30de\u30f3\u30c9 \u30d7\u30ed\u30f3\u30d7\u30c8\u3067\u300cvoice-context status\u300d\u300cvoice-context pair\u300d\u306a\u3069\u304c\u4f7f\u3048\u307e\u3059\uff08\u3059\u3067\u306b\u958b\u3044\u3066\u3044\u308b\u7a93\u306f\u3001\u958b\u304d\u76f4\u3057\u3066\u304f\u3060\u3055\u3044\uff09\u3002"' `
      'From now on: in a newly opened PowerShell or Command Prompt window, use "voice-context status", "voice-context pair" and so on (reopen windows that are already open).'
  }
}
