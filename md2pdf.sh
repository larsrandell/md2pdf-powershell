#!/bin/bash

# Markdown to PDF/DOCX Converter
# Usage: ./md2pdf.sh <input_path> [--output-path <dir>] [--format pdf|docx] [--lang sv|en]

set -e

# Color codes for output
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
CYAN='\033[0;36m'
NC='\033[0m' # No Color

# Default values
OUTPUT_DIR="."
FORMAT="pdf"
LANG_CODE="sv"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LUA_FILTER="$SCRIPT_DIR/filters/break-long-tokens.lua"

# Function to print colored output
print_color() {
    local color=$1
    shift
    echo -e "${color}$@${NC}"
}

# Function to check if command exists
command_exists() {
    command -v "$1" >/dev/null 2>&1
}

# Function to install Typst
install_typst() {
    print_color "$CYAN" "Installing Typst..."

    local typst_version="v0.12.0"
    local platform=""
    local install_dir="$HOME/.typst"

    # Detect platform
    case "$(uname -s)" in
        Linux*)
            if [[ "$(uname -m)" == "aarch64" ]]; then
                platform="aarch64-unknown-linux-musl"
            else
                platform="x86_64-unknown-linux-musl"
            fi
            ;;
        Darwin*)
            if [[ "$(uname -m)" == "arm64" ]]; then
                platform="aarch64-apple-darwin"
            else
                platform="x86_64-apple-darwin"
            fi
            ;;
        MINGW*|MSYS*|CYGWIN*)
            platform="x86_64-pc-windows-msvc"
            ;;
        *)
            print_color "$RED" "Unsupported platform: $(uname -s)"
            return 1
            ;;
    esac

    local download_url="https://github.com/typst/typst/releases/download/${typst_version}/typst-${platform}.tar.xz"
    local temp_file="/tmp/typst.tar.xz"

    # Download
    print_color "$CYAN" "Downloading Typst ${typst_version}..."
    if ! curl -L -o "$temp_file" "$download_url" 2>/dev/null; then
        print_color "$RED" "Failed to download Typst"
        return 1
    fi

    # Create install directory
    mkdir -p "$install_dir"

    # Extract
    print_color "$CYAN" "Extracting..."
    tar -xf "$temp_file" -C "$install_dir"

    # Add to PATH in shell config
    local shell_rc=""
    if [[ -f "$HOME/.bashrc" ]]; then
        shell_rc="$HOME/.bashrc"
    elif [[ -f "$HOME/.zshrc" ]]; then
        shell_rc="$HOME/.zshrc"
    fi

    if [[ -n "$shell_rc" ]]; then
        if ! grep -q "typst" "$shell_rc"; then
            echo "export PATH=\"\$PATH:$install_dir/typst-${platform}\"" >> "$shell_rc"
            print_color "$GREEN" "✓ Typst installed successfully to: $install_dir/typst-${platform}"
            print_color "$YELLOW" "  Please restart your terminal or run: source $shell_rc"
        fi
    fi

    # Add to current session PATH
    export PATH="$PATH:$install_dir/typst-${platform}"

    rm -f "$temp_file"
    return 0
}

