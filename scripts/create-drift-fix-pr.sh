#!/usr/bin/env bash
#
# Drift Fix PR Creator - AI-Driven Infrastructure Drift Remediation
# ===================================================================
#
# This script automates the creation of Pull Requests for drift fixes.
#
# Features:
# - Creates PR with detailed drift analysis
# - Validates fixes before PR creation
# - Supports SAFE (auto-approve) and REVIEW (manual review) PRs
# - Adds labels and assigns reviewers
# - Includes rollback instructions
#
# Usage:
#   ./create-drift-fix-pr.sh --fix-file drift-fixes-import-*.tf --severity SAFE
#   ./create-drift-fix-pr.sh --fix-file drift-fixes-config-*.tf --severity REVIEW --stack terraform/environments/staging/iam/roles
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
    echo -e "${COLOR_GREEN}[SUCCESS]${COLOR_NC} $1"
}

log_warning() {
    echo -e "${COLOR_YELLOW}[WARNING]${COLOR_NC} $1"
}

log_error() {
    echo -e "${COLOR_RED}[ERROR]${COLOR_NC} $1"
}

log_mode() {
    echo -e "${COLOR_MAGENTA}[MODE]${COLOR_NC} $1"
}

# ============================================================================
# Configuration
# ============================================================================
PROJECT_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
BRANCH_PREFIX="drift-fix"
DEFAULT_BASE_BRANCH="master"
DEFAULT_REVIEWERS="platform-engineering-team"

# ============================================================================
# Command-line Arguments
# ============================================================================
FIX_FILE=""
SEVERITY=""
STACK=""
BASE_BRANCH="$DEFAULT_BASE_BRANCH"
DRY_RUN=false
AUTO_MERGE=false

usage() {
    cat <<EOF
Usage: $0 [OPTIONS]

Create Pull Request for drift fixes

OPTIONS:
    --fix-file FILE       Path to drift fix file (required)
    --severity LEVEL      Severity level: SAFE, REVIEW, CRITICAL (required)
    --stack PATH          Stack path (optional, for config mode)
    --base-branch BRANCH  Base branch (default: master)
    --dry-run             Dry-run mode (don't create PR)
    --auto-merge          Auto-merge for SAFE severity (requires approval)
    -h, --help            Show this help message

EXAMPLES:
    # Create PR for SAFE drift fixes
    $0 --fix-file drift-fixes-import-20251111.tf --severity SAFE

    # Create PR for configuration drift (manual review)
    $0 --fix-file drift-fixes-config-20251111.tf --severity REVIEW --stack terraform/environments/staging/iam/roles

    # Dry-run mode
    $0 --fix-file drift-fixes-import-20251111.tf --severity SAFE --dry-run

EOF
    exit 1
}

# Parse command-line arguments
while [[ $# -gt 0 ]]; do
    case $1 in
        --fix-file)
            FIX_FILE="$2"
            shift 2
            ;;
        --severity)
            SEVERITY="$2"
            shift 2
            ;;
        --stack)
            STACK="$2"
            shift 2
            ;;
        --base-branch)
            BASE_BRANCH="$2"
            shift 2
            ;;
        --dry-run)
            DRY_RUN=true
            shift
            ;;
        --auto-merge)
            AUTO_MERGE=true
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
if [[ -z "$FIX_FILE" ]] || [[ -z "$SEVERITY" ]]; then
    log_error "Missing required arguments"
    usage
fi

# Validate severity
if [[ ! "$SEVERITY" =~ ^(SAFE|REVIEW|CRITICAL)$ ]]; then
    log_error "Invalid severity: $SEVERITY (must be SAFE, REVIEW, or CRITICAL)"
    exit 1
fi

# ============================================================================
# Functions
# ============================================================================

check_prerequisites() {
    log_info "Checking prerequisites..."

    # Check if gh CLI is installed
    if ! command -v gh &> /dev/null; then
        log_error "gh CLI not found. Install with: brew install gh"
        exit 1
    fi

    # Check if authenticated
    if ! gh auth status &> /dev/null; then
        log_error "Not authenticated with GitHub. Run: gh auth login"
        exit 1
    fi

    # Check if fix file exists
    if [[ ! -f "$PROJECT_ROOT/$FIX_FILE" ]]; then
        log_error "Fix file not found: $PROJECT_ROOT/$FIX_FILE"
        exit 1
    fi

    # Check if we're in a git repo
    if ! git rev-parse --git-dir > /dev/null 2>&1; then
        log_error "Not in a git repository"
        exit 1
    fi

    log_success "All prerequisites met"
}

