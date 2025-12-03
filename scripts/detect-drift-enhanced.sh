#!/usr/bin/env bash
#
# Enhanced Drift Detection Script
#
# This script supports TWO modes:
#
# MODE 1: Discovery Mode (default)
#   - Uses empty state
#   - Finds UNMANAGED resources (shadow IT)
#   - Shows what exists in AWS but not in Terraform
#
# MODE 2: Configuration Mode
#   - Uses real Terraform state from stacks
#   - Finds CONFIGURATION DRIFT in managed resources
#   - Shows exactly what changed (like tofu plan)
#
# Usage:
#   ./detect-drift-enhanced.sh [options]
#
# Options:
#   --mode discovery|config    Mode: discovery (unmanaged) or config (drift) [default: discovery]
#   --stack STACK_PATH         Specific stack to check (required for config mode)
#   --environment ENV          Filter by environment
#   --aws-profile PROFILE      AWS profile to use
#   --output FILE              Output file [default: drift-report.json]
#   --help                     Show this help
#
# Examples:
#   # Find unmanaged resources (discovery mode)
#   ./detect-drift-enhanced.sh --mode discovery --aws-profile data_platform_sso_stg
#
#   # Check configuration drift on specific stack
#   ./detect-drift-enhanced.sh --mode config --stack terraform/environments/data_platform_staging/iam/roles
#
#   # Check all stacks for configuration drift
#   ./detect-drift-enhanced.sh --mode config --all-stacks
#

set -euo pipefail

# Default values
MODE="discovery"
STACK_PATH=""
ALL_STACKS=false
ENVIRONMENT=""
RESOURCE_TYPE=""
OUTPUT_FILE="drift-report.json"
AWS_PROFILE="${AWS_PROFILE:-default}"
AWS_REGION="${AWS_REGION:-eu-central-1}"
DRIFT_DETECTED=0
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
DRIFTCTL_OUTPUT="driftctl-scan.json"

# Colors
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
CYAN='\033[0;36m'
MAGENTA='\033[0;35m'
NC='\033[0m'

# Logging functions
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

log_mode() {
    echo -e "${MAGENTA}[MODE]${NC} $*"
}

# Show help
show_help() {
    sed -n '/^# Usage:/,/^$/p' "$0" | sed 's/^# //g'
    exit 0
}

# Parse arguments
parse_args() {
    while [[ $# -gt 0 ]]; do
        case $1 in
            --mode)
                MODE="$2"
                shift 2
                ;;
            --stack)
                STACK_PATH="$2"
                shift 2
                ;;
            --all-stacks)
                ALL_STACKS=true
                shift
                ;;
            --environment)
                ENVIRONMENT="$2"
                shift 2
                ;;
            --resource-type)
                RESOURCE_TYPE="$2"
                shift 2
                ;;
            --output)
                OUTPUT_FILE="$2"
                shift 2
                ;;
            --aws-profile)
                AWS_PROFILE="$2"
                shift 2
                ;;
            --region)
                AWS_REGION="$2"
                shift 2
                ;;
            --help)
                show_help
                ;;
            *)
                log_error "Unknown option: $1"
                show_help
                ;;
        esac
    done
}

# Validate mode
validate_mode() {
    if [[ "$MODE" != "discovery" && "$MODE" != "config" ]]; then
        log_error "Invalid mode: $MODE. Must be 'discovery' or 'config'"
        exit 1
    fi

    if [[ "$MODE" == "config" && -z "$STACK_PATH" && "$ALL_STACKS" == false ]]; then
        log_error "Config mode requires --stack STACK_PATH or --all-stacks"
        exit 1
    fi
}

