<#
  Uploads the pages of rtdalia.com that hold the reservation form over FTPS. Asks only
  for the FTP password.

  Run: double-click tools\upload-site.cmd
   or: powershell -ExecutionPolicy Bypass -File tools\upload-site.ps1

  It is careful with a live site that may have been changed by hand:
  - every file is first downloaded and compared with the copy in this folder;
    a file that is already the same is left alone;
  - a file that differs is replaced only if the copy on the server is a version
    this repository knows (some earlier commit of the same file). A copy the
    repository has never seen stops the upload: it may hold work that is not
    here. -Force replaces it all the same;
  - the copies that are replaced are saved first, in
    site-backup-DATE-TIME next to this repository, and the list of files is
    shown and confirmed before anything is sent. -Check stops after the list;
  - every uploaded file is read back and compared;
  - afterwards the site itself is asked: the pages must answer. If they do not,
    the saved copies are put back by themselves.

  Text files are compared without regard to Windows or Unix line endings.
  The login goes over TLS; the files travel with only the control channel
  encrypted, because this host cuts larger uploads on an encrypted data
  channel. None of these files holds a secret.
#>
param(
    [string[]]$Files = @('index.html', 'reserve.html'),
    [string[]]$Dirs = @('public_html', 'rtdalia.com', 'www'), # the first one that holds the pages
    [string]$HostName = 'ftp.rtdalia.com',
    [string]$Site = 'https://rtdalia.com',
    [switch]$Check, [switch]$Force
)

$ErrorActionPreference = 'Stop'
try { [Console]::OutputEncoding = [Text.Encoding]::UTF8 } catch { }
$OutputEncoding = New-Object System.Text.UTF8Encoding($false)
try { [Console]::InputEncoding = New-Object System.Text.UTF8Encoding($false) } catch { }

$Repo = Split-Path -Parent $PSScriptRoot
# "-Files a.php,b.html" arrives as one piece of text when the script is run with -File
$Files = @($Files | ForEach-Object { $_ -split ',' } | ForEach-Object { $_.Trim() } | Where-Object { $_ })
$FtpHost = $HostName
$FtpDir = ''
$Sub = 'dalia-site' # the folder of the site in this repository
$FtpUser = 'chocho@rtdalia.com'

function Step([string]$t) { Write-Host ''; Write-Host "== $t" -ForegroundColor Cyan }
function Ok([string]$t) { Write-Host "   [OK] $t" -ForegroundColor Green }
function Warn([string]$t) { Write-Host "   [!] $t" -ForegroundColor Yellow }
function Info([string]$t) { Write-Host "   $t" -ForegroundColor Gray }
function Stop-With([string]$t) { Write-Host ''; Write-Host "[X] $t" -ForegroundColor Red; exit 1 }

function AskSecret([string]$prompt) {
    while ($true) {
        $s = Read-Host "   $prompt" -AsSecureString
        $b = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($s)
        try { $v = [Runtime.InteropServices.Marshal]::PtrToStringBSTR($b) }
        finally { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($b) }
        if ($v) { return $v }
    }
}
function AskYes([string]$prompt, [bool]$default = $true) {
    $hint = if ($default) { '[Y/n]' } else { '[y/N]' }
    $v = (Read-Host "   $prompt $hint").Trim().ToLower()
    if ($v -eq '') { return $default }
    return @('y', 'yes', 'd', 'da') -contains $v
}
function New-TempFile([string]$ext = '.tmp') { return Join-Path ([IO.Path]::GetTempPath()) ('site-' + [Guid]::NewGuid().ToString('N') + $ext) }

# curl reads the login from stdin (-K -), so the password never shows in the
# process list. Returns curl's exit code: 0 ok, 60 certificate, 67 wrong login,
# 78 or 9 no such file, 18 cut off.
function Invoke-Ftp([string[]]$curlArgs) {
    $login = ($script:FtpUser + ':' + $script:FtpPass) -replace '\\', '\\' -replace '"', '\"'
    ('user = "' + $login + '"') | & curl.exe -s --ftp-ssl-control --connect-timeout 25 -K - @curlArgs | Out-Null
    return $LASTEXITCODE
}
function Remote([string]$rel) { return "ftp://$($script:FtpHost):21/$($script:FtpDir)/$rel" }

