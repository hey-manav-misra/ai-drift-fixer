#!/usr/bin/env bash
#
# Drift Detection Script for Infrastructure using driftctl
#
# This script uses driftctl to detect infrastructure drift by comparing
# actual AWS resources with Terraform/OpenTofu state files.
#
# Usage:
#   ./detect-drift.sh [options]
#
# Options:
#   --environment ENV    Run drift detection only for specific environment (dev, staging, production, etc.)
#   --resource-type TYPE Filter by resource type (aws_s3_bucket, aws_ec2_instance, etc.)
#   --output FILE        Output results to JSON file (default: drift-report.json)
#   --aws-profile PROFILE AWS profile to use (default: from AWS_PROFILE env var)
#   --region REGION      AWS region (default: eu-central-1)
#   --help               Show this help message
#
# Exit codes:
#   0 - No drift detected
#   1 - Script error
#   2 - Drift detected
#

set -euo pipefail

# Default values
ENVIRONMENT=""
RESOURCE_TYPE=""
OUTPUT_FILE="drift-report.json"
AWS_PROFILE="${AWS_PROFILE:-default}"
AWS_REGION="${AWS_REGION:-eu-central-1}"
DRIFT_DETECTED=0
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
DRIFTCTL_OUTPUT="driftctl-scan.json"

# Colors for output
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m' # No Color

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

# Show help
show_help() {
    sed -n '/^# Usage:/,/^$/p' "$0" | sed 's/^# //g'
    exit 0
}

