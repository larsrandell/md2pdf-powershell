#!/usr/bin/env pwsh
<#
.SYNOPSIS
    Convert markdown files to PDF or DOCX.

.DESCRIPTION
    Converts one or more markdown files to PDF (via Pandoc + Typst with GitHub styling)
    or DOCX (via Pandoc directly). PDF output requires both Pandoc (v3.2+) and Typst.
    DOCX output requires only Pandoc.

.PARAMETER InputPath
    Path to a markdown file or directory containing markdown files. Defaults
    to the current directory (non-recursive) if omitted.

.PARAMETER OutputPath
    Directory where output files will be saved. Defaults to the current
    directory (the same directory the script is run from).

.PARAMETER Format
    Output format: 'pdf' (default) or 'docx'.

.PARAMETER Recursive
    If specified and InputPath is a directory, process markdown files in subdirectories.

.PARAMETER Lang
    Document language, used for hyphenation (so long words wrap inside narrow
    table columns instead of overflowing them). Defaults to 'sv'.

.PARAMETER InstallTypst
    If specified, downloads and installs Typst if not already installed (PDF only).

.EXAMPLE
    .\md2pdf.ps1
    Convert every markdown file in the current directory to PDF.

.EXAMPLE
    .\md2pdf.ps1 -InputPath "README.md"
    Convert a single markdown file to PDF.

.EXAMPLE
    .\md2pdf.ps1 -InputPath "README.md" -Format docx
    Convert a single markdown file to DOCX.

.EXAMPLE
    .\md2pdf.ps1 -InputPath "./docs" -Recursive
    Convert all markdown files in the docs directory and subdirectories to PDF.

.EXAMPLE
    .\md2pdf.ps1 -InputPath "./docs" -OutputPath "./output" -Recursive
    Convert all markdown files to PDF with an explicit output directory.

.EXAMPLE
    .\md2pdf.ps1 -InputPath "./docs" -Format docx -Recursive
    Convert all markdown files in the docs directory and subdirectories to DOCX.

.EXAMPLE
    .\md2pdf.ps1 -InputPath "README.md" -Lang en
    Convert a single markdown file to PDF, using English hyphenation instead of Swedish.

.EXAMPLE
    .\md2pdf.ps1 -InstallTypst
    Install Typst before converting documents.
#>

[CmdletBinding()]
param(
    [Parameter(Mandatory=$false, Position=0)]
    [string]$InputPath = ".",

    [Parameter(Mandatory=$false)]
    [string]$OutputPath = ".",

    [Parameter(Mandatory=$false)]
    [ValidateSet('pdf', 'docx')]
    [string]$Format = "pdf",

    [Parameter(Mandatory=$false)]
    [switch]$Recursive,

    [Parameter(Mandatory=$false)]
    [string]$Lang = "sv",

    [Parameter(Mandatory=$false)]
    [switch]$InstallTypst
)

# Set error action preference
$ErrorActionPreference = "Stop"

# Folder this script lives in, so the Typst template and Lua filter can be
# found regardless of the caller's current directory.
$ScriptRoot = $PSScriptRoot
$LuaFilter = Join-Path $ScriptRoot "filters/break-long-tokens.lua"
$ReportTemplate = Join-Path $ScriptRoot "typst/report-template.typst"

# Runs a native executable via Start-Process with stdout/stderr explicitly
# redirected to temp files, and returns its exit code plus captured text.
#
# This exists because invoking typst.exe through PowerShell's normal
# capture syntax -- `(cmd) | Out-String`, `& cmd 2>&1`, etc. -- throws
# "Program 'typst.exe' failed to run: StandardOutputEncoding is only
# supported when standard output is redirected" in some real interactive
# console setups, on PowerShell 7.4. Both of those syntaxes were tried here
# and both still hit it (pandoc.exe, invoked the same ways, is unaffected).
# Start-Process manages the child process's streams directly via explicit
# file redirection, which sidesteps PowerShell's own native-command
# invocation handling -- and that handling is what the bug is in -- rather
# than depending on exactly how the call is written.
function Invoke-NativeCommand {
    param(
        [string]$FilePath,
        [string[]]$ArgumentList
    )
    $stdoutFile = [System.IO.Path]::GetTempFileName()
    $stderrFile = [System.IO.Path]::GetTempFileName()
    try {
        # Start-Process joins ArgumentList with spaces; quote each argument and
        # escape embedded quotes/trailing backslashes before it does so.
        $quotedArguments = foreach ($argument in $ArgumentList) {
            '"' + ($argument -replace '(\\*)"', '$1$1\"' -replace '(\\+)$', '$1$1') + '"'
        }
        $proc = Start-Process -FilePath $FilePath -ArgumentList $quotedArguments `
            -NoNewWindow -Wait -PassThru `
            -RedirectStandardOutput $stdoutFile -RedirectStandardError $stderrFile
        $outText = Get-Content $stdoutFile -Raw -Encoding UTF8 -ErrorAction SilentlyContinue
        $errText = Get-Content $stderrFile -Raw -Encoding UTF8 -ErrorAction SilentlyContinue
        [PSCustomObject]@{
            ExitCode = $proc.ExitCode
            Output   = "$outText$errText"
        }
    }
    finally {
        Remove-Item $stdoutFile, $stderrFile -Force -ErrorAction SilentlyContinue
    }
}

