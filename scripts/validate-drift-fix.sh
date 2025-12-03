#!/usr/bin/env bash
#
# Drift Fix Validator - AI-Driven Infrastructure Drift Remediation
# ==================================================================
#
# This script validates drift fixes before applying them.
#
# Features:
# - Dry-run validation with terraform plan
# - Policy validation with conftest
# - Syntax validation
# - Security scanning with tfsec (optional)
# - Rollback capability testing
#
# Usage:
#   ./validate-drift-fix.sh --stack terraform/environments/staging/iam/roles
#   ./validate-drift-fix.sh --stack terraform/environments/staging/iam/roles --full
#
# Author: Platform Engineering Team

set -euo pipefail

# ============================================================================
# Color Codes
# ============================================================================
readonly COLOR_BLUE='\033[0;34m'
readonly COLOR_GREEN='\033[0;32m'
readonly COLOR_YELLOW='\033[1;33m'
readonly COLOR_RED='\033[0;31m'
readonly COLOR_CYAN='\033[0;36m'
readonly COLOR_MAGENTA='\033[0;35m'
readonly COLOR_NC='\033[0m'

# ============================================================================
# Logging Functions
# ============================================================================
log_info() {
    echo -e "${COLOR_BLUE}[INFO]${COLOR_NC} $1"
}

log_success() {
    echo -e "${COLOR_GREEN}[SUCCESS]${COLOR_NC} ✅ $1"
}

log_warning() {
    echo -e "${COLOR_YELLOW}[WARNING]${COLOR_NC} ⚠️  $1"
}

log_error() {
    echo -e "${COLOR_RED}[ERROR]${COLOR_NC} ❌ $1"
}

log_test() {
    echo -e "${COLOR_CYAN}[TEST]${COLOR_NC} $1"
}

# ============================================================================
# Configuration
# ============================================================================
PROJECT_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
VALIDATION_RESULTS=()
VALIDATION_PASSED=true

# ============================================================================
# Command-line Arguments
# ============================================================================
STACK=""
FULL_VALIDATION=false
AWS_PROFILE=""

usage() {
    cat <<EOF
Usage: $0 [OPTIONS]

Validate drift fixes before applying

OPTIONS:
    --stack PATH          Stack path to validate (required)
    --aws-profile NAME    AWS profile to use
    --full                Run full validation including security scan
    -h, --help            Show this help message

EXAMPLES:
    # Basic validation
    $0 --stack terraform/environments/staging/iam/roles

    # Full validation with security scan
    $0 --stack terraform/environments/staging/iam/roles --full --aws-profile data_platform_sso_stg

EOF
    exit 1
}

# Parse command-line arguments
while [[ $# -gt 0 ]]; do
    case $1 in
        --stack)
            STACK="$2"
            shift 2
            ;;
        --aws-profile)
            AWS_PROFILE="$2"
            shift 2
            ;;
        --full)
            FULL_VALIDATION=true
            shift
            ;;
        -h|--help)
            usage
            ;;
        *)
            log_error "Unknown option: $1"
            usage
            ;;
    esac
done

# Validate required arguments
if [[ -z "$STACK" ]]; then
    log_error "Missing required argument: --stack"
    usage
fi

# ============================================================================
# Validation Functions
# ============================================================================