# Check required tools
check_requirements() {
    log_info "Checking required tools..."

    local missing_tools=()

    if [[ "$MODE" == "discovery" ]]; then
        for tool in driftctl jq aws-vault; do
            if ! command -v "$tool" &> /dev/null; then
                missing_tools+=("$tool")
            fi
        done
    else
        for tool in tofu jq aws-vault; do
            if ! command -v "$tool" &> /dev/null; then
                missing_tools+=("$tool")
            fi
        done
    fi

    if [ ${#missing_tools[@]} -ne 0 ]; then
        log_error "Missing required tools: ${missing_tools[*]}"
        exit 1
    fi

    log_success "All required tools are available"
}

# Verify AWS authentication
verify_aws_auth() {
    log_info "Verifying AWS authentication with profile: $AWS_PROFILE"

    if ! aws-vault exec "$AWS_PROFILE" -- aws sts get-caller-identity > /dev/null 2>&1; then
        log_error "Failed to authenticate with AWS profile: $AWS_PROFILE"
        exit 1
    fi

    local account_id
    account_id=$(aws-vault exec "$AWS_PROFILE" -- aws sts get-caller-identity --query Account --output text)

    log_success "Authenticated to AWS account: $account_id"
}

###########################################
# MODE 1: DISCOVERY MODE (Find Unmanaged)
###########################################

prepare_empty_state() {
    log_info "Preparing empty terraform state for discovery mode..."

    cat > "$PROJECT_ROOT/terraform.tfstate" <<EOF
{
  "version": 4,
  "terraform_version": "1.0.0",
  "serial": 1,
  "lineage": "drift-detection",
  "outputs": {},
  "resources": []
}
EOF

    log_success "Created empty terraform state for unmanaged resource discovery"
}

run_discovery_mode() {
    log_mode "Running DISCOVERY MODE - Finding unmanaged resources"
    echo ""

    prepare_empty_state

    log_info "Starting driftctl scan..."
    log_info "AWS Region: $AWS_REGION"
    log_info "AWS Profile: $AWS_PROFILE"

    cd "$PROJECT_ROOT" || exit 1

    # Build driftctl command
    local driftctl_cmd="driftctl scan --output json://./$DRIFTCTL_OUTPUT"

    if [ -n "$RESOURCE_TYPE" ]; then
        driftctl_cmd="$driftctl_cmd --filter \"Type == '$RESOURCE_TYPE'\""
        log_info "Filtering by resource type: $RESOURCE_TYPE"
    fi

    log_info "Running driftctl scan..."

    # Run driftctl
    local exit_code=0
    if aws-vault exec "$AWS_PROFILE" -- bash -c "cd '$PROJECT_ROOT' && AWS_DEFAULT_REGION=$AWS_REGION $driftctl_cmd" 2>&1 | tee driftctl.log; then
        log_success "Driftctl scan completed"
    else
        exit_code=$?
        if [ $exit_code -eq 1 ]; then
            log_warning "Driftctl detected drift (exit code: 1)"
            DRIFT_DETECTED=1
        else
            log_error "Driftctl scan failed with exit code: $exit_code"
            exit 1
        fi
    fi

    parse_driftctl_results
    generate_summary
}

parse_driftctl_results() {
    log_info "Parsing driftctl results..."

    if [ ! -f "$DRIFTCTL_OUTPUT" ]; then
        log_error "Driftctl output file not found: $DRIFTCTL_OUTPUT"
        exit 1
    fi

    local total_resources managed_resources unmanaged_resources missing_resources changed_resources

    total_resources=$(jq '.summary.total_resources // 0' "$DRIFTCTL_OUTPUT")
    managed_resources=$(jq '.summary.total_managed // 0' "$DRIFTCTL_OUTPUT")
    unmanaged_resources=$(jq '.summary.total_unmanaged // 0' "$DRIFTCTL_OUTPUT")
    missing_resources=$(jq '.summary.total_missing // 0' "$DRIFTCTL_OUTPUT")
    changed_resources=$(jq '[.differences // [] | length] | add // 0' "$DRIFTCTL_OUTPUT")

    # Create structured drift report
    cat > "$OUTPUT_FILE" <<EOF
{
  "scan_date": "$(date -u +"%Y-%m-%dT%H:%M:%SZ")",
  "scan_type": "discovery",
  "mode": "unmanaged_resources",
  "tool": "driftctl",
  "aws_profile": "$AWS_PROFILE",
  "aws_region": "$AWS_REGION",
  "filters": {
    "environment": "${ENVIRONMENT:-all}",
    "resource_type": "${RESOURCE_TYPE:-all}"
  },
  "summary": {
    "total_resources": $total_resources,
    "total_managed": $managed_resources,
    "total_unmanaged": $unmanaged_resources,
    "total_missing": $missing_resources,
    "total_changed": $changed_resources,
    "drift_detected": $([ $unmanaged_resources -gt 0 ] || [ $missing_resources -gt 0 ] || [ $changed_resources -gt 0 ] && echo "true" || echo "false")
  }
}
EOF

    # Merge with driftctl output
    jq -s '.[0] * {driftctl_details: .[1]}' "$OUTPUT_FILE" "$DRIFTCTL_OUTPUT" > "${OUTPUT_FILE}.tmp"
    mv "${OUTPUT_FILE}.tmp" "$OUTPUT_FILE"

    if [ "$unmanaged_resources" -gt 0 ] || [ "$missing_resources" -gt 0 ] || [ "$changed_resources" -gt 0 ]; then
        DRIFT_DETECTED=1
    fi
}

generate_summary() {
    log_info "Generating summary..."

    local total_resources managed_resources unmanaged_resources missing_resources changed_resources

    total_resources=$(jq '.summary.total_resources' "$OUTPUT_FILE")
    managed_resources=$(jq '.summary.total_managed' "$OUTPUT_FILE")
    unmanaged_resources=$(jq '.summary.total_unmanaged' "$OUTPUT_FILE")
    missing_resources=$(jq '.summary.total_missing' "$OUTPUT_FILE")
    changed_resources=$(jq '.summary.total_changed' "$OUTPUT_FILE")

    echo ""
    echo "=============================================="
    echo "       INFRASTRUCTURE DRIFT SUMMARY"
    echo "       Mode: DISCOVERY (Unmanaged Resources)"
    echo "=============================================="
    echo "Total resources:         $total_resources"
    echo -e "${GREEN}Managed (no drift):      $managed_resources${NC}"
    echo -e "${YELLOW}Unmanaged (not in IaC):  $unmanaged_resources${NC}"
    echo -e "${RED}Missing (deleted):       $missing_resources${NC}"
    echo -e "${YELLOW}Changed (drift):         $changed_resources${NC}"
    echo "=============================================="
    echo "AWS Profile:             $AWS_PROFILE"
    echo "AWS Region:              $AWS_REGION"
    echo "Environment:             ${ENVIRONMENT:-all}"
    echo "Resource Type Filter:    ${RESOURCE_TYPE:-all}"
    echo "=============================================="
    echo "Full report saved to: $OUTPUT_FILE"
    echo ""

    if [ $DRIFT_DETECTED -eq 1 ]; then
        log_warning "Drift detected!"

        if [ "$unmanaged_resources" -gt 0 ]; then
            echo ""
            log_warning "Unmanaged resources (not in Terraform):"
            jq -r '.driftctl_details.unmanaged[]? | "  - \(.type): \(.id)"' "$OUTPUT_FILE" | head -20
            if [ "$unmanaged_resources" -gt 20 ]; then
                echo "  ... and $((unmanaged_resources - 20)) more"
            fi
        fi
    fi
}

#################################################
# MODE 2: CONFIGURATION MODE (Find Config Drift)
#################################################

run_config_mode() {
    log_mode "Running CONFIGURATION MODE - Checking managed resource drift"
    echo ""

    if [ "$ALL_STACKS" == true ]; then
        run_config_all_stacks
    else
        run_config_single_stack "$STACK_PATH"
    fi
}

run_config_single_stack() {
    local stack_path="$1"

    log_info "Stack: $stack_path"
    echo ""

    cd "$PROJECT_ROOT/$stack_path" || {
        log_error "Stack not found: $stack_path"
        exit 1
    }

    # Check if valid stack
    if [ ! -f "stack.tm.hcl" ]; then
        log_error "Not a valid Terramate stack (no stack.tm.hcl found)"
        exit 1
    fi

    # Initialize if needed
    if [ ! -d ".terraform" ]; then
        log_info "Initializing Terraform (downloading real state)..."
        if ! aws-vault exec "$AWS_PROFILE" -- tofu init -no-color > /dev/null 2>&1; then
            log_error "Failed to initialize Terraform"
            log_warning "Check OpenTofu version or backend configuration"
            exit 1
        fi
        log_success "Initialized with real state from S3"
    fi

    # Run tofu plan
    log_info "Running tofu plan (checking configuration drift)..."
    echo ""
    echo -e "${CYAN}╔════════════════════════════════════════════════════════════╗${NC}"
    echo -e "${CYAN}║          CONFIGURATION DRIFT DETECTION                     ║${NC}"
    echo -e "${CYAN}║          Stack: $(basename $stack_path)${NC}"
    echo -e "${CYAN}╚════════════════════════════════════════════════════════════╝${NC}"
    echo ""

    local plan_output=$(mktemp)
    local plan_json=$(mktemp)

    if aws-vault exec "$AWS_PROFILE" -- tofu plan -detailed-exitcode -no-color -out=drift.tfplan 2>&1 | tee "$plan_output"; then
        EXIT_CODE=0
    else
        EXIT_CODE=$?
    fi

    # Convert plan to JSON for analysis
    if [ -f "drift.tfplan" ]; then
        aws-vault exec "$AWS_PROFILE" -- tofu show -json drift.tfplan > "$plan_json" 2>/dev/null || true
    fi

    echo ""

    case $EXIT_CODE in
        0)
            log_success "✅ No drift detected - Infrastructure matches Terraform"
            ;;
        2)
            log_warning "⚠️  DRIFT DETECTED - Configuration changes found"
            DRIFT_DETECTED=1
            echo ""

            # Show detailed changes
            log_info "Detailed Changes (like Terramate Cloud):"
            echo ""
            echo -e "${CYAN}╔════════════════════════════════════════════════════════════╗${NC}"
            echo -e "${CYAN}║          RESOURCE CHANGES                                  ║${NC}"
            echo -e "${CYAN}╚════════════════════════════════════════════════════════════╝${NC}"
            echo ""

            # Extract and format changes
            grep -A 100 "will be updated in-place\|will be created\|will be destroyed\|~ \|+ \|- " "$plan_output" | head -200

            echo ""
            echo -e "${CYAN}╔════════════════════════════════════════════════════════════╗${NC}"
            echo -e "${CYAN}║          PLAN SUMMARY                                      ║${NC}"
            echo -e "${CYAN}╚════════════════════════════════════════════════════════════╝${NC}"
            echo ""

            grep "Plan:" "$plan_output" || echo "Plan summary not found"

            # Generate structured report
            generate_config_report "$stack_path" "$plan_json" "$EXIT_CODE"
            ;;
        1)
            log_error "❌ Error occurred during plan"
            cat "$plan_output"
            rm -f "$plan_output" "$plan_json"
            exit 1
            ;;
    esac

    rm -f "$plan_output" "$plan_json"
}

