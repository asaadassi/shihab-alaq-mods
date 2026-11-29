# Publishes the store: signs the catalog.json of the build waiting in the "store-next" branch (made by CI) with the
# Shihab publisher key, on the publisher's computer (the key never leaves it), then makes that signed build the
# "store" branch the app reads. Checks every file the catalog names against its SHA-256 first.
# Usage (from this repository):
#   powershell -ExecutionPolicy Bypass -File scripts\Sign-Catalog.ps1 -SigningKey D:\CodeLab\ShihabStudio\keys\shihab-update-signing.pem
param(
    [Parameter(Mandatory)][string]$SigningKey,
    [string]$Signer
)
$ErrorActionPreference = "Stop"
# $PSScriptRoot is empty in parameter defaults on Windows PowerShell 5.1
if (-not $Signer) { $Signer = Join-Path $PSScriptRoot "..\..\ShihabShared\tools\Shihab.UpdateSigner" }
if (-not (Test-Path $SigningKey)) { throw "Signing key not found: $SigningKey" }
$root = Split-Path $PSScriptRoot -Parent
$work = Join-Path $root ".store"
if (Test-Path $work) { git -C $root worktree remove --force $work }
git -C $root fetch origin store main
if ($LASTEXITCODE -ne 0) { throw "git fetch failed" }
git -C $root fetch origin store-next
if ($LASTEXITCODE -ne 0) { throw "No store-next branch: the store is built by CI on a push to main" }
# "store" is "store-next" plus its signature once published: nothing new to sign
git -C $root merge-base --is-ancestor origin/store-next origin/store
if ($LASTEXITCODE -eq 0) { Write-Host "The store is already the latest build, signed. Nothing to do."; exit 0 }
$published = (git -C $root rev-parse origin/store).Trim()
# The commit needs an author: where git has none set, the author of the latest change to the mods
if (-not (git -C $root config user.email)) {
    $env:GIT_AUTHOR_NAME = $env:GIT_COMMITTER_NAME = (git -C $root log -1 --format=%an origin/main).Trim()
    $env:GIT_AUTHOR_EMAIL = $env:GIT_COMMITTER_EMAIL = (git -C $root log -1 --format=%ae origin/main).Trim()
}
# Byte for byte, as hashed in the catalog: no line ending conversion even where core.autocrlf is on
git -C $root -c core.autocrlf=false worktree add $work origin/store-next --detach
try {
    $catalog = Get-Content (Join-Path $work "catalog.json") -Raw -Encoding UTF8 | ConvertFrom-Json
    if ($catalog.format -ne 1) { throw "Unexpected catalog format $($catalog.format)" }
    foreach ($m in $catalog.mods) {
        $files = @($m.source) + @($m.binaries.PSObject.Properties | ForEach-Object { $_.Value })
        foreach ($f in $files) {
            $p = Join-Path $work $f.path
            $h = (Get-FileHash $p -Algorithm SHA256).Hash.ToLowerInvariant()
            if ($h -ne $f.sha256.ToLowerInvariant()) { throw "$($f.path): SHA-256 doesn't match the catalog" }
        }
        Write-Host "ok  $($m.id) $($m.version)"
    }
    & dotnet run -c Release --project $Signer -- sign $SigningKey (Join-Path $work "catalog.json")
    if ($LASTEXITCODE -ne 0) { throw "Signing failed" }
    git -C $work add catalog.json.sig
    git -C $work commit -m "Sign catalog.json"
    if ($LASTEXITCODE -ne 0) { throw "git commit failed" }
    # Replaces the published store only if it is still the one fetched above
    git -C $work push "--force-with-lease=store:$published" origin HEAD:store
    if ($LASTEXITCODE -ne 0) { throw "git push failed" }
    Write-Host "Signed and published."
}
finally {
    git -C $root worktree remove --force $work
}