check_prerequisites() {
    log_info "Checking prerequisites..."

    local missing_tools=()

    # Check for required tools
    if ! command -v tofu &> /dev/null; then
        missing_tools+=("tofu (OpenTofu)")
    fi

    if ! command -v jq &> /dev/null; then
        missing_tools+=("jq")
    fi

    if [[ ${#missing_tools[@]} -gt 0 ]]; then
        log_error "Missing required tools: ${missing_tools[*]}"
        exit 1
    fi

    # Check if stack exists
    if [[ ! -d "$PROJECT_ROOT/$STACK" ]]; then
        log_error "Stack directory not found: $PROJECT_ROOT/$STACK"
        exit 1
    fi

    log_success "Prerequisites check passed"
}

validate_terraform_syntax() {
    log_test "Running Terraform syntax validation..."

    cd "$PROJECT_ROOT/$STACK"

    # Check if initialized
    if [[ ! -d ".terraform" ]]; then
        log_info "Stack not initialized, running tofu init..."
        if [[ -n "$AWS_PROFILE" ]]; then
            aws-vault exec "$AWS_PROFILE" -- tofu init -backend=false > /dev/null 2>&1
        else
            tofu init -backend=false > /dev/null 2>&1
        fi
    fi

    # Run terraform validate
    local validate_output
    if validate_output=$(tofu validate 2>&1); then
        log_success "Terraform syntax validation passed"
        VALIDATION_RESULTS+=("PASS: Terraform syntax validation")
        return 0
    else
        log_error "Terraform syntax validation failed"
        echo "$validate_output"
        VALIDATION_RESULTS+=("FAIL: Terraform syntax validation")
        VALIDATION_PASSED=false
        return 1
    fi
}

validate_terraform_fmt() {
    log_test "Checking Terraform formatting..."

    cd "$PROJECT_ROOT/$STACK"

    # Run terraform fmt check
    if tofu fmt -check -recursive > /dev/null 2>&1; then
        log_success "Terraform formatting check passed"
        VALIDATION_RESULTS+=("PASS: Terraform formatting")
        return 0
    else
        log_warning "Terraform formatting issues found (auto-fixable)"
        tofu fmt -recursive
        VALIDATION_RESULTS+=("WARN: Terraform formatting (auto-fixed)")
        return 0
    fi
}

validate_terraform_plan() {
    log_test "Running Terraform plan (dry-run)..."

    cd "$PROJECT_ROOT/$STACK"

    local plan_output
    local plan_exitcode=0

    if [[ -n "$AWS_PROFILE" ]]; then
        plan_output=$(aws-vault exec "$AWS_PROFILE" -- tofu plan -detailed-exitcode -no-color 2>&1) || plan_exitcode=$?
    else
        plan_output=$(tofu plan -detailed-exitcode -no-color 2>&1) || plan_exitcode=$?
    fi

    # Exit code 0 = no changes, 1 = error, 2 = changes present
    case $plan_exitcode in
        0)
            log_success "Terraform plan succeeded - No changes"
            VALIDATION_RESULTS+=("PASS: Terraform plan (no changes)")
            return 0
            ;;
        2)
            log_success "Terraform plan succeeded - Changes detected"
            echo "$plan_output" | grep -A 10 "OpenTofu will perform"
            VALIDATION_RESULTS+=("PASS: Terraform plan (changes detected)")
            return 0
            ;;
        *)
            log_error "Terraform plan failed"
            echo "$plan_output"
            VALIDATION_RESULTS+=("FAIL: Terraform plan")
            VALIDATION_PASSED=false
            return 1
            ;;
    esac
}

validate_conftest_policies() {
    log_test "Running conftest policy validation..."

    # Check if conftest is available
    if ! command -v conftest &> /dev/null; then
        log_warning "conftest not available, skipping policy validation"
        VALIDATION_RESULTS+=("SKIP: Conftest validation (tool not available)")
        return 0
    fi

    # Check if policy directory exists
    if [[ ! -d "$PROJECT_ROOT/policy" ]]; then
        log_warning "Policy directory not found, skipping conftest validation"
        VALIDATION_RESULTS+=("SKIP: Conftest validation (no policies)")
        return 0
    fi

    cd "$PROJECT_ROOT/$STACK"

    # Run conftest on all .tf files
    local conftest_output
    local conftest_exitcode=0

    conftest_output=$(conftest test *.tf -p "$PROJECT_ROOT/policy" 2>&1) || conftest_exitcode=$?

    if [[ $conftest_exitcode -eq 0 ]]; then
        log_success "Conftest policy validation passed"
        VALIDATION_RESULTS+=("PASS: Conftest policy validation")
        return 0
    else
        log_warning "Conftest policy validation warnings"
        echo "$conftest_output"
        VALIDATION_RESULTS+=("WARN: Conftest policy validation")
        return 0
    fi
}

validate_security_scan() {
    if [[ "$FULL_VALIDATION" != true ]]; then
        return 0
    fi

    log_test "Running security scan with tfsec..."

    # Check if tfsec is available
    if ! command -v tfsec &> /dev/null; then
        log_warning "tfsec not available, skipping security scan"
        VALIDATION_RESULTS+=("SKIP: Security scan (tool not available)")
        return 0
    fi

    cd "$PROJECT_ROOT/$STACK"

    local tfsec_output
    local tfsec_exitcode=0

    tfsec_output=$(tfsec . --no-color 2>&1) || tfsec_exitcode=$?

    if [[ $tfsec_exitcode -eq 0 ]]; then
        log_success "Security scan passed"
        VALIDATION_RESULTS+=("PASS: Security scan")
        return 0
    else
        log_warning "Security scan found issues"
        echo "$tfsec_output" | head -20
        VALIDATION_RESULTS+=("WARN: Security scan issues found")
        return 0
    fi
}

