if ($global:__DotfilesProfileLoaded) { return }
$global:__DotfilesProfileLoaded = $true

[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$OutputEncoding = [System.Text.Encoding]::UTF8
if (-not $env:LANG) { $env:LANG = 'C.UTF-8' }

$wingetLinks = Join-Path $env:LOCALAPPDATA 'Microsoft\WinGet\Links'
if ((Test-Path $wingetLinks) -and ($env:Path -split ';') -notcontains $wingetLinks) {
  $env:Path += ";$wingetLinks"
}

$gnuBin = Join-Path $env:ProgramFiles 'Git\usr\bin'
if (-not (Test-Path -LiteralPath (Join-Path $gnuBin 'ls.exe'))) {
  $gitExe = Get-Command git.exe -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
  if ($gitExe) { $gnuBin = Join-Path (Split-Path (Split-Path $gitExe.Source)) 'usr\bin' }
}
if (Test-Path -LiteralPath (Join-Path $gnuBin 'ls.exe')) {
  if (($env:Path -split ';') -notcontains $gnuBin) { $env:Path += ";$gnuBin" }

  foreach ($a in 'ls', 'cat', 'cp', 'mv', 'rm', 'rmdir', 'diff', 'sort', 'curl', 'wget') {
    Remove-Item -Path "Alias:$a" -Force -ErrorAction SilentlyContinue
  }

  foreach ($n in 'find', 'sort') {
    Set-Item -Path "Function:global:$n" -Value ([scriptblock]::Create(
      "if (`$MyInvocation.ExpectingInput) { `$input | & '$gnuBin\$n.exe' @args } else { & '$gnuBin\$n.exe' @args }"))
  }
  Set-Item -Path 'Function:global:ls' -Value ([scriptblock]::Create("& '$gnuBin\ls.exe' --color=auto @args"))
  function global:l  { ls -alh @args }
  function global:ll { ls -alh @args }
  function global:la { ls -A @args }
}

$zoxideCmd = Get-Command zoxide -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
if ($zoxideCmd) {
  $zoxideCache = Join-Path $env:LOCALAPPDATA 'zoxide\init.ps1'
  if (-not (Test-Path -LiteralPath $zoxideCache) -or
      (Get-Item -LiteralPath $zoxideCache).LastWriteTimeUtc -lt (Get-Item -LiteralPath $zoxideCmd.Source).LastWriteTimeUtc) {
    New-Item -ItemType Directory -Force -Path (Split-Path $zoxideCache) | Out-Null
    [IO.File]::WriteAllText($zoxideCache, (& $zoxideCmd.Source init powershell | Out-String),
      (New-Object System.Text.UTF8Encoding($false)))
  }
  . $zoxideCache
}