# Function to check if a command exists
function Test-CommandExists {
    param([string]$Command)
    try {
        $null = Get-Command $Command -ErrorAction Stop
        return $true
    }
    catch {
        return $false
    }
}

# Function to install Typst
function Install-Typst {
    Write-Host "Installing Typst..." -ForegroundColor Cyan

    $typstVersion = "v0.12.0"
    $arch = if ([System.Runtime.InteropServices.RuntimeInformation]::ProcessArchitecture -eq [System.Runtime.InteropServices.Architecture]::Arm64) { "aarch64" } else { "x86_64" }
    $platform = if ($IsWindows -or $env:OS -match "Windows") { "$arch-pc-windows-msvc" }
                elseif ($IsMacOS) { "$arch-apple-darwin" }
                elseif ($IsLinux) { "$arch-unknown-linux-musl" }
                else { "$arch-pc-windows-msvc" }

    $downloadUrl = "https://github.com/typst/typst/releases/download/$typstVersion/typst-$platform.zip"
    $tempZip = Join-Path $env:TEMP "typst.zip"
    $installDir = Join-Path $HOME ".typst"

    try {
        # Download Typst
        Write-Host "Downloading Typst $typstVersion..." -ForegroundColor Cyan
        Invoke-WebRequest -Uri $downloadUrl -OutFile $tempZip -UseBasicParsing

        # Create install directory
        if (-not (Test-Path $installDir)) {
            New-Item -ItemType Directory -Path $installDir -Force | Out-Null
        }

        # Extract
        Write-Host "Extracting..." -ForegroundColor Cyan
        Expand-Archive -Path $tempZip -DestinationPath $installDir -Force

        # Add to PATH
        $typstBin = Join-Path $installDir "typst-$platform"
        $currentPath = [Environment]::GetEnvironmentVariable("Path", "User")
        if ($currentPath -notlike "*$typstBin*") {
            [Environment]::SetEnvironmentVariable("Path", "$currentPath;$typstBin", "User")
            $env:Path = "$env:Path;$typstBin"
        }

        Write-Host "✓ Typst installed successfully to: $typstBin" -ForegroundColor Green
        Write-Host "  Please restart your terminal for PATH changes to take effect." -ForegroundColor Yellow

        Remove-Item $tempZip -Force
        return $true
    }
    catch {
        Write-Host "✗ Failed to install Typst: $_" -ForegroundColor Red
        return $false
    }
}

