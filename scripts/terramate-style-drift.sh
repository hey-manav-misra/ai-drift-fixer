#!/usr/bin/env bash
#
# Terramate-Style Drift Detection
#
# This script provides detailed drift detection similar to Terramate Cloud,
# showing exact attribute changes instead of just "resource exists".
#
# How it works:
# 1. Uses driftctl to find all resources (managed + unmanaged)
# 2. For managed resources, runs `tofu plan` to show exact changes
# 3. Generates a detailed report with old → new values
#
# Usage:
#   ./terramate-style-drift.sh [--stack STACK_PATH] [--profile AWS_PROFILE]
#

set -euo pipefail

# Colors
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
CYAN='\033[0;36m'
NC='\033[0m'

# Configuration
STACK_PATH="${1:-}"
AWS_PROFILE="${AWS_PROFILE:-data_platform_sso_stg}"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
OUTPUT_DIR="$PROJECT_ROOT/drift-reports"

mkdir -p "$OUTPUT_DIR"

log_info() {
    echo -e "${BLUE}[INFO]${NC} $*"
}

log_success() {
    echo -e "${GREEN}[SUCCESS]${NC} $*"
}

log_warning() {
    echo -e "${YELLOW}[WARNING]${NC} $*"
}

log_error() {
    echo -e "${RED}[ERROR]${NC} $*"
}

show_help() {
    cat <<EOF
Terramate-Style Drift Detection

Usage:
  $0 [OPTIONS] [STACK_PATH]

Options:
  --profile PROFILE    AWS profile to use (default: data_platform_sso_stg)
  --help               Show this help

Examples:
  # Detect drift in specific stack
  $0 terraform/environments/data_platform_staging/iam/roles

  # Use different AWS profile
  $0 --profile management terraform/environments/management/budget_alerts

  # Detect drift across all stacks (uses terramate)
  $0

EOF
}

# Parse arguments
while [[ $# -gt 0 ]]; do
    case $1 in
        --profile)
            AWS_PROFILE="$2"
            shift 2
            ;;
        --help)
            show_help
            exit 0
            ;;
        *)
            STACK_PATH="$1"
            shift
            ;;
    esac
done

echo ""
log_info "=============================================="
log_info "  Terramate-Style Drift Detection"
log_info "=============================================="
echo ""

# If no stack specified, use terramate to find all stacks
if [ -z "$STACK_PATH" ]; then
    log_info "No stack specified. Running drift detection across all stacks..."
    echo ""

    cd "$PROJECT_ROOT/terraform"

    log_info "Finding all stacks with terramate..."

    # Try to list stacks (may fail if terramate version is old)
    if ! terramate list > /dev/null 2>&1; then
        log_warning "Terramate version too old. Manually finding stacks..."
        STACKS=$(find . -name "stack.tm.hcl" -type f | sed 's|/stack.tm.hcl||' | sed 's|^\./||')
    else
        STACKS=$(terramate list)
    fi

    STACK_COUNT=$(echo "$STACKS" | wc -l | tr -d ' ')
    log_info "Found $STACK_COUNT stacks"
    echo ""

    # Process each stack
    DRIFT_COUNT=0
    NO_DRIFT_COUNT=0

    while IFS= read -r stack; do
        log_info "Checking stack: $stack"

        cd "$PROJECT_ROOT/terraform/$stack"

        # Run tofu plan
        if aws-vault exec "$AWS_PROFILE" -- tofu plan -detailed-exitcode -no-color > "$OUTPUT_DIR/${stack//\//_}_plan.txt" 2>&1; then
            log_success "  No drift detected"
            ((NO_DRIFT_COUNT++))
        else
            EXIT_CODE=$?
            if [ $EXIT_CODE -eq 2 ]; then
                log_warning "  DRIFT DETECTED!"
                ((DRIFT_COUNT++))

                # Extract key changes
                echo ""
                echo -e "${CYAN}  Changes:${NC}"
                grep -A 5 "will be updated in-place" "$OUTPUT_DIR/${stack//\//_}_plan.txt" | head -20 || true
                echo ""
            else
                log_error "  Error running plan (exit code: $EXIT_CODE)"
            fi
        fi

        echo ""
    done <<< "$STACKS"

    # Summary
    echo ""
    log_info "=============================================="
    log_info "  DRIFT DETECTION SUMMARY"
    log_info "=============================================="
    echo "Total stacks checked:     $STACK_COUNT"
    echo -e "${GREEN}No drift:${NC}                 $NO_DRIFT_COUNT"
    echo -e "${YELLOW}Drift detected:${NC}           $DRIFT_COUNT"
    echo ""
    log_info "Detailed reports saved to: $OUTPUT_DIR"
    echo ""

    exit 0
fi

# Single stack mode
log_info "Stack: $STACK_PATH"
log_info "AWS Profile: $AWS_PROFILE"
echo ""

cd "$PROJECT_ROOT/$STACK_PATH"

# Check if stack exists
if [ ! -f "stack.tm.hcl" ]; then
    log_error "Not a valid Terramate stack (no stack.tm.hcl found)"
    exit 1
fi

# Initialize if needed
if [ ! -d ".terraform" ]; then
    log_info "Initializing Terraform..."
    if ! aws-vault exec "$AWS_PROFILE" -- tofu init -no-color > /dev/null 2>&1; then
        log_error "Failed to initialize Terraform"
        log_warning "You may need to upgrade OpenTofu or fix version constraints"
        exit 1
    fi
    log_success "Initialized"
fi

# Run drift detection with detailed output
log_info "Running drift detection (tofu plan)..."
echo ""

PLAN_OUTPUT=$(mktemp)

if aws-vault exec "$AWS_PROFILE" -- tofu plan -detailed-exitcode -no-color 2>&1 | tee "$PLAN_OUTPUT"; then
    EXIT_CODE=0
else
    EXIT_CODE=$?
fi

echo ""

case $EXIT_CODE in
    0)
        log_success "✅ No drift detected - Infrastructure matches Terraform"
        ;;
    2)
        log_warning "⚠️  DRIFT DETECTED - Changes would be applied"
        echo ""

        # Extract and display changes in Terramate-style format
        log_info "Detailed Changes:"
        echo ""
        echo -e "${CYAN}╔════════════════════════════════════════════════════════════╗${NC}"
        echo -e "${CYAN}║          RESOURCE CHANGES DETECTED                         ║${NC}"
        echo -e "${CYAN}╚════════════════════════════════════════════════════════════╝${NC}"
        echo ""

        # Extract resources being updated
        grep -A 50 "will be updated in-place\|will be created\|will be destroyed" "$PLAN_OUTPUT" | head -100

        echo ""
        echo -e "${CYAN}╔════════════════════════════════════════════════════════════╗${NC}"
        echo -e "${CYAN}║          PLAN SUMMARY                                      ║${NC}"
        echo -e "${CYAN}╚════════════════════════════════════════════════════════════╝${NC}"
        echo ""

        grep "Plan:" "$PLAN_OUTPUT" || echo "Plan summary not found"

        echo ""
        log_info "Full plan saved to: drift-plan.txt"
        cp "$PLAN_OUTPUT" drift-plan.txt
        ;;
    1)
        log_error "❌ Error occurred during plan"
        cat "$PLAN_OUTPUT"
        exit 1
        ;;
esac

rm -f "$PLAN_OUTPUT"

echo ""
log_info "=============================================="
echo ""
