# Installs the LayOut connector (layout-mcp) and registers it with Claude Desktop,
# Claude Code, and Codex. Run Setup-Claude or Setup-Codex first: this uses the uv they install.
# Usage: powershell -NoProfile -ExecutionPolicy Bypass -File setup\layout\Setup.ps1
$ErrorActionPreference = 'Stop'
try {
    $uv = Join-Path $env:USERPROFILE '.local\bin\uv.exe'
    if (-not (Test-Path -LiteralPath $uv)) {
        $cmd = Get-Command uv -ErrorAction SilentlyContinue
        if ($cmd) { $uv = $cmd.Source } else { throw 'uv not found. Run Setup-Claude.exe or Setup-Codex.exe first.' }
    }
    # From a clone of the repo, install that copy; otherwise install from GitHub.
    $local = Join-Path $PSScriptRoot '..\..\layout\pyproject.toml'
    if (Test-Path -LiteralPath $local) {
        $source = (Resolve-Path (Join-Path $PSScriptRoot '..\..\layout')).Path
    } else {
        $source = 'git+https://github.com/itsleighton/Sketchup-MCP-for-Codex-and-Claude#subdirectory=layout'
    }
    Write-Host "Installing layout-mcp from $source"
    & $uv tool install --force --python 3.12 $source
    if ($LASTEXITCODE -ne 0) { throw 'Installing layout-mcp failed. Quit Claude and Codex (tray > Quit) and try again.' }
    $exe = Join-Path $env:USERPROFILE '.local\bin\layout-mcp.exe'
    if (-not (Test-Path -LiteralPath $exe)) { throw "layout-mcp.exe not found at $exe" }
    & $exe register
    if ($LASTEXITCODE -ne 0) { throw 'Registering layout-mcp failed.' }
    Write-Host 'Setup complete.'
} catch {
    Write-Host ('FAILED: ' + $_.Exception.Message) -ForegroundColor Red
    exit 1
}
