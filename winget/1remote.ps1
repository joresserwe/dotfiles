param([switch]$Update, [switch]$ReleaseFromStdin)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'

function Get-OneRemoteAsset($Release) {
  $tag = $Release.tag_name
  if ($Release.draft -or $Release.prerelease -or $tag -notmatch '^\d+\.\d+(\.\d+){0,2}$') {
    throw '1Remote: invalid stable release'
  }
  $name = "1Remote-$tag-net10-x64-self-contained.zip"
  $asset = @($Release.assets | Where-Object name -eq $name)
  if ($asset.Count -ne 1 -or $asset[0].digest -notmatch '^sha256:[a-f0-9]{64}$' -or
      $asset[0].browser_download_url -ne "https://github.com/1Remote/1Remote/releases/download/$tag/$name") {
    throw '1Remote: expected a self-contained x64 release with a SHA-256 digest'
  }
  return $asset[0]
}

function Set-OneRemoteBinary($Archive, $Digest, $Destination) {
  if ("sha256:$((Get-FileHash -LiteralPath $Archive -Algorithm SHA256).Hash)" -ne $Digest) {
    throw '1Remote: SHA-256 mismatch'
  }
  Add-Type -AssemblyName System.IO.Compression.FileSystem
  $staged = "$Destination.$([guid]::NewGuid()).tmp"
  try {
    $zip = [IO.Compression.ZipFile]::OpenRead($Archive)
    try {
      $entry = $zip.GetEntry('1Remote.exe')
      if (!$entry -or !$entry.Length) { throw '1Remote.exe missing from archive' }
      [IO.Compression.ZipFileExtensions]::ExtractToFile($entry, $staged)
    } finally {
      $zip.Dispose()
    }
    if (Test-Path -LiteralPath $Destination) {
      [IO.File]::Replace($staged, $Destination, "$staged.bak")
    } else {
      [IO.File]::Move($staged, $Destination)
    }
  } finally {
    Remove-Item -LiteralPath $staged, "$staged.bak" -Force -ErrorAction SilentlyContinue
  }
}

function Install-OneRemote {
  $dir = Join-Path $env:LOCALAPPDATA 'Programs\1Remote'
  $exe = Join-Path $dir '1Remote.exe'
  $marker = Join-Path $dir '.dotfiles-managed'
  $shortcut = Join-Path $env:APPDATA 'Microsoft\Windows\Start Menu\Programs\1Remote.lnk'
  $managed = Test-Path -LiteralPath $marker -PathType Leaf
  $installed = Test-Path -LiteralPath $exe -PathType Leaf
  if ($Update -and (!$managed -or !$installed)) {
    Write-Host '1Remote: no dotfiles installation to update'
    return
  }
  if (!$managed -and ((Test-Path -LiteralPath $dir) -or (Test-Path -LiteralPath $shortcut) -or
      (Get-AppxPackage -Name '16536Shawn.V.Workshop.PRemoteM') -or
      (Get-Command 1Remote.exe -ErrorAction SilentlyContinue) -or
      (Get-StartApps | Where-Object Name -eq '1Remote') -or
      (Test-Path -LiteralPath "$env:ProgramFiles\1Remote\1Remote.exe"))) {
    Write-Host '1Remote: existing installation or directory left untouched'
    return
  }
  if (Get-Process -Name 1Remote -ErrorAction SilentlyContinue) {
    Write-Host '1Remote: running, close it before updating'
    return
  }
  if (!$installed -or $Update) {
    if (![Environment]::Is64BitOperatingSystem) { throw '1Remote requires x64 support' }
    $release = if ($ReleaseFromStdin) {
      [Console]::In.ReadToEnd() | ConvertFrom-Json
    } else {
      Invoke-RestMethod 'https://api.github.com/repos/1Remote/1Remote/releases/latest' -TimeoutSec 30
    }
    $asset = Get-OneRemoteAsset $release
    $version = [version]$release.tag_name
    if ($installed -and [version](Get-Item -LiteralPath $exe).VersionInfo.FileVersion -ge $version) {
      Write-Host "1Remote: already at $version or newer"
      return
    }
    $archive = [IO.Path]::GetTempFileName()
    try {
      Write-Host "1Remote: downloading $version"
      Invoke-WebRequest -UseBasicParsing -Uri $asset.browser_download_url -OutFile $archive -TimeoutSec 600
      if (!$managed) {
        New-Item -ItemType Directory -Path $dir | Out-Null
        New-Item -ItemType File -Path $marker | Out-Null
      }
      Set-OneRemoteBinary $archive $asset.digest $exe
      Write-Host "1Remote: installed $version"
    } finally {
      Remove-Item -LiteralPath $archive -Force -ErrorAction SilentlyContinue
    }
  }
  if (!(Test-Path -LiteralPath $shortcut)) {
    $link = (New-Object -ComObject WScript.Shell).CreateShortcut($shortcut)
    $link.TargetPath = $exe
    $link.WorkingDirectory = $dir
    $link.Save()
  }
}

if ($MyInvocation.InvocationName -ne '.') { Install-OneRemote }
