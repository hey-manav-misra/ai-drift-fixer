# Quick Start Guide - AI Drift Fixer

## 🎯 5-Minute Setup

### 1. Install Tools
```bash
brew install opentofu aws-vault gh jq
gh auth login
```

### 2. Run Your First Drift Fix
```bash
# Go to your infrastructure repo
cd ~/path/to/infrastructure

# Run drift detection + auto-fix + PR creation
python3 /Users/manav.misra/Desktop/ai-drift-fixer/scripts/auto-fix-drift-pr.py \
  --stack terraform/environments/data_platform_staging/iam/roles \
  --aws-profile data_platform_sso_stg
```

### 3. Check the PR
The script will output a PR URL. Open it and review the changes!

---

## 📖 Common Use Cases

### Use Case 1: Fix IAM Drift
```bash
python3 scripts/auto-fix-drift-pr.py \
  --stack terraform/environments/data_platform_staging/iam/roles \
  --aws-profile data_platform_sso_stg
```

### Use Case 2: Fix S3 Drift
```bash
python3 scripts/auto-fix-drift-pr.py \
  --stack terraform/environments/staging/data_stores/s3 \
  --aws-profile web_staging_sso
```

### Use Case 3: Dry Run (Test Only)
```bash
python3 scripts/auto-fix-drift-pr.py \
  --stack terraform/environments/production/services/masterfeed-generation \
  --aws-profile aws-web_production-admin \
  --dry-run
```

---

## 🔍 Understanding Output

### Success Output
```
╔════════════════════════════════════════════════════════════╗
║          SUCCESS                                           ║
╚════════════════════════════════════════════════════════════╝

Stack: terraform/environments/data_platform_staging/iam/roles
Files updated: 1
Branch: drift-fix-auto-20251112-111116
PR: https://github.com/heyjobs/infrastructure/pull/4609
```

### No Drift Output
```
[INFO] No drift detected - nothing to fix!
```

---

## ⚡ Pro Tips

1. **Always use dry-run first** for production stacks
2. **Check AWS profile permissions** - some stacks need admin access
3. **Review the PR carefully** before merging
4. **After merge**, verify: `tofu plan` should show 0 changes

---

## 🐛 Common Issues

### Issue: "Not authenticated with GitHub"
```bash
gh auth login
gh auth status  # verify
```

### Issue: "SSM GetParameter permission denied"
```bash
# Use admin profile instead of developer
--aws-profile aws-web_production-admin
```

### Issue: "Terraform plan failed"
```bash
# Check AWS credentials
aws-vault exec YOUR_PROFILE -- aws sts get-caller-identity
```

---

## 📞 Need Help?

Check the full README.md for detailed documentation!