# Convert a single markdown file to PDF (via Typst) or DOCX (via Pandoc directly)
function Convert-MarkdownFile {
    param(
        [string]$MarkdownFile,
        [string]$OutputFile,
        [string]$OutputFormat
    )

    Write-Host "Converting: $MarkdownFile" -ForegroundColor Cyan

    if ($OutputFormat -eq 'docx') {
        try {
            $pandocOutput = & pandoc $MarkdownFile -o $OutputFile 2>&1
            if ($LASTEXITCODE -eq 0) {
                Write-Host "✓ Created: $OutputFile" -ForegroundColor Green
                return $true
            }
            else {
                Write-Host "✗ Failed to convert: $MarkdownFile" -ForegroundColor Red
                if ($pandocOutput) { Write-Host ($pandocOutput -join "`n") -ForegroundColor Red }
                return $false
            }
        }
        catch {
            Write-Host "✗ Failed to convert: $MarkdownFile" -ForegroundColor Red
            Write-Host "  Error: $_" -ForegroundColor Red
            return $false
        }
    }

    # PDF path: Markdown → Typst (with GitHub styling) → PDF
    # Place the .typ file next to the source markdown so Typst resolves relative
    # paths (images, includes) against the correct directory.
    $typstBaseName = [System.IO.Path]::GetFileNameWithoutExtension($OutputFile)
    $sourceDir = Split-Path $MarkdownFile -Parent
    $typstFile = Join-Path $sourceDir "._md2pdf_$typstBaseName.typ"

    try {
        # Step 1: Convert markdown to Typst (--standalone preserves YAML front
        # matter), using our own Typst template instead of Pandoc's bundled
        # default one.
        #
        # This used to work by letting Pandoc apply its own default template
        # (which defines a "conf()" helper) and then textually prepending our
        # GitHub-style styling to the front of the generated file. That broke
        # in two ways once checked against Typst 0.14+ and Pandoc 3.6:
        #   - conf()'s own font/justify setup always runs, silently
        #     overriding anything set before it -- so our fonts and
        #     "justify: false" were never actually applied.
        #   - With no "mainfont" metadata given, conf()'s font list defaults
        #     to empty, and setting an empty font list is a hard error on
        #     current Typst ("font fallback list must not be empty") -- so
        #     conversion failed outright, not just for wide tables.
        # Passing our own -Template (typst/report-template.typst) avoids
        # both: it sets fonts/justify/hyphenation once, directly, with
        # nothing else running afterwards to reset them.
        #
        # -M lang sets the document language for hyphenation (see the
        # template for why that plus --lua-filter together are what
        # actually stop table cells from overflowing); --lua-filter
        # rewrites long, unbreakable table-cell tokens (article numbers,
        # lot codes, dates) so they wrap inside their column instead of
        # overflowing it -- see filters/break-long-tokens.lua.
        $pandocOutput = & pandoc $MarkdownFile -o $typstFile -t typst --standalone `
            --template=$ReportTemplate `
            -M lang=$Lang `
            --lua-filter=$LuaFilter 2>&1

        if ($LASTEXITCODE -ne 0) {
            Write-Host "✗ Failed to convert markdown to Typst: $MarkdownFile" -ForegroundColor Red
            if ($pandocOutput) { Write-Host ($pandocOutput -join "`n") -ForegroundColor Red }
            return $false
        }

        # Step 2: Compile Typst to PDF. Via Invoke-NativeCommand, not a
        # plain `&` call -- see that function's definition for why: this
        # exact call (`& typst compile ... 2>&1`) is what originally hit
        # the PowerShell 7.4 "StandardOutputEncoding" bug on real hardware.
        $typstResult = Invoke-NativeCommand -FilePath "typst" -ArgumentList @("compile", $typstFile, $OutputFile)

        if ($typstResult.ExitCode -eq 0) {
            Remove-Item $typstFile -Force -ErrorAction SilentlyContinue
            Write-Host "✓ Created: $OutputFile" -ForegroundColor Green
            return $true
        }
        else {
            Write-Host "✗ Failed to compile Typst to PDF: $MarkdownFile" -ForegroundColor Red
            if ($typstResult.Output) { Write-Host $typstResult.Output -ForegroundColor Red }
            Write-Host "  Typst file saved at: $typstFile (for debugging)" -ForegroundColor Yellow
            return $false
        }
    }
    catch {
        Write-Host "✗ Failed to convert: $MarkdownFile" -ForegroundColor Red
        Write-Host "  Error: $_" -ForegroundColor Red
        return $false
    }
}

# Main script execution
Write-Host "=== Markdown Converter ===" -ForegroundColor Yellow
Write-Host ""

# Handle InstallTypst flag
if ($InstallTypst) {
    if (Install-Typst) {
        Write-Host ""
        Write-Host "Typst has been installed. Please restart your terminal and run the script again." -ForegroundColor Yellow
        exit 0
    }
    exit 1
}

# Check Pandoc (required for all formats)
if (-not (Test-CommandExists "pandoc")) {
    Write-Host "ERROR: pandoc is not installed or not in PATH" -ForegroundColor Red
    Write-Host "Please install pandoc from: https://pandoc.org/installing.html" -ForegroundColor Yellow
    exit 1
}

$pandocVersionRaw = (pandoc --version | Select-Object -First 1) -replace "pandoc ", ""