run_config_all_stacks() {
    log_info "Finding all Terramate stacks..."

    cd "$PROJECT_ROOT/terraform" || exit 1

    # Find all stacks
    local stacks
    if ! stacks=$(find . -name "stack.tm.hcl" -type f | sed 's|/stack.tm.hcl||' | sed 's|^\./||' | grep -v ".terraform"); then
        log_error "No stacks found"
        exit 1
    fi

    local stack_count
    stack_count=$(echo "$stacks" | wc -l | tr -d ' ')

    log_info "Found $stack_count stacks"
    echo ""

    local drift_count=0
    local no_drift_count=0
    local error_count=0

    while IFS= read -r stack; do
        echo ""
        log_info "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
        log_info "Checking stack: $stack"
        log_info "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"

        if run_config_single_stack "terraform/$stack"; then
            ((no_drift_count++))
        else
            if [ $? -eq 2 ]; then
                ((drift_count++))
            else
                ((error_count++))
            fi
        fi
    done <<< "$stacks"

    # Final summary
    echo ""
    echo ""
    log_info "╔════════════════════════════════════════════════════════════╗"
    log_info "║          COMPLETE DRIFT DETECTION SUMMARY                 ║"
    log_info "╚════════════════════════════════════════════════════════════╝"
    echo ""
    echo "Total stacks checked:     $stack_count"
    echo -e "${GREEN}No drift:${NC}                 $no_drift_count"
    echo -e "${YELLOW}Drift detected:${NC}           $drift_count"
    echo -e "${RED}Errors:${NC}                   $error_count"
    echo ""
}

