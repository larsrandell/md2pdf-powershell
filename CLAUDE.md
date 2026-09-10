# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Project summary

Shell-script converter that turns Markdown files into PDF or DOCX. No build system, no package manager, no test suite — the scripts are the artefacts.

## Running the scripts

```bash
# Bash (Linux/macOS or Git Bash on Windows)
./md2pdf.sh README.md                              # single file → PDF
./md2pdf.sh README.md --format docx               # single file → DOCX
./md2pdf.sh README.md --lang en                   # single file → PDF, English hyphenation
./md2pdf.sh ./input --output-path ./output --recursive   # directory, recursive
./md2pdf.sh --install                                    # auto-install Typst

# PowerShell (Windows)
.\md2pdf.ps1 -InputPath README.md
.\md2pdf.ps1 -InputPath README.md -Format docx
.\md2pdf.ps1 -InputPath README.md -Lang en
.\md2pdf.ps1 -InputPath ./input -OutputPath ./output -Recursive
.\md2pdf.ps1 -InstallTypst
```

Syntax-check the scripts without running them:

```bash
bash -n md2pdf.sh
pwsh -NonInteractive -Command "[System.Management.Automation.Language.Parser]::ParseFile('$PWD/md2pdf.ps1', [ref]\$null, [ref]\$null)"
```

## Architecture

Both scripts implement the same logic independently — changes to one must be mirrored in the other.

**PDF pipeline** (requires Pandoc ≥ 3.2 + Typst ≥ 0.12.0):
1. `pandoc <input.md> -o <temp>.typ -t typst --standalone --template=typst/report-template.typst -M lang=<Lang> --lua-filter=filters/break-long-tokens.lua` — Markdown → Typst
2. `typst compile <temp>.typ <output>.pdf` — Typst → PDF
3. Delete the temp `.typ` file (kept on failure for debugging)

The intermediate `.typ` file is placed **alongside the source markdown** (not in the output directory) so that Typst resolves relative image paths correctly.

**DOCX pipeline** (requires Pandoc only — any recent version):
- `pandoc <input.md> -o <output>.docx` — single step, no Typst involved

The `--format`/`-Format` flag selects the pipeline at runtime; PDF is the default. The Typst dependency check is skipped entirely when `--format docx` is used.

### Why a custom `--template` (not Pandoc's default one)

Earlier versions of both scripts let Pandoc apply its own bundled default
Typst template (via `-t typst --standalone` with no `--template` flag) and
then textually prepended a GitHub-style styling block to the front of the
generated file. This broke in two ways, confirmed against real Pandoc/Typst
installs:

- Pandoc's default template ends by invoking its own `conf()` helper, which
  unconditionally runs `set text(font: ..., ...)` / `set par(justify: true)`.
  That runs *after* anything prepended earlier in the file, so it silently
  overrode our fonts and `justify: false` — the GitHub styling was never
  actually being applied.
- `conf()`'s `font` parameter defaults to an empty list when no `mainfont`
  metadata is passed (which this tool never did), and `set text(font: ())`
  is a hard error on Typst ≥ 0.14 ("font fallback list must not be empty").
  So conversion failed outright on any document, not just wide-table ones,
  once Typst was upgraded past whatever version tolerated an empty list.
- Where Pandoc places `header-includes` relative to that `conf()` call also
  changed between Pandoc 3.1 and 3.6, so even fixing the above via
  `-H`/header-includes was not reliably applied across installs.

`typst/report-template.typst` fixes this by not depending on Pandoc's
bundled template at all: it defines the small set of helper functions
Pandoc's typst writer assumes exist (`blockquote`, `horizontalrule`,
`endnote` — previously pulled in from a separate bundled data file that was
itself removed in Pandoc 3.6) and sets fonts/justify/hyphenation once,
directly, with nothing else running afterwards to reset them. It only
depends on Pandoc's public template variables (`$title$`, `$body$`, etc.),
which are stable across versions. Verified against Pandoc 3.1.3 and 3.6.4,
and Typst 0.12.0, 0.14.2, and 0.15.1.

### Wide-table overflow fix

`-M lang=<Lang>` (new `--lang`/`-Lang` flag, default `sv`) plus
`#set text(hyphenate: true)` in the template lets Typst hyphenate long
ordinary words. That alone doesn't cover article numbers, lot/batch codes,
or dates (e.g. `AMB-2024-00123`, `2026-03-14`) — these aren't dictionary
words, so hyphenation has no break point for them, and in a narrow table
column they overflow the cell instead of wrapping. `filters/break-long-tokens.lua`
fixes this at the Pandoc-AST level (table cells only, body text untouched):
it inserts a zero-width space after characters that are safe break points
(`- / _ . , :`), and as a last-resort fallback, every 12 characters for a
token that has none of those at all (long URLs, GUIDs). See the comments in
that file for detail.

## Key conventions

- The Typst styling template lives in `typst/report-template.typst` (see
  above for why this is no longer embedded as a here-doc/here-string).
- The Lua filter lives in `filters/break-long-tokens.lua`.
- Intermediate Typst files use the naming pattern `._md2pdf_<basename>.typ` and are covered by `.gitignore`.
- `input/` and `output/` directories are git-ignored (contents only); `.gitkeep` files preserve the directory structure in the repository.
- Commit messages use Conventional Commits format with Australian English spelling.
