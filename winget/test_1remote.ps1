. "$PSScriptRoot\1remote.ps1"

$work = Join-Path ([IO.Path]::GetTempPath()) ([guid]::NewGuid())
New-Item -ItemType Directory -Path $work | Out-Null
try {
  $env:LOCALAPPDATA = $work
  $env:APPDATA = $work
  $dir = Join-Path $work 'Programs\1Remote'
  $exe = Join-Path $dir '1Remote.exe'
  $update = $true
  Install-OneRemote
  if (Test-Path $dir) { throw 'Update installed a missing app' }
  $update = $false
  New-Item -ItemType Directory -Path $dir | Out-Null
  Set-Content $exe 'external'
  Install-OneRemote
  if ((Get-Content $exe) -ne 'external' -or (Test-Path "$dir\.dotfiles-managed")) {
    throw 'Unmanaged installation modified'
  }

  $name = '1Remote-1.3.1-net10-x64-self-contained.zip'
  $archive = Join-Path $work $name
  $source = New-Item -ItemType Directory -Path "$work\source"
  Set-Content "$source\1Remote.exe" 'new'
  Set-Content "$source\1Remote.db" 'not user data'
  Set-Content "$dir\1Remote.db" 'connections'
  Set-Content "$dir\1Remote.json" 'profile'
  Add-Type -AssemblyName System.IO.Compression.FileSystem
  [IO.Compression.ZipFile]::CreateFromDirectory($source.FullName, $archive)
  $digest = "sha256:$((Get-FileHash $archive).Hash.ToLowerInvariant())"
  $release = @{
    tag_name = '1.3.1'
    assets = @(
      @{ name = '1Remote-1.3.1-net10-x64.recommended.zip' }
      @{ name = $name; digest = $digest; browser_download_url = "https://github.com/1Remote/1Remote/releases/download/1.3.1/$name" }
    )
  }
  $asset = Get-OneRemoteAsset $release
  if ($asset.name -ne $name) { throw 'Wrong release asset' }
  try {
    Set-OneRemoteBinary $archive "sha256:$('0' * 64)" $exe
    throw 'Bad digest accepted'
  } catch {
    if ($_.Exception.Message -notmatch 'SHA-256 mismatch') { throw }
  }
  if ((Get-Content $exe) -ne 'external') { throw 'Broken download replaced executable' }
  Set-OneRemoteBinary $archive $asset.digest $exe
  if ((Get-Content $exe) -ne 'new' -or (Get-Content "$dir\1Remote.db") -ne 'connections' -or
      (Get-Content "$dir\1Remote.json") -ne 'profile') { throw 'Update did not preserve user data' }
} finally {
  Remove-Item -LiteralPath $work -Recurse -Force
}