# Function to convert a markdown file to PDF (via Typst) or DOCX (via Pandoc directly)
convert_file() {
    local md_file=$1
    local output_file=$2
    local format=$3

    print_color "$CYAN" "Converting: $md_file"

    if [[ "$format" == "docx" ]]; then
        local pandoc_output
        pandoc_output=$(pandoc "$md_file" -o "$output_file" 2>&1)
        if [[ $? -eq 0 ]]; then
            print_color "$GREEN" "✓ Created: $output_file"
            return 0
        else
            print_color "$RED" "✗ Failed to convert: $md_file"
            [[ -n "$pandoc_output" ]] && echo "$pandoc_output"
            return 1
        fi
    fi

    # PDF path: Markdown → Typst (with GitHub styling) → PDF
    # Place the .typ file next to the source markdown so Typst resolves relative
    # paths (images, includes) against the correct directory.
    local source_dir base_name typst_file
    source_dir=$(dirname "$md_file")
    base_name=$(basename "$output_file" .pdf)
    typst_file="${source_dir}/._md2pdf_${base_name}.typ"

    # Step 1: Convert markdown to Typst (--standalone preserves YAML front
    # matter), using our own Typst template instead of Pandoc's bundled
    # default one.
    #
    # This used to work by letting Pandoc apply its own default template
    # (which defines a `conf()` helper) and then textually prepending our
    # GitHub-style styling to the front of the generated file. That broke
    # in two ways once checked against Typst 0.14+ and Pandoc 3.6:
    #   - conf()'s own font/justify setup always runs, silently
    #     overriding anything set before it -- so our fonts and
    #     `justify: false` were never actually applied.
    #   - With no `mainfont` metadata given, conf()'s font list defaults
    #     to empty, and `set text(font: ())` is a hard error on current
    #     Typst ("font fallback list must not be empty") -- so conversion
    #     failed outright, not just for wide tables.
    # Passing our own --template (typst/report-template.typst) avoids
    # both: it sets fonts/justify/hyphenation once, directly, with
    # nothing else running afterwards to reset them.
    #
    # -M lang sets the document language for hyphenation (see the
    # template for why that plus --lua-filter together are what actually
    # stop table cells from overflowing); --lua-filter rewrites long,
    # unbreakable table-cell tokens (article numbers, lot codes, dates)
    # so they wrap inside their column instead of overflowing it -- see
    # filters/break-long-tokens.lua.
    local pandoc_output
    pandoc_output=$(pandoc "$md_file" -o "$typst_file" -t typst --standalone \
        --template="$SCRIPT_DIR/typst/report-template.typst" \
        -M lang="$LANG_CODE" \
        --lua-filter="$LUA_FILTER" 2>&1)

    if [[ $? -ne 0 ]]; then
        print_color "$RED" "✗ Failed to convert markdown to Typst: $md_file"
        [[ -n "$pandoc_output" ]] && echo "$pandoc_output"
        return 1
    fi

    # Step 2: Compile Typst to PDF
    local typst_output
    typst_output=$(typst compile "$typst_file" "$output_file" 2>&1)
    if [[ $? -eq 0 ]]; then
        rm -f "$typst_file"
        print_color "$GREEN" "✓ Created: $output_file"
        return 0
    else
        print_color "$RED" "✗ Failed to compile Typst to PDF: $md_file"
        [[ -n "$typst_output" ]] && echo "$typst_output"
        print_color "$YELLOW" "  Typst file saved at: $typst_file (for debugging)"
        return 1
    fi
}

# Show usage
show_usage() {
    cat << EOF
Markdown to PDF/DOCX Converter

Usage: $0 <input_path> [options]

Arguments:
    input_path          Path to a markdown file or directory containing markdown files
                        (default: current directory)

Options:
    -o, --output-path   Directory where output files will be saved (default: current directory)
    -f, --format        Output format: pdf (default) or docx
    -l, --lang          Document language for hyphenation, e.g. sv or en (default: sv)
    -r, --recursive     Process subdirectories recursively
    -i, --install       Install Typst before converting (PDF only)
    -h, --help          Show this help message

Examples:
    $0                                  # convert every .md file in the current directory
    $0 README.md
    $0 README.md --format docx
    $0 README.md --lang en
    $0 ./docs --output-path ./output
    $0 ./docs --output-path ./output --format docx --recursive
    $0 -r ./docs
    $0 --install

Notes:
    PDF output requires both Pandoc (v3.2+) and Typst.
    DOCX output requires only Pandoc.
EOF
    exit 0
}