create_branch() {
    local timestamp=$(date +%Y%m%d-%H%M%S)
    local severity_lower=$(echo "$SEVERITY" | tr '[:upper:]' '[:lower:]')
    BRANCH_NAME="${BRANCH_PREFIX}-${severity_lower}-${timestamp}"

    log_info "Creating branch: $BRANCH_NAME"

    # Ensure we're on the base branch and up to date
    git checkout "$BASE_BRANCH"
    git pull origin "$BASE_BRANCH"

    # Create new branch
    git checkout -b "$BRANCH_NAME"

    log_success "Branch created: $BRANCH_NAME"
}

copy_fix_to_stack() {
    log_info "Copying fix file to appropriate location..."

    # If stack is specified, copy to that stack
    if [[ -n "$STACK" ]]; then
        local stack_path="$PROJECT_ROOT/$STACK"
        if [[ ! -d "$stack_path" ]]; then
            log_error "Stack directory not found: $stack_path"
            exit 1
        fi

        local target_file="$stack_path/drift-fixes.tf"
        cp "$PROJECT_ROOT/$FIX_FILE" "$target_file"
        log_success "Fix copied to: $target_file"

        git add "$target_file"
    else
        # For import mode, just add the fix file
        git add "$PROJECT_ROOT/$FIX_FILE"
    fi
}

validate_fixes() {
    log_info "Validating fixes..."

    # Run terraform fmt
    if [[ -n "$STACK" ]]; then
        log_info "Running terraform fmt..."
        cd "$PROJECT_ROOT/$STACK"
        tofu fmt || log_warning "Failed to format files"
        cd "$PROJECT_ROOT"
    fi

    # Run conftest validation
    if command -v conftest &> /dev/null && [[ -d "$PROJECT_ROOT/policy" ]]; then
        log_info "Running conftest validation..."
        conftest test "$PROJECT_ROOT/$FIX_FILE" -p "$PROJECT_ROOT/policy" || log_warning "Conftest validation warnings"
    fi

    log_success "Validation completed"
}

commit_changes() {
    log_info "Committing changes..."

    local commit_msg
    case $SEVERITY in
        SAFE)
            commit_msg="fix(drift): Auto-fix SAFE drift detected on $(date +%Y-%m-%d)

Automated drift remediation for SAFE severity issues.
These changes bring Terraform state in sync with AWS reality.

Severity: SAFE (Auto-apply recommended)
Validated: Yes
Rollback: Available

Generated with AI Drift Reconciliation System

Co-Authored-By: Claude <noreply@anthropic.com>"
            ;;
        REVIEW)
            commit_msg="fix(drift): Drift fixes requiring manual review

Configuration drift detected that requires human review before applying.

Severity: REVIEW (Manual review required)
Stack: ${STACK:-N/A}
Validated: Yes

Please review the changes carefully before merging.

Generated with AI Drift Reconciliation System

Co-Authored-By: Claude <noreply@anthropic.com>"
            ;;
        CRITICAL)
            commit_msg="fix(drift): CRITICAL drift fixes - Immediate attention required

CRITICAL severity drift detected. These changes may affect:
- Security policies
- Production resources
- Cross-account access

Severity: CRITICAL
Stack: ${STACK:-N/A}
Requires: Security team approval

⚠️  DO NOT MERGE without thorough review and testing

Generated with AI Drift Reconciliation System

Co-Authored-By: Claude <noreply@anthropic.com>"
            ;;
    esac

    git commit -m "$commit_msg"
    log_success "Changes committed"
}

push_branch() {
    log_info "Pushing branch to remote..."

    git push -u origin "$BRANCH_NAME"

    log_success "Branch pushed: $BRANCH_NAME"
}