# A file's fingerprint, without its carriage returns: the same text with
# Windows and with Unix line endings is the same file.
function File-Print([string]$path) {
    $latin = [Text.Encoding]::GetEncoding(28591) # one character per byte
    $bytes = $latin.GetBytes($latin.GetString([IO.File]::ReadAllBytes($path)).Replace("`r", ''))
    $sha = [Security.Cryptography.SHA1]::Create()
    return [Convert]::ToBase64String($sha.ComputeHash($bytes))
}
function Same-Bytes([string]$a, [string]$b) {
    if (-not (Test-Path $b)) { return $false }
    $sha = [Security.Cryptography.SHA1]::Create()
    return [Convert]::ToBase64String($sha.ComputeHash([IO.File]::ReadAllBytes($a))) -eq
        [Convert]::ToBase64String($sha.ComputeHash([IO.File]::ReadAllBytes($b)))
}
function Send-File([string]$localPath, [string]$rel) {
    for ($try = 1; $try -le 2; $try++) {
        $rc = Invoke-Ftp @('-T', $localPath, (Remote $rel))
        if ($rc -eq 0) {
            $back = New-TempFile
            try {
                $rc2 = Invoke-Ftp @('-o', $back, (Remote $rel))
                if ($rc2 -eq 0 -and (Same-Bytes $localPath $back)) { return 0 }
                $rc = if ($rc2 -ne 0) { $rc2 } else { 18 }
            } finally { Remove-Item $back -ErrorAction SilentlyContinue }
        }
    }
    return $rc
}

# '' when every uploaded page answers with the reservation form in it, otherwise what does not.
function Site-Problem {
    for ($try = 1; $try -le 3; $try++) {
        Start-Sleep -Seconds 2
        $bad = @()
        foreach ($rel in $Files) {
            $page = New-TempFile
            $code = (& curl.exe -s -o $page -w '%{http_code}' --connect-timeout 15 --max-time 30 "$Site/$rel") -join ''
            if ($code -ne '200') { $bad += "/$rel answers $code" }
            elseif (-not [IO.File]::ReadAllText($page).Contains('action=public_reservation')) { $bad += "/$rel has no reservation form" }
            Remove-Item $page -ErrorAction SilentlyContinue
        }
        if ($bad.Count -eq 0) { return '' }
    }
    return ($bad -join ', ')
}

