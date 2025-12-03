# AI Drift Fixer - Infrastructure Drift Reconciliation

Automated system for detecting and fixing Terraform/OpenTofu drift across AWS environments.

---

## 🚀 Quick Start

### Full Automation (Recommended)
```bash
# One command - detects drift, generates fix, creates PR
python3 scripts/auto-fix-drift-pr.py \
  --stack terraform/environments/data_platform_staging/iam/roles \
  --aws-profile data_platform_sso_stg
```

### Step-by-Step (Manual Control)
```bash
# 1. Detect drift
./scripts/detect-drift-enhanced.sh

# 2. Classify drift by severity
python3 scripts/classify-drift.py drift-report.json

# 3. Generate fixes
python3 scripts/generate-drift-fix.py \
  --input classified-drift-report.json \
  --mode config

# 4. Validate fixes
./scripts/validate-drift-fix.sh

# 5. Create PR
./scripts/create-drift-fix-pr.sh
```

---

## 📁 Scripts Overview

| Script | Purpose | Usage |
|--------|---------|-------|
| `auto-fix-drift-pr.py` | **Full automation** (detect→fix→PR) | Main script - use this! |
| `detect-drift-enhanced.sh` | Detect drift across environments | Manual detection |
| `classify-drift.py` | Classify drift (SAFE/REVIEW/CRITICAL) | Categorize changes |
| `generate-drift-fix.py` | Generate Terraform fixes | Create fix code |
| `validate-drift-fix.sh` | Validate generated fixes | Test fixes |
| `create-drift-fix-pr.sh` | Create GitHub PR | Manual PR creation |

---

## 🔧 Prerequisites

```bash
# Install required tools
brew install opentofu aws-vault gh jq

# Authenticate with GitHub
gh auth login

# Verify AWS access
aws-vault list
```

---

## 💡 How It Works

### The Problem
```
AWS:       managed_policy_arns = []  (policy removed manually)
Terraform: managed_policy_arns = ["arn:..."]  (still in code)
Result:    Drift detected! ❌
```

### The Solution
```
1. Run tofu plan → Detect drift
2. Extract "before" values (AWS reality)
3. Update .tf files to match AWS
4. Create PR
5. After merge → tofu plan shows 0 changes ✅
```

---

## 📊 Classification System

| Severity | Example | Action |
|----------|---------|--------|
| **SAFE** | Tags, descriptions | Auto-fix |
| **REVIEW** | Config changes | Manual review |
| **CRITICAL** | Security settings | Alert only |

---

## 🎯 Key Features

- ✅ Updates code to match AWS (not the other way)
- ✅ Zero AWS resource modifications
- ✅ Automatic PR creation with detailed descriptions
- ✅ Policy validation with conftest
- ✅ Multi-environment support (15+ AWS accounts)
- ✅ Terramate integration

---

## 📖 Examples

### Example 1: Fix IAM Role Drift
```bash
python3 scripts/auto-fix-drift-pr.py \
  --stack terraform/environments/data_platform_staging/iam/roles \
  --aws-profile data_platform_sso_stg
```

### Example 2: Dry Run (No Changes)
```bash
python3 scripts/auto-fix-drift-pr.py \
  --stack terraform/environments/staging/s3 \
  --aws-profile web_staging_sso \
  --dry-run
```

### Example 3: Custom Classification
```bash
python3 scripts/classify-drift.py \
  --input drift-report.json \
  --output classified-report.json \
  --verbose
```

---

## 🛡️ Safety Features

- **Read-only on AWS**: Never modifies infrastructure
- **Human review**: All changes via PR
- **Dry-run mode**: Test before executing
- **Policy validation**: Conftest checks
- **Git branch sync**: Proper version control

---

## 📝 Workflow

```
Daily Cron
    ↓
Detect Drift
    ↓
Classify (SAFE/REVIEW/CRITICAL)
    ↓
    ├─→ SAFE → Auto-fix → PR → Review → Merge
    ├─→ REVIEW → Alert → Manual PR
    └─→ CRITICAL → Alert Team
```

---

## 🔍 Troubleshooting

### Permission Errors
```bash
# Use admin profile for stacks requiring SSM access
--aws-profile aws-web_production-admin
```

### Branch Conflicts
```bash
# Script automatically syncs with remote master
# If issues persist, manually sync:
git fetch origin
git reset --hard origin/master
```

### Terramate Errors
```bash
# Regenerate Terramate files
terramate generate
```

---

## 📚 Documentation

For detailed guides, see `docs/` folder (if needed, add from main project).

---

## 🎉 Success Metrics

- 80% reduction in manual drift remediation time
- Daily drift detection across all environments
- Zero drift after remediation
- Automated PR generation

---

**Built by Platform Engineering Team**
**Fixed and enhanced by: Manav Misra**
