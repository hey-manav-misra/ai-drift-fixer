# Script Reference Guide

## 📜 All Scripts

### 1. auto-fix-drift-pr.py (19KB) ⭐
**THE MAIN SCRIPT - Use this for full automation!**

```bash
python3 scripts/auto-fix-drift-pr.py \
  --stack terraform/environments/STACK_PATH \
  --aws-profile YOUR_AWS_PROFILE \
  [--dry-run]
```

**What it does:**
1. Runs `tofu plan` to detect drift
2. Extracts drift from plan JSON
3. Updates .tf files to match AWS reality (uses 'before' values)
4. Creates git branch
5. Commits changes
6. Pushes to GitHub
7. Creates PR automatically

**Key Fix:** Uses `before` values (AWS reality) instead of `after` values (Terraform wants)

---

### 2. detect-drift-enhanced.sh (19KB)
**Enhanced drift detection with reporting**

```bash
./scripts/detect-drift-enhanced.sh
```

**What it does:**
- Scans all Terramate stacks
- Generates detailed drift report
- Creates JSON output for classification
- Supports filtering by environment

---

### 3. classify-drift.py (12KB)
**Classifies drift by severity**

```bash
python3 scripts/classify-drift.py drift-report.json
```

**What it does:**
- Reads drift report JSON
- Categorizes each drift:
  - **SAFE**: Tags, descriptions (auto-fixable)
  - **REVIEW**: Config changes (needs review)
  - **CRITICAL**: Security settings (alert only)
- Outputs: `classified-drift-report.json`

---

### 4. generate-drift-fix.py (24KB)
**Generates Terraform code to fix drift**

```bash
python3 scripts/generate-drift-fix.py \
  --mode config \
  --input drift-report.json \
  --stack terraform/environments/STACK_PATH
```

**Modes:**
- `import`: Generate import blocks for unmanaged resources
- `config`: Generate config updates for drift

**What it does:**
- Parses drift report
- Generates HCL code
- Validates with conftest
- Supports dry-run mode

---

### 5. create-drift-fix-pr.sh (14KB)
**Creates GitHub PR with fixes**

```bash
./scripts/create-drift-fix-pr.sh
```

**What it does:**
- Creates git branch
- Stages changed files
- Commits with detailed message
- Pushes to remote
- Creates PR via `gh` CLI
- Adds labels and assignees

---

### 6. validate-drift-fix.sh (14KB)
**Validates generated fixes**

```bash
./scripts/validate-drift-fix.sh
```

**What it does:**
- Runs `tofu validate`
- Runs `tofu plan` to check changes
- Validates with conftest policies
- Checks for syntax errors

---

### 7. detect-drift.sh (11KB)
**Basic drift detection**

```bash
./scripts/detect-drift.sh
```

**What it does:**
- Simple drift detection
- Basic JSON output
- Lighter version of enhanced script

---

### 8. enhanced-drift-report.py (13KB)
**Utility: Enhanced report generation**

```bash
python3 scripts/enhanced-drift-report.py drift-report.json
```

**What it does:**
- Creates human-readable HTML report
- Adds visualizations
- Generates summary statistics

---

### 9. terramate-style-drift.sh (7KB)
**Utility: Terramate-specific drift detection**

```bash
./scripts/terramate-style-drift.sh
```

**What it does:**
- Runs drift detection using Terramate commands
- Stack-by-stack reporting
- Terramate workflow integration

---

## 🎯 Which Script to Use?

### For Most Cases:
```bash
# Use this! Full automation
python3 scripts/auto-fix-drift-pr.py --stack STACK --aws-profile PROFILE
```

### For Manual Control:
```bash
# Step 1: Detect
./scripts/detect-drift-enhanced.sh

# Step 2: Classify
python3 scripts/classify-drift.py drift-report.json

# Step 3: Generate fixes
python3 scripts/generate-drift-fix.py --input classified-drift-report.json

# Step 4: Validate
./scripts/validate-drift-fix.sh

# Step 5: Create PR
./scripts/create-drift-fix-pr.sh
```

---

## 💡 Pro Tips

1. **Always start with dry-run** for new stacks
2. **Use enhanced scripts** for better reporting
3. **Validate before PR** to catch errors early
4. **Check AWS permissions** before running

---

## 🔧 Script Requirements

All scripts require:
- `opentofu` (Terraform CLI)
- `aws-vault` (AWS auth)
- `gh` (GitHub CLI)
- `jq` (JSON processing)

Install: `brew install opentofu aws-vault gh jq`