# The commit whose version of $rel has this fingerprint, looking back through
# the file's history; '' when the repository has never held such a version.
function Known-Version([string]$rel, [string]$print) {
    $commits = @(& git -C $Repo log --format=%H -n 60 --all -- "$Sub/$rel" 2>$null)
    foreach ($commit in $commits) {
        $tmp = New-TempFile
        try {
            # through cmd, so the file's bytes are written as they are
            & cmd.exe /c "git -C `"$Repo`" show $commit`:`"$Sub/$rel`" > `"$tmp`" 2>nul"
            if ($LASTEXITCODE -eq 0 -and (Test-Path $tmp) -and ((File-Print $tmp) -eq $print)) {
                return ((& git -C $Repo log -1 --format='%h of %ad' --date=short $commit) -join '')
            }
        } finally { Remove-Item $tmp -ErrorAction SilentlyContinue }
    }
    return ''
}

# ======================================================================
Write-Host ''
Write-Host '  rtdalia.com - upload of the reservation form pages' -ForegroundColor White
Write-Host '  ------------------------------------------'
if (-not (Get-Command curl.exe -ErrorAction SilentlyContinue)) { Stop-With 'curl.exe was not found (it is part of Windows 10 and 11).' }
if (-not (Get-Command git -ErrorAction SilentlyContinue)) { Stop-With 'git was not found: it is needed to tell which version the server holds.' }
foreach ($rel in $Files) { if (-not (Test-Path (Join-Path (Join-Path $Repo $Sub) $rel))) { Stop-With "$rel is not in $Repo." } }

Step 'FTP login'
Info "Server: $FtpHost (port 21, explicit FTPS)    Username: $FtpUser"
$listing = New-TempFile
while ($true) {
    $FtpPass = AskSecret 'FTP password (typing stays hidden)'
    $rc = Invoke-Ftp @('-l', '-o', $listing, "ftp://${FtpHost}:21/")
    if ($rc -eq 60 -and $FtpHost -eq 'ftp.rtdalia.com') {
        Info 'The certificate is for the server name - switching to zagreb.superhosting.bg'
        $FtpHost = 'zagreb.superhosting.bg'
        $rc = Invoke-Ftp @('-l', '-o', $listing, "ftp://${FtpHost}:21/")
    }
    if ($rc -eq 0) { Ok "Logged in as $FtpUser"; break }
    if ($rc -eq 67) { Warn 'Wrong FTP password.'; continue }
    Remove-Item $listing -ErrorAction SilentlyContinue
    Stop-With "Could not open $FtpHost (curl error $rc). Nothing was uploaded."
}
Remove-Item $listing -ErrorAction SilentlyContinue
foreach ($d in $Dirs) {
    $FtpDir = $d
    $probe = New-TempFile
    $rc = Invoke-Ftp @('-o', $probe, (Remote $Files[0]))
    $found = ($rc -eq 0 -and (Test-Path $probe) -and [IO.File]::ReadAllText($probe).Contains('action=public_reservation'))
    Remove-Item $probe -ErrorAction SilentlyContinue
    if ($found) { break }
    $FtpDir = ''
}
if (-not $FtpDir) { Stop-With "The folder of rtdalia.com was not found on the server (tried $($Dirs -join ', ')). Nothing was uploaded." }
Ok "Folder on the server: $FtpDir"

Step 'Comparing with the server'
$stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
$backup = Join-Path (Split-Path -Parent $Repo) "site-backup-$stamp"
$todo = @()
$unknown = @()
foreach ($rel in $Files) {
    $local = Join-Path (Join-Path $Repo $Sub) $rel
    $live = New-TempFile '.live'
    $rc = Invoke-Ftp @('-o', $live, (Remote $rel))
    if ($rc -ne 0 -or -not (Test-Path $live)) { Stop-With "$rel could not be read from the server (curl error $rc). Nothing was uploaded." }
    $livePrint = File-Print $live
    if ($livePrint -eq (File-Print $local)) {
        Info "$rel  - the same on the server, left alone"
        Remove-Item $live -ErrorAction SilentlyContinue
        continue
    }
    $known = Known-Version $rel $livePrint
    if ($known) { Info "$rel  - differs; the server holds the version $known" }
    else { Warn "$rel  - differs, and the server's copy is NOT a version this repository knows"; $unknown += $rel }
    $todo += [pscustomobject]@{ Rel = $rel; Path = $local; Live = $live }
}

if ($todo.Count -eq 0) { Write-Host ''; Ok 'Everything is already on the server. Nothing to upload.'; exit 0 }
if ($unknown.Count -gt 0 -and -not $Force) {
    $todo | Where-Object { $_.Live } | ForEach-Object { Remove-Item $_.Live -ErrorAction SilentlyContinue }
    Stop-With ("The server's copy of " + ($unknown -join ', ') + ' was changed outside this repository. Nothing was uploaded. Look at it first; -Force replaces it all the same.')
}
Write-Host ''
Write-Host "   $($todo.Count) file(s) would be put on the server:" -ForegroundColor White
foreach ($t in $todo) { Write-Host "     $($t.Rel)" -ForegroundColor White }
if ($Check) {
    $todo | Where-Object { $_.Live } | ForEach-Object { Remove-Item $_.Live -ErrorAction SilentlyContinue }
    Write-Host ''; Info 'Check only (-Check): nothing was uploaded.'; exit 0
}
if (-not (AskYes 'Upload these files now?' $true)) {
    $todo | Where-Object { $_.Live } | ForEach-Object { Remove-Item $_.Live -ErrorAction SilentlyContinue }
    Stop-With 'Stopped. Nothing was uploaded.'
}

Step 'Uploading'
$replaced = @($todo | Where-Object { $_.Live })
if ($replaced.Count -gt 0) {
    New-Item -ItemType Directory -Path $backup -Force | Out-Null
    foreach ($t in $replaced) {
        $dest = Join-Path $backup $t.Rel
        New-Item -ItemType Directory -Path (Split-Path -Parent $dest) -Force | Out-Null
        Move-Item $t.Live $dest -Force
    }
    Info "The copies that are replaced were saved in $backup"
}
foreach ($t in $todo) {
    Write-Host ("   uploading  {0}" -f $t.Rel) -ForegroundColor Gray
    $rc = Send-File $t.Path $t.Rel
    if ($rc -ne 0) { Stop-With "$($t.Rel) did not arrive whole (curl error $rc). Run the script again; the earlier copies are in $backup." }
}
Ok "Uploaded and verified $($todo.Count) file(s)"

Step 'Checking the site'
$problem = Site-Problem
if ($problem) {
    Warn "The site is not right: $problem"
    if ($replaced.Count -gt 0) {
        Info 'Putting the earlier copies back'
        [array]::Reverse($replaced)
        foreach ($t in $replaced) {
            $rc = Send-File (Join-Path $backup $t.Rel) $t.Rel
            if ($rc -eq 0) { Info "restored  $($t.Rel)" } else { Warn "$($t.Rel) could NOT be put back (curl error $rc); it is in $backup" }
        }
        $still = Site-Problem
        if ($still) { Stop-With "The earlier files are back but the site still reports: $still" }
        Stop-With 'The earlier files are back and the site answers again. The new files are not live.'
    }
    Stop-With 'Nothing was replaced, so there is nothing to put back.'
}
Ok 'The pages answer, with the reservation form'
Write-Host ''
Write-Host "  Done: $Site" -ForegroundColor Green