# Main script
main() {
    print_color "$YELLOW" "=== Markdown Converter ==="
    echo ""

    # Check for help flag
    if [[ "$1" == "-h" ]] || [[ "$1" == "--help" ]]; then
        show_usage
    fi

    # Check for install flag
    if [[ "$1" == "-i" ]] || [[ "$1" == "--install" ]]; then
        if install_typst; then
            print_color "$GREEN" "Installation complete!"
            print_color "$YELLOW" "Please restart your terminal and run the script again."
        else
            print_color "$RED" "Installation failed"
            exit 1
        fi
        exit 0
    fi

    # Parse arguments
    local recursive=0
    # Defaults to the current directory (non-recursive) if no input path is
    # given -- input_path_given tracks whether the user actually passed one,
    # since "." is itself a valid explicit value too.
    local input_path="."
    local input_path_given=0

    while [[ $# -gt 0 ]]; do
        case $1 in
            -r|--recursive)
                recursive=1
                shift
                ;;
            -f|--format)
                FORMAT=$2
                shift 2
                ;;
            -o|--output-path)
                OUTPUT_DIR=$2
                shift 2
                ;;
            -l|--lang)
                LANG_CODE=$2
                shift 2
                ;;
            *)
                if [[ $input_path_given -eq 0 ]]; then
                    input_path=$1
                    input_path_given=1
                else
                    print_color "$RED" "ERROR: Unexpected argument '$1'. Use --output-path to set the output directory."
                    exit 1
                fi
                shift
                ;;
        esac
    done

    # Validate format
    if [[ "$FORMAT" != "pdf" ]] && [[ "$FORMAT" != "docx" ]]; then
        print_color "$RED" "ERROR: Invalid format '$FORMAT'. Must be 'pdf' or 'docx'."
        exit 1
    fi

    # Check Pandoc (required for all formats)
    if ! command_exists pandoc; then
        print_color "$RED" "ERROR: pandoc is not installed or not in PATH"
        print_color "$YELLOW" "Please install pandoc: https://pandoc.org/installing.html"
        exit 1
    fi

    local pandoc_version
    pandoc_version=$(pandoc --version | head -n1 | cut -d' ' -f2)

    # Typst and pandoc 3.2+ are only required for PDF output
    if [[ "$FORMAT" == "pdf" ]]; then
        local pandoc_major pandoc_minor
        pandoc_major=$(echo "$pandoc_version" | cut -d'.' -f1)
        pandoc_minor=$(echo "$pandoc_version" | cut -d'.' -f2)
        if [[ $pandoc_major -lt 3 ]] || { [[ $pandoc_major -eq 3 ]] && [[ $pandoc_minor -lt 2 ]]; }; then
            print_color "$RED" "ERROR: pandoc $pandoc_version is too old. Version 3.2 or higher is required for PDF output."
            print_color "$YELLOW" "Please upgrade pandoc from: https://pandoc.org/installing.html"
            exit 1
        fi

        if ! command_exists typst; then
            print_color "$RED" "ERROR: Typst is not installed or not in PATH"
            echo ""
            print_color "$YELLOW" "To install Typst, run:"
            print_color "$CYAN" "  $0 --install"
            echo ""
            print_color "$YELLOW" "Or install manually from: https://github.com/typst/typst/releases"
            exit 1
        fi

        if [[ ! -f "$LUA_FILTER" ]]; then
            print_color "$RED" "ERROR: missing $LUA_FILTER"
            print_color "$YELLOW" "  Copy the whole md2pdf folder (including filters/), not just this script."
            exit 1
        fi

        if [[ ! -f "$SCRIPT_DIR/typst/report-template.typst" ]]; then
            print_color "$RED" "ERROR: missing $SCRIPT_DIR/typst/report-template.typst"
            print_color "$YELLOW" "  Copy the whole md2pdf folder (including typst/), not just this script."
            exit 1
        fi

        local typst_version
        typst_version=$(typst --version | cut -d' ' -f2)
        print_color "$CYAN" "Using pandoc $pandoc_version with Typst $typst_version (format: pdf, lang: $LANG_CODE)"
    else
        print_color "$CYAN" "Using pandoc $pandoc_version (format: docx)"
    fi
    echo ""

    # Validate input path
    if [[ ! -e "$input_path" ]]; then
        print_color "$RED" "ERROR: Input path not found: $input_path"
        exit 1
    fi

    # Create output directory
    mkdir -p "$OUTPUT_DIR"
    print_color "$GREEN" "Output directory: $OUTPUT_DIR"
    echo ""

    # Find markdown files
    local md_files=()

    if [[ -f "$input_path" ]]; then
        if [[ "$input_path" == *.md ]]; then
            md_files=("$input_path")
        else
            print_color "$RED" "ERROR: Input file is not a markdown file (.md)"
            exit 1
        fi
    elif [[ -d "$input_path" ]]; then
        print_color "$CYAN" "Searching for markdown files in: $input_path"

        if [[ $recursive -eq 1 ]]; then
            while IFS= read -r -d '' file; do
                md_files+=("$file")
            done < <(find "$input_path" -type f -name "*.md" -print0)
        else
            while IFS= read -r -d '' file; do
                md_files+=("$file")
            done < <(find "$input_path" -maxdepth 1 -type f -name "*.md" -print0)
        fi
    fi

    if [[ ${#md_files[@]} -eq 0 ]]; then
        print_color "$YELLOW" "No markdown files found."
        exit 0
    fi

    print_color "$CYAN" "Found ${#md_files[@]} markdown file(s)"
    echo ""

    # Convert files
    local success_count=0
    local fail_count=0

    for md_file in "${md_files[@]}"; do
        local base_name
        base_name=$(basename "$md_file" .md)
        local output_file="${OUTPUT_DIR}/${base_name}.${FORMAT}"

        if convert_file "$md_file" "$output_file" "$FORMAT"; then
            success_count=$((success_count + 1))
        else
            fail_count=$((fail_count + 1))
        fi
    done

    # Summary
    echo ""
    print_color "$YELLOW" "=== Conversion Complete ==="
    print_color "$GREEN" "Successful: $success_count"
    if [[ $fail_count -gt 0 ]]; then
        print_color "$RED" "Failed: $fail_count"
    else
        print_color "$CYAN" "Failed: $fail_count"
    fi
    print_color "$CYAN" "Output directory: $OUTPUT_DIR"
}

# Run main function
main "$@"
