# Exercise only the development payload copy helpers, without loading any
# Autodesk binaries, starting a process or touching the installed manifests.
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2.0
$root = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$scriptPath = Join-Path $root 'eng\Start-RevitProjectSession.ps1'
$tokens = $null
$errors = $null
$ast = [Management.Automation.Language.Parser]::ParseFile($scriptPath, [ref]$tokens, [ref]$errors)
if ($errors.Count) { throw $errors[0].Message }
foreach ($name in 'Assert-ProjectSessionPath', 'Copy-SessionComposer', 'Copy-SessionPdfRuntime') {
    $function = $ast.Find({
        param($node)
        $node -is [Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq $name
    }, $false)
    if (-not $function) { throw "Missing project session helper $name" }
    . ([scriptblock]::Create($function.Extent.Text))
}
if ($ast.Extent.Text -notmatch '(?m)^Copy-SessionPdfRuntime \$source \$run\s*$') {
    throw 'The development launcher does not stage the layered PDF runtime.'
}
$temp = [IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd('\')
$fixture = Join-Path $temp ('bim-project-pdf-' + [Guid]::NewGuid().ToString('N'))
$source = Join-Path $fixture 'source'
$dest = Join-Path $fixture 'isolated'
$payload = @('BimBridge.LayeredPdf.Core.dll', 'Composer\BimBridge.LayeredPdf.Composer.exe',
        'Composer\fr\resources.dll', 'Composer\PDFsharp-LICENSE.txt')
try {
    [void][IO.Directory]::CreateDirectory((Join-Path $source 'Composer\fr'))
    [void][IO.Directory]::CreateDirectory($dest)
    foreach ($file in $payload + @('Composer\debug.pdb')) {
        [IO.File]::WriteAllText((Join-Path $source $file), $file)
    }
    Copy-SessionPdfRuntime $source $dest
    foreach ($file in $payload) {
        if ([IO.File]::ReadAllText((Join-Path $dest $file)) -cne $file) { throw "Missing or changed $file" }
    }
    if (Test-Path -LiteralPath (Join-Path $dest 'Composer\debug.pdb')) { throw 'Debug symbols copied' }
    $refused = $false
    try { Copy-SessionPdfRuntime $source $dest } catch [IO.IOException] { $refused = $true }
    if (-not $refused) { throw 'Deployment overwrote an existing file' }
    Remove-Item -LiteralPath (Join-Path $source 'Composer\PDFsharp-LICENSE.txt')
    $refused = $false
    try { Copy-SessionPdfRuntime $source $dest } catch { $refused = $_.Exception.Message.Contains('PDFsharp-LICENSE.txt') }
    if (-not $refused) { throw 'Missing composer license was accepted' }
    Write-Host 'PASS isolated project session PDF payload, no overwrite and required notices'
} finally {
    if ((Split-Path -Parent $fixture) -ne $temp -or (Get-Item -LiteralPath $fixture -Force).LinkType) {
        throw 'Unsafe fixture path'
    }
    foreach ($dir in $source, $dest) {
        Assert-ProjectSessionPath $dir
        foreach ($file in $payload + @('Composer\debug.pdb')) {
            $candidate = Join-Path $dir $file
            Assert-ProjectSessionPath $candidate
            [IO.File]::Delete($candidate)
        }
        foreach ($path in (Join-Path $dir 'Composer\fr'), (Join-Path $dir 'Composer'), $dir) {
            if ([IO.Directory]::Exists($path)) { [IO.Directory]::Delete($path) }
        }
    }
    [IO.Directory]::Delete($fixture)
}