generate_config_report() {
    local stack_path="$1"
    local plan_json="$2"
    local exit_code="$3"

    cat > "$OUTPUT_FILE" <<EOF
{
  "scan_date": "$(date -u +"%Y-%m-%dT%H:%M:%SZ")",
  "scan_type": "configuration",
  "mode": "managed_resource_drift",
  "tool": "tofu plan",
  "stack": "$stack_path",
  "aws_profile": "$AWS_PROFILE",
  "aws_region": "$AWS_REGION",
  "summary": {
    "drift_detected": $([ $exit_code -eq 2 ] && echo "true" || echo "false"),
    "exit_code": $exit_code
  }
}
EOF

    # Add plan JSON if available
    if [ -f "$plan_json" ] && [ -s "$plan_json" ]; then
        jq -s '.[0] * {plan_details: .[1]}' "$OUTPUT_FILE" "$plan_json" > "${OUTPUT_FILE}.tmp"
        mv "${OUTPUT_FILE}.tmp" "$OUTPUT_FILE"
    fi

    log_info "Configuration drift report saved to: $OUTPUT_FILE"
}

# Cleanup
cleanup() {
    if [ -f "$PROJECT_ROOT/driftctl.log" ]; then
        rm -f "$PROJECT_ROOT/driftctl.log"
    fi
}

trap cleanup EXIT

###################
# MAIN EXECUTION
###################

main() {
    echo ""
    log_info "╔════════════════════════════════════════════════════════════╗"
    log_info "║     ENHANCED DRIFT DETECTION - TWO-MODE SYSTEM            ║"
    log_info "╚════════════════════════════════════════════════════════════╝"
    echo ""

    parse_args "$@"
    validate_mode
    check_requirements
    verify_aws_auth

    echo ""

    if [[ "$MODE" == "discovery" ]]; then
        log_mode "Mode: DISCOVERY - Finding unmanaged resources (shadow IT)"
        log_info "This will show what exists in AWS but not in Terraform"
        run_discovery_mode
    else
        log_mode "Mode: CONFIGURATION - Checking managed resource drift"
        log_info "This will show what changed in Terraform-managed resources"
        run_config_mode
    fi

    echo ""

    # Exit with appropriate code
    if [ $DRIFT_DETECTED -eq 1 ]; then
        log_warning "Drift detected. Exiting with code 2."
        exit 2
    else
        log_success "No drift detected. Exiting with code 0."
        exit 0
    fi
}

# Run main
main "$@"