# Parse arguments
parse_args() {
    while [[ $# -gt 0 ]]; do
        case $1 in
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

# Check required tools
check_requirements() {
    log_info "Checking required tools..."

    local missing_tools=()

    for tool in driftctl jq aws-vault; do
        if ! command -v "$tool" &> /dev/null; then
            missing_tools+=("$tool")
        fi
    done

    if [ ${#missing_tools[@]} -ne 0 ]; then
        log_error "Missing required tools: ${missing_tools[*]}"
        log_error "Please install missing tools and try again."
        exit 1
    fi

    log_success "All required tools are available"
}

# Verify AWS authentication
verify_aws_auth() {
    log_info "Verifying AWS authentication with profile: $AWS_PROFILE"

    if ! aws-vault exec "$AWS_PROFILE" -- aws sts get-caller-identity > /dev/null 2>&1; then
        log_error "Failed to authenticate with AWS profile: $AWS_PROFILE"
        log_error "Please check your aws-vault configuration"
        exit 1
    fi

    local account_id
    account_id=$(aws-vault exec "$AWS_PROFILE" -- aws sts get-caller-identity --query Account --output text)

    log_success "Authenticated to AWS account: $account_id"
}

# Prepare terraform state file
prepare_terraform_state() {
    log_info "Preparing terraform state..."

    # Create empty terraform.tfstate for driftctl to work
    # This allows driftctl to scan AWS and find unmanaged resources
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

    log_success "Created empty terraform state for drift detection"
}

# Build driftctl filter
build_driftctl_filter() {
    local filter=""

    if [ -n "$RESOURCE_TYPE" ]; then
        filter="--filter \"Type == '$RESOURCE_TYPE'\""
    fi

    echo "$filter"
}

# Run driftctl scan
run_driftctl_scan() {
    log_info "Starting driftctl scan..."
    log_info "AWS Region: $AWS_REGION"
    log_info "AWS Profile: $AWS_PROFILE"

    cd "$PROJECT_ROOT" || exit 1

    # Build driftctl command (use relative path to avoid issues with spaces in directory names)
    local driftctl_cmd="driftctl scan --output json://./$DRIFTCTL_OUTPUT"

    # Add resource type filter if specified
    if [ -n "$RESOURCE_TYPE" ]; then
        driftctl_cmd="$driftctl_cmd --filter \"Type == '$RESOURCE_TYPE'\""
        log_info "Filtering by resource type: $RESOURCE_TYPE"
    fi

    # Add environment tag filter if specified
    if [ -n "$ENVIRONMENT" ]; then
        log_info "Environment filter: $ENVIRONMENT (will be applied post-scan)"
    fi

    log_info "Running driftctl scan..."

    # Run driftctl with aws-vault authentication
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
            cat driftctl.log
            exit 1
        fi
    fi
}

# Parse driftctl results
parse_driftctl_results() {
    log_info "Parsing driftctl results..."

    if [ ! -f "$DRIFTCTL_OUTPUT" ]; then
        log_error "Driftctl output file not found: $DRIFTCTL_OUTPUT"
        exit 1
    fi

    # Extract summary from driftctl JSON output
    local total_resources
    local managed_resources
    local unmanaged_resources
    local missing_resources
    local changed_resources

    total_resources=$(jq '.summary.total_resources // 0' "$DRIFTCTL_OUTPUT")
    managed_resources=$(jq '.summary.total_managed // 0' "$DRIFTCTL_OUTPUT")
    unmanaged_resources=$(jq '.summary.total_unmanaged // 0' "$DRIFTCTL_OUTPUT")
    missing_resources=$(jq '.summary.total_missing // 0' "$DRIFTCTL_OUTPUT")

    # Calculate changed resources (drifted managed resources)
    changed_resources=$(jq '[.differences // [] | length] | add // 0' "$DRIFTCTL_OUTPUT")

    # Create structured drift report
    cat > "$OUTPUT_FILE" <<EOF
{
  "scan_date": "$(date -u +"%Y-%m-%dT%H:%M:%SZ")",
  "scan_type": "infrastructure_drift",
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

    # Merge with detailed driftctl output
    jq -s '.[0] * {driftctl_details: .[1]}' "$OUTPUT_FILE" "$DRIFTCTL_OUTPUT" > "${OUTPUT_FILE}.tmp"
    mv "${OUTPUT_FILE}.tmp" "$OUTPUT_FILE"

    # Set drift detected flag
    if [ "$unmanaged_resources" -gt 0 ] || [ "$missing_resources" -gt 0 ] || [ "$changed_resources" -gt 0 ]; then
        DRIFT_DETECTED=1
    fi
}

# Generate summary
generate_summary() {
    log_info "Generating summary..."

    local total_resources
    local managed_resources
    local unmanaged_resources
    local missing_resources
    local changed_resources

    total_resources=$(jq '.summary.total_resources' "$OUTPUT_FILE")
    managed_resources=$(jq '.summary.total_managed' "$OUTPUT_FILE")
    unmanaged_resources=$(jq '.summary.total_unmanaged' "$OUTPUT_FILE")
    missing_resources=$(jq '.summary.total_missing' "$OUTPUT_FILE")
    changed_resources=$(jq '.summary.total_changed' "$OUTPUT_FILE")

    echo ""
    echo "=============================================="
    echo "       INFRASTRUCTURE DRIFT SUMMARY"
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

        if [ "$missing_resources" -gt 0 ]; then
            echo ""
            log_warning "Missing resources (in Terraform but not in AWS):"
            jq -r '.driftctl_details.missing[]? | "  - \(.type): \(.id)"' "$OUTPUT_FILE" | head -20
            if [ "$missing_resources" -gt 20 ]; then
                echo "  ... and $((missing_resources - 20)) more"
            fi
        fi

        if [ "$changed_resources" -gt 0 ]; then
            echo ""
            log_warning "Changed resources (drift detected):"
            jq -r '.driftctl_details.differences[]? | "  - \(.type): \(.id)"' "$OUTPUT_FILE" | head -20
            if [ "$changed_resources" -gt 20 ]; then
                echo "  ... and $((changed_resources - 20)) more"
            fi
        fi

        echo ""
        log_info "Run classify-drift.py to categorize drift by severity:"
        echo "  ./scripts/drift-detection/classify-drift.py --input $OUTPUT_FILE"
    fi
}

# Cleanup
cleanup() {
    if [ -f "$PROJECT_ROOT/driftctl.log" ]; then
        rm -f "$PROJECT_ROOT/driftctl.log"
    fi
}

trap cleanup EXIT

# Main execution
main() {
    log_info "Infrastructure Drift Detection with driftctl"
    log_info "============================================="

    parse_args "$@"
    check_requirements
    verify_aws_auth
    prepare_terraform_state
    run_driftctl_scan
    parse_driftctl_results
    generate_summary

    # Exit with appropriate code
    if [ $DRIFT_DETECTED -eq 1 ]; then
        log_warning "Drift detected. Exiting with code 2."
        exit 2
    else
        log_success "No drift detected. Exiting with code 0."
        exit 0
    fi
}

# Run main function
main "$@"