# Typst and pandoc 3.2+ are only required for PDF output
if ($Format -eq 'pdf') {
    $pandocVersionParsed = [version]($pandocVersionRaw -replace "-.*", "")
    if ($pandocVersionParsed -lt [version]"3.2") {
        Write-Host "ERROR: pandoc $pandocVersionRaw is too old. Version 3.2 or higher is required for PDF output." -ForegroundColor Red
        Write-Host "Please upgrade pandoc from: https://pandoc.org/installing.html" -ForegroundColor Yellow
        exit 1
    }

    if (-not (Test-CommandExists "typst")) {
        Write-Host "ERROR: Typst is not installed or not in PATH" -ForegroundColor Red
        Write-Host ""
        Write-Host "To install Typst, run:" -ForegroundColor Yellow
        Write-Host "  .\md2pdf.ps1 -InstallTypst" -ForegroundColor Cyan
        Write-Host ""
        Write-Host "Or install manually from: https://github.com/typst/typst/releases" -ForegroundColor Yellow
        exit 1
    }

    if (-not (Test-Path $LuaFilter)) {
        Write-Host "ERROR: missing $LuaFilter" -ForegroundColor Red
        Write-Host "  Copy the whole md2pdf folder (including filters\), not just this script." -ForegroundColor Yellow
        exit 1
    }

    if (-not (Test-Path $ReportTemplate)) {
        Write-Host "ERROR: missing $ReportTemplate" -ForegroundColor Red
        Write-Host "  Copy the whole md2pdf folder (including typst\), not just this script." -ForegroundColor Yellow
        exit 1
    }

    # Read Typst's version via Invoke-NativeCommand (see its definition
    # near the top of this file for why -- plain PowerShell capture
    # syntax for typst.exe specifically, in any form, has hit the same
    # PowerShell 7.4 bug on this machine). Non-fatal if it still fails
    # somehow -- conversion doesn't depend on knowing the exact version.
    $typstVersionFull = "unknown"
    try {
        $r = Invoke-NativeCommand -FilePath "typst" -ArgumentList @("--version")
        if ($r.ExitCode -eq 0) {
            $typstVersionFull = $r.Output.Trim() -replace "typst ", "" -replace " \(.*\)", ""
        }
    }
    catch {
        # Non-fatal -- conversion doesn't depend on knowing the exact version.
    }
    Write-Host "Using pandoc $pandocVersionRaw with Typst $typstVersionFull (format: pdf, lang: $Lang)" -ForegroundColor Cyan
}
else {
    Write-Host "Using pandoc $pandocVersionRaw (format: docx)" -ForegroundColor Cyan
}
Write-Host ""

# Create output directory if it doesn't exist
if (-not (Test-Path $OutputPath)) {
    New-Item -ItemType Directory -Path $OutputPath | Out-Null
    Write-Host "Created output directory: $OutputPath" -ForegroundColor Green
}

# Get markdown files to process
$markdownFiles = @()

if (Test-Path $InputPath -PathType Container) {
    Write-Host "Searching for markdown files in: $InputPath" -ForegroundColor Cyan

    if ($Recursive) {
        $markdownFiles = Get-ChildItem -Path $InputPath -Filter "*.md" -Recurse -File
    }
    else {
        $markdownFiles = Get-ChildItem -Path $InputPath -Filter "*.md" -File
    }
}
elseif (Test-Path $InputPath -PathType Leaf) {
    if ($InputPath -match '\.md$') {
        $markdownFiles = @(Get-Item $InputPath)
    }
    else {
        Write-Host "ERROR: Input file is not a markdown file (.md)" -ForegroundColor Red
        exit 1
    }
}
else {
    Write-Host "ERROR: Input path not found: $InputPath" -ForegroundColor Red
    exit 1
}

if ($markdownFiles.Count -eq 0) {
    Write-Host "No markdown files found." -ForegroundColor Yellow
    exit 0
}

Write-Host "Found $($markdownFiles.Count) markdown file(s)" -ForegroundColor Cyan
Write-Host ""

# Process each markdown file
$successCount = 0
$failCount = 0

foreach ($mdFile in $markdownFiles) {
    $outputFileName = [System.IO.Path]::GetFileNameWithoutExtension($mdFile.Name) + ".$Format"
    $outputFilePath = Join-Path $OutputPath $outputFileName

    if (Convert-MarkdownFile -MarkdownFile $mdFile.FullName -OutputFile $outputFilePath -OutputFormat $Format) {
        $successCount++
    }
    else {
        $failCount++
    }
}

# Summary
Write-Host ""
Write-Host "=== Conversion Complete ===" -ForegroundColor Yellow
Write-Host "Successful: $successCount" -ForegroundColor Green
Write-Host "Failed: $failCount" -ForegroundColor $(if ($failCount -gt 0) { "Red" } else { "Gray" })
Write-Host "Output directory: $OutputPath" -ForegroundColor Cyan