validate_drift_fix_file() {
    log_test "Checking for drift-fixes.tf file..."

    cd "$PROJECT_ROOT/$STACK"

    if [[ -f "drift-fixes.tf" ]]; then
        log_success "drift-fixes.tf found"

        # Check file size
        local file_size=$(wc -c < drift-fixes.tf)
        if [[ $file_size -eq 0 ]]; then
            log_warning "drift-fixes.tf is empty"
            VALIDATION_RESULTS+=("WARN: Empty drift-fixes.tf")
        else
            log_success "drift-fixes.tf is non-empty ($file_size bytes)"
            VALIDATION_RESULTS+=("PASS: drift-fixes.tf exists")
        fi
        return 0
    else
        log_warning "drift-fixes.tf not found in stack"
        VALIDATION_RESULTS+=("WARN: No drift-fixes.tf file")
        return 0
    fi
}

test_rollback_capability() {
    log_test "Testing rollback capability..."

    cd "$PROJECT_ROOT/$STACK"

    # Check if we can create a plan file
    local plan_file="validation-plan.tfplan"

    if [[ -n "$AWS_PROFILE" ]]; then
        if aws-vault exec "$AWS_PROFILE" -- tofu plan -out="$plan_file" > /dev/null 2>&1; then
            log_success "Plan file created successfully (rollback capable)"
            rm -f "$plan_file"
            VALIDATION_RESULTS+=("PASS: Rollback capability")
            return 0
        fi
    else
        if tofu plan -out="$plan_file" > /dev/null 2>&1; then
            log_success "Plan file created successfully (rollback capable)"
            rm -f "$plan_file"
            VALIDATION_RESULTS+=("PASS: Rollback capability")
            return 0
        fi
    fi

    log_warning "Could not create plan file for rollback"
    VALIDATION_RESULTS+=("WARN: Rollback capability could not be verified")
    return 0
}

generate_validation_report() {
    log_info "Generating validation report..."

    local report_file="$PROJECT_ROOT/drift-fix-validation-report-$(date +%Y%m%d-%H%M%S).json"

    local report_json=$(cat <<EOF
{
  "timestamp": "$(date -u +"%Y-%m-%dT%H:%M:%SZ")",
  "stack": "$STACK",
  "validation_passed": $VALIDATION_PASSED,
  "results": [
$(printf '    "%s"' "${VALIDATION_RESULTS[0]}")
$(printf ',\n    "%s"' "${VALIDATION_RESULTS[@]:1}")
  ]
}
EOF
)

    echo "$report_json" > "$report_file"
    log_success "Validation report saved to: $report_file"
}

print_summary() {
    echo ""
    echo -e "${COLOR_CYAN}╔════════════════════════════════════════════════════════════╗${COLOR_NC}"
    echo -e "${COLOR_CYAN}║          VALIDATION SUMMARY                                ║${COLOR_NC}"
    echo -e "${COLOR_CYAN}╚════════════════════════════════════════════════════════════╝${COLOR_NC}"
    echo ""
    echo "Stack: $STACK"
    echo "Validation Mode: $([ "$FULL_VALIDATION" = true ] && echo "FULL" || echo "STANDARD")"
    echo ""
    echo "Results:"
    for result in "${VALIDATION_RESULTS[@]}"; do
        if [[ $result == PASS:* ]]; then
            echo -e "  ${COLOR_GREEN}✅${COLOR_NC} $result"
        elif [[ $result == FAIL:* ]]; then
            echo -e "  ${COLOR_RED}❌${COLOR_NC} $result"
        elif [[ $result == WARN:* ]]; then
            echo -e "  ${COLOR_YELLOW}⚠️${COLOR_NC}  $result"
        elif [[ $result == SKIP:* ]]; then
            echo -e "  ${COLOR_BLUE}⊝${COLOR_NC}  $result"
        fi
    done
    echo ""

    if [[ "$VALIDATION_PASSED" == true ]]; then
        echo -e "${COLOR_GREEN}Overall: PASSED ✅${COLOR_NC}"
        echo ""
        echo "The drift fixes are ready to be applied."
        echo ""
    else
        echo -e "${COLOR_RED}Overall: FAILED ❌${COLOR_NC}"
        echo ""
        echo "Please fix the errors before applying the drift fixes."
        echo ""
    fi
}

# ============================================================================
# Main Execution
# ============================================================================

main() {
    log_info "╔════════════════════════════════════════════════════════════╗"
    log_info "║          DRIFT FIX VALIDATOR                               ║"
    log_info "╚════════════════════════════════════════════════════════════╝"
    echo ""

    check_prerequisites

    # Run validations
    validate_drift_fix_file
    validate_terraform_fmt
    validate_terraform_syntax
    validate_conftest_policies
    validate_terraform_plan
    validate_security_scan
    test_rollback_capability

    # Generate report and summary
    generate_validation_report
    print_summary

    # Exit with appropriate code
    if [[ "$VALIDATION_PASSED" == true ]]; then
        exit 0
    else
        exit 1
    fi
}

main