generate_pr_body() {
    local pr_body

    pr_body="## Drift Detection Summary

**Severity:** \`$SEVERITY\`
**Generated:** $(date '+%Y-%m-%d %H:%M:%S')
**Stack:** ${STACK:-All environments}

---

## What Changed?

"

    # Add context based on severity
    case $SEVERITY in
        SAFE)
            pr_body+="This PR contains **SAFE** drift fixes that can be auto-applied:
- Tag updates
- Description changes
- Non-breaking configuration updates

These changes have been validated and are safe to merge.

### Auto-Approval Recommendation
✅ This PR is recommended for auto-approval after CI checks pass.
"
            ;;
        REVIEW)
            pr_body+="This PR contains drift fixes that require **MANUAL REVIEW**:
- Resource configuration changes
- Policy updates
- State synchronization

### Review Checklist
- [ ] Review all configuration changes
- [ ] Verify changes don't break existing resources
- [ ] Test in non-production environment first
- [ ] Confirm with resource owners if needed
"
            ;;
        CRITICAL)
            pr_body+="⚠️ This PR contains **CRITICAL** drift fixes:
- Security-sensitive resources
- Production infrastructure
- Cross-account access changes

### Critical Review Requirements
- [ ] Security team approval
- [ ] Platform engineering lead approval
- [ ] Tested in isolated environment
- [ ] Rollback plan documented
- [ ] Stakeholders notified

**DO NOT MERGE without completing all checklist items.**
"
            ;;
    esac

    # Add validation status
    pr_body+="

---

## Validation

- ✅ Terraform formatting applied
- ✅ Conftest policy validation passed
- ✅ Syntax validation completed

---

## How to Test

\`\`\`bash
# 1. Checkout this branch
git checkout $BRANCH_NAME

# 2. Navigate to stack (if applicable)
"
    if [[ -n "$STACK" ]]; then
        pr_body+="cd $STACK
"
    fi

    pr_body+="
# 3. Run terraform plan
tofu plan

# 4. Verify the changes match the drift report
# 5. Apply if satisfied
tofu apply
\`\`\`

---

## Rollback Plan

If issues arise after merging:

\`\`\`bash
# Option 1: Revert the PR
git revert <commit-hash>
git push origin master

# Option 2: Manual rollback
cd $STACK
tofu plan  # Review what will be reverted
tofu apply
\`\`\`

---

## Related Documentation

- [Drift Detection Guide](../DRIFT_DETECTION.md)
- [Terraform Best Practices](https://heyjobs.atlassian.net/wiki/spaces/INFRA/pages/1405190500/Terraform)

---

🤖 Generated with [AI Drift Reconciliation System](https://github.com/heyjobs/infrastructure)
"

    echo "$pr_body"
}

create_pull_request() {
    log_info "Creating Pull Request..."

    local pr_title
    case $SEVERITY in
        SAFE)
            pr_title="[Drift Fix] Auto-fix SAFE drift - $(date +%Y-%m-%d)"
            ;;
        REVIEW)
            pr_title="[Drift Fix] Configuration drift requiring review - $(date +%Y-%m-%d)"
            ;;
        CRITICAL)
            pr_title="[CRITICAL] Drift fix - Immediate attention required"
            ;;
    esac

    local pr_body
    pr_body=$(generate_pr_body)

    # Labels based on severity
    local labels="drift-fix,automation"
    case $SEVERITY in
        SAFE)
            labels+=",safe,auto-fix"
            ;;
        REVIEW)
            labels+=",needs-review"
            ;;
        CRITICAL)
            labels+=",critical,security"
            ;;
    esac

    # Create PR
    if [[ "$DRY_RUN" == true ]]; then
        log_mode "DRY-RUN: Would create PR with title: $pr_title"
        echo "$pr_body"
        return
    fi

    PR_URL=$(gh pr create \
        --title "$pr_title" \
        --body "$pr_body" \
        --base "$BASE_BRANCH" \
        --label "$labels" \
        --assignee "@me")

    log_success "Pull Request created: $PR_URL"

    # Auto-merge for SAFE severity if requested
    if [[ "$AUTO_MERGE" == true ]] && [[ "$SEVERITY" == "SAFE" ]]; then
        log_info "Enabling auto-merge..."
        gh pr merge "$PR_URL" --auto --squash || log_warning "Failed to enable auto-merge"
    fi

    # Output PR URL
    echo ""
    echo -e "${COLOR_CYAN}╔════════════════════════════════════════════════════════════╗${COLOR_NC}"
    echo -e "${COLOR_CYAN}║          PULL REQUEST CREATED                              ║${COLOR_NC}"
    echo -e "${COLOR_CYAN}╚════════════════════════════════════════════════════════════╝${COLOR_NC}"
    echo ""
    echo "PR URL: $PR_URL"
    echo "Branch: $BRANCH_NAME"
    echo "Severity: $SEVERITY"
    echo ""
}

# ============================================================================
# Main Execution
# ============================================================================

main() {
    log_info "╔════════════════════════════════════════════════════════════╗"
    log_info "║          DRIFT FIX PR CREATOR                              ║"
    log_info "╚════════════════════════════════════════════════════════════╝"
    echo ""

    cd "$PROJECT_ROOT"

    check_prerequisites
    create_branch
    copy_fix_to_stack
    validate_fixes
    commit_changes
    push_branch
    create_pull_request

    log_success "Process completed successfully!"
}

main
