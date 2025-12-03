#!/usr/bin/env python3
"""
Auto-Fix Drift and Create PR
=============================

A simple tool that:
1. Runs terraform plan to detect drift
2. Auto-updates .tf files to match AWS state (achieving 0 drift)
3. Creates a PR with the changes

Usage:
    python3 auto-fix-drift-pr.py --stack terraform/environments/admin/iam/roles
    python3 auto-fix-drift-pr.py --stack terraform/environments/staging/iam/groups --dry-run

Author: Platform Engineering Team
"""

import argparse
import json
import os
import re
import subprocess
import sys
from datetime import datetime
from pathlib import Path
from typing import Dict, List, Optional


class Colors:
    """ANSI color codes"""
    BLUE = '\033[0;34m'
    GREEN = '\033[0;32m'
    YELLOW = '\033[1;33m'
    RED = '\033[0;31m'
    CYAN = '\033[0;36m'
    NC = '\033[0m'
    BOLD = '\033[1m'


def log_info(msg: str):
    print(f"{Colors.BLUE}[INFO]{Colors.NC} {msg}")


def log_success(msg: str):
    print(f"{Colors.GREEN}[SUCCESS]{Colors.NC} {msg}")


def log_warning(msg: str):
    print(f"{Colors.YELLOW}[WARNING]{Colors.NC} {msg}")


def log_error(msg: str):
    print(f"{Colors.RED}[ERROR]{Colors.NC} {msg}")


class DriftAutoFixer:
    """Auto-fix drift and create PR"""

    def __init__(self, stack: str, dry_run: bool = False, aws_profile: Optional[str] = None):
        self.stack = stack
        self.dry_run = dry_run
        self.aws_profile = aws_profile
        self.project_root = self._find_project_root()
        self.stack_path = self.project_root / stack
        self.changes_made = []

    def _find_project_root(self) -> Path:
        """Find project root"""
        current = Path.cwd()
        while current != current.parent:
            if (current / 'terraform').exists() or (current / '.git').exists():
                return current
            current = current.parent
        return Path.cwd()

    def check_prerequisites(self) -> bool:
        """Check if all prerequisites are met"""
        log_info("Checking prerequisites...")

        # Check if stack exists
        if not self.stack_path.exists():
            log_error(f"Stack not found: {self.stack_path}")
            return False

        # Check for terraform/tofu
        if not self._command_exists('tofu'):
            log_error("tofu not found. Install OpenTofu first.")
            return False

        # Check for aws-vault if profile specified
        if self.aws_profile and not self._command_exists('aws-vault'):
            log_error("aws-vault not found but AWS profile specified. Install with: brew install aws-vault")
            return False

        # Check for gh CLI
        if not self._command_exists('gh'):
            log_error("gh CLI not found. Install with: brew install gh")
            return False

        # Check git auth
        result = subprocess.run(['gh', 'auth', 'status'], capture_output=True)
        if result.returncode != 0:
            log_error("Not authenticated with GitHub. Run: gh auth login")
            return False

        log_success("All prerequisites met")
        return True

    def _command_exists(self, cmd: str) -> bool:
        """Check if command exists"""
        return subprocess.run(['which', cmd], capture_output=True).returncode == 0

    def _wrap_with_aws_vault(self, cmd: List[str]) -> List[str]:
        """Wrap command with aws-vault if profile is specified"""
        if self.aws_profile:
            return ['aws-vault', 'exec', self.aws_profile, '--'] + cmd
        return cmd

    def run_plan(self) -> Optional[Dict]:
        """Run terraform plan and get JSON output"""
        log_info(f"Running terraform plan in {self.stack}...")
        if self.aws_profile:
            log_info(f"Using AWS profile: {self.aws_profile}")

        os.chdir(self.stack_path)

        # Initialize if needed
        init_cmd = self._wrap_with_aws_vault(['tofu', 'init', '-upgrade'])
        subprocess.run(init_cmd, capture_output=True)

        # Run plan with JSON output
        plan_cmd = self._wrap_with_aws_vault(['tofu', 'plan', '-out=tfplan', '-json'])
        result = subprocess.run(
            plan_cmd,
            capture_output=True,
            text=True
        )

        if result.returncode != 0:
            log_error("Terraform plan failed")
            print(result.stderr)
            return None

        # Parse JSON output
        plan_data = []
        for line in result.stdout.splitlines():
            if line.strip():
                try:
                    plan_data.append(json.loads(line))
                except json.JSONDecodeError:
                    continue

        # Also get show output
        show_cmd = self._wrap_with_aws_vault(['tofu', 'show', '-json', 'tfplan'])
        show_result = subprocess.run(
            show_cmd,
            capture_output=True,
            text=True
        )

        if show_result.returncode != 0:
            log_error("Failed to show plan")
            return None

        plan_json = json.loads(show_result.stdout)

        log_success("Plan generated successfully")
        return plan_json

    def extract_drift_changes(self, plan_json: Dict) -> List[Dict]:
        """Extract drift changes from plan"""
        log_info("Analyzing drift changes...")

        changes = []
        resource_changes = plan_json.get('resource_changes', [])

        for change in resource_changes:
            actions = change.get('change', {}).get('actions', [])

            # We only care about updates (drift)
            if 'update' in actions:
                resource_address = change.get('address', '')
                before = change.get('change', {}).get('before', {})
                after = change.get('change', {}).get('after', {})

                # Find what changed
                drift = self._find_differences(before, after)

                if drift:
                    changes.append({
                        'address': resource_address,
                        'type': change.get('type', ''),
                        'name': change.get('name', ''),
                        'drift': drift
                    })

        log_info(f"Found {len(changes)} resources with drift")
        return changes

    def _find_differences(self, before: Dict, after: Dict) -> Dict:
        """Find differences between before and after"""
        drift = {}

        # Check for attributes in 'after' that differ from 'before'
        for key, after_value in after.items():
            before_value = before.get(key)

            if before_value != after_value:
                # Skip computed values and nulls
                if after_value is None or key.startswith('_'):
                    continue

                # Special handling for lists (like exclusion_filter)
                if isinstance(before_value, list) and isinstance(after_value, list):
                    # Find items in before that are not in after (need to add these)
                    missing_items = self._find_missing_list_items(before_value, after_value)
                    if missing_items:
                        drift[key] = {
                            'before': missing_items,
                            'after': None,
                            'action': 'add'
                        }
                    # Also check for items that need updating
                    if len(before_value) != len(after_value) or before_value != after_value:
                        # If there are items to add, we already handled that above
                        # Otherwise it's an update to existing items
                        if key not in drift:
                            drift[key] = {
                                'before': before_value,
                                'after': after_value,
                                'action': 'update'
                            }
                else:
                    drift[key] = {
                        'before': before_value,
                        'after': after_value,
                        'action': 'update'
                    }

        # Check for attributes in 'before' that are missing in 'after' (items to add)
        for key, before_value in before.items():
            if key not in after and before_value is not None:
                if key.startswith('_') or key in ['id', 'arn']:
                    continue
                # This is something in AWS that's not in Terraform - need to add it
                drift[key] = {
                    'before': before_value,
                    'after': None,
                    'action': 'add'
                }

        return drift

    def _find_missing_list_items(self, before_list: List, after_list: List) -> List:
        """Find items in before_list that don't exist in after_list"""
        missing = []

        for before_item in before_list:
            found = False
            for after_item in after_list:
                if self._items_match(before_item, after_item):
                    found = True
                    break
            if not found:
                missing.append(before_item)

        return missing

    def _items_match(self, item1, item2) -> bool:
        """Check if two items match (for list comparison)"""
        if type(item1) != type(item2):
            return False

        if isinstance(item1, dict):
            # For dicts, compare by a key identifier (like 'name') if available
            if 'name' in item1 and 'name' in item2:
                return item1.get('name') == item2.get('name')
            # Otherwise compare all keys
            return item1 == item2

        return item1 == item2

    def update_terraform_files(self, changes: List[Dict]) -> bool:
        """Update .tf files to match AWS state"""
        log_info("Updating Terraform files to eliminate drift...")

        if not changes:
            log_warning("No changes to apply")
            return False

        # Group changes by file
        files_to_update = {}

        for change in changes:
            resource_type = change['type']
            resource_name = change['name']
            drift = change['drift']

            # Find the file containing this resource
            tf_file = self._find_resource_file(resource_type, resource_name)

            if tf_file:
                if tf_file not in files_to_update:
                    files_to_update[tf_file] = []
                files_to_update[tf_file].append(change)

        # Update each file
        for tf_file, file_changes in files_to_update.items():
            self._update_file(tf_file, file_changes)

        log_success(f"Updated {len(files_to_update)} files")
        return True

    def _find_resource_file(self, resource_type: str, resource_name: str) -> Optional[Path]:
        """Find the .tf file containing a resource"""
        # Search for resource definition
        search_pattern = f'resource "{resource_type}" "{resource_name}"'

        for tf_file in self.stack_path.glob('*.tf'):
            content = tf_file.read_text()
            if search_pattern in content:
                return tf_file

        # Fallback: try main.tf
        main_tf = self.stack_path / 'main.tf'
        if main_tf.exists():
            return main_tf

        return None

    def _update_file(self, tf_file: Path, changes: List[Dict]):
        """Update a single .tf file"""
        log_info(f"Updating {tf_file.name}...")

        content = tf_file.read_text()
        file_modified = False

        for change in changes:
            resource_type = change['type']
            resource_name = change['name']
            drift = change['drift']

            # Update each drifted attribute to match AWS reality
            for attr, values in drift.items():
                action = values.get('action', 'update')
                aws_current_value = values['before']

                if action == 'add' and aws_current_value is not None:
                    # Need to add new block/attribute
                    if isinstance(aws_current_value, list) and aws_current_value:
                        # Adding new blocks (like exclusion_filter)
                        new_content = self._add_blocks_to_resource(
                            content,
                            resource_type,
                            resource_name,
                            attr,
                            aws_current_value
                        )
                        if new_content != content:
                            content = new_content
                            file_modified = True
                            log_info(f"  Added {len(aws_current_value)} {attr} block(s)")
                    elif isinstance(aws_current_value, dict):
                        # Adding a single block
                        new_content = self._add_blocks_to_resource(
                            content,
                            resource_type,
                            resource_name,
                            attr,
                            [aws_current_value]
                        )
                        if new_content != content:
                            content = new_content
                            file_modified = True
                            log_info(f"  Added {attr} block")
                else:
                    # Update existing attribute
                    formatted_value = self._format_value(aws_current_value)
                    new_content = self._update_attribute(
                        content,
                        resource_type,
                        resource_name,
                        attr,
                        formatted_value
                    )
                    if new_content != content:
                        content = new_content
                        file_modified = True

        if file_modified:
            if not self.dry_run:
                tf_file.write_text(content)
                self.changes_made.append(tf_file.name)
            else:
                log_info(f"[DRY-RUN] Would update {tf_file.name}")
        else:
            log_warning(f"No changes made to {tf_file.name}")

    def _format_value(self, value) -> str:
        """Format a value for HCL"""
        if isinstance(value, bool):
            return 'true' if value else 'false'
        elif isinstance(value, str):
            return f'"{value}"'
        elif isinstance(value, (int, float)):
            return str(value)
        elif isinstance(value, list):
            items = [self._format_value(v) for v in value]
            return f'[{", ".join(items)}]'
        elif isinstance(value, dict):
            items = [f'{k} = {self._format_value(v)}' for k, v in value.items()]
            return f'{{{", ".join(items)}}}'
        else:
            return str(value)

    def _add_blocks_to_resource(self, content: str, resource_type: str,
                                 resource_name: str, block_name: str,
                                 blocks: List[Dict]) -> str:
        """Add new blocks to a resource definition"""
        # Find the resource in the content
        resource_pattern = rf'(resource\s+"{resource_type}"\s+"{resource_name}"\s*\{{)'
        match = re.search(resource_pattern, content)

        if not match:
            log_warning(f"Could not find resource {resource_type}.{resource_name}")
            return content

        # Generate HCL for all blocks
        blocks_hcl = ""
        for block_data in blocks:
            block_hcl = self._generate_hcl_block(block_name, block_data, indent=1)
            blocks_hcl += "\n" + block_hcl

        # Find the end of this resource (matching closing brace)
        resource_start = match.end()
        brace_count = 1
        pos = resource_start
        while brace_count > 0 and pos < len(content):
            if content[pos] == '{':
                brace_count += 1
            elif content[pos] == '}':
                brace_count -= 1
            pos += 1

        # pos is now right after the closing brace
        # The closing brace is at pos - 1
        resource_closing_brace = pos - 1

        # Look for existing blocks of the same type to insert after them
        resource_content = content[resource_start:resource_closing_brace]

        # Try to find existing blocks of the same type
        existing_block_pattern = rf'\n(\s*){block_name}\s*\{{'
        existing_matches = list(re.finditer(existing_block_pattern, resource_content))

        if existing_matches:
            # Insert after the last existing block of this type
            last_match = existing_matches[-1]
            # Calculate position in original content
            block_open_pos = resource_start + last_match.end() - 1

            # Find the end of this block (matching closing brace)
            brace_count = 1
            pos = block_open_pos + 1  # Start after the opening brace
            while brace_count > 0 and pos < len(content):
                if content[pos] == '{':
                    brace_count += 1
                elif content[pos] == '}':
                    brace_count -= 1
                pos += 1
            # pos is now right after the closing brace of the last existing block
            insertion_point = pos
        else:
            # No existing blocks of this type, insert before the resource's closing brace
            # Find a good spot - look for the last block or attribute
            insertion_point = resource_closing_brace

        # Insert the blocks (add newline after for proper formatting)
        new_content = content[:insertion_point] + blocks_hcl + "\n" + content[insertion_point:]

        return new_content

    def _generate_hcl_block(self, block_name: str, block_data: Dict, indent: int = 2) -> str:
        """Generate HCL block from dictionary"""
        indent_str = "  " * indent
        lines = [f"{indent_str}{block_name} {{"]

        # Sort keys for consistent output
        for key, value in sorted(block_data.items()):
            if key.startswith('_') or key in ['id']:
                continue

            if isinstance(value, dict):
                # Nested block
                nested_block = self._generate_hcl_block(key, value, indent + 1)
                lines.append(nested_block)
            elif isinstance(value, list) and value and isinstance(value[0], dict):
                # List of blocks
                for item in value:
                    nested_block = self._generate_hcl_block(key, item, indent + 1)
                    lines.append(nested_block)
            else:
                # Simple attribute
                formatted_value = self._format_value(value)
                lines.append(f"{indent_str}  {key} = {formatted_value}")

        lines.append(f"{indent_str}}}")
        return "\n".join(lines)

    def _update_attribute(self, content: str, resource_type: str, resource_name: str,
                         attr: str, new_value: str) -> str:
        """Update an attribute in HCL content"""
        # Simple pattern for attribute (this is simplified - real HCL parsing is complex)
        attr_pattern = rf'(\s+{attr}\s*=\s*)([^\n]+)'

        def replace_attr(match):
            return f"{match.group(1)}{new_value}"

        content = re.sub(attr_pattern, replace_attr, content)
        return content

    def format_files(self):
        """Format terraform files"""
        log_info("Formatting Terraform files...")

        os.chdir(self.stack_path)
        result = subprocess.run(['tofu', 'fmt'], capture_output=True)

        if result.returncode == 0:
            log_success("Files formatted")
        else:
            log_warning("Failed to format files")

    def create_git_branch(self) -> str:
        """Create a new git branch"""
        timestamp = datetime.now().strftime('%Y%m%d-%H%M%S')
        branch_name = f"drift-fix-auto-{timestamp}"

        log_info(f"Creating branch: {branch_name}")

        os.chdir(self.project_root)

        # Fetch latest changes from remote
        fetch_result = subprocess.run(['git', 'fetch', 'origin'], capture_output=True)
        if fetch_result.returncode != 0:
            log_warning("Failed to fetch from remote, continuing anyway")

        # Ensure on master and up to date
        checkout_result = subprocess.run(['git', 'checkout', 'master'], capture_output=True, text=True)
        if checkout_result.returncode != 0:
            log_error(f"Failed to checkout master: {checkout_result.stderr}")
            raise RuntimeError("Cannot checkout master branch")

        # Reset to remote master to ensure sync
        reset_result = subprocess.run(['git', 'reset', '--hard', 'origin/master'], capture_output=True, text=True)
        if reset_result.returncode != 0:
            log_error(f"Failed to reset to origin/master: {reset_result.stderr}")
            raise RuntimeError("Cannot sync with remote master")

        # Create new branch
        branch_result = subprocess.run(['git', 'checkout', '-b', branch_name], capture_output=True, text=True)
        if branch_result.returncode != 0:
            log_error(f"Failed to create branch: {branch_result.stderr}")
            raise RuntimeError(f"Cannot create branch {branch_name}")

        log_success(f"Branch created: {branch_name}")
        return branch_name

    def commit_changes(self):
        """Commit changes to git"""
        log_info("Committing changes...")

        os.chdir(self.project_root)

        # Add changed files
        for file in self.changes_made:
            subprocess.run(['git', 'add', str(self.stack_path / file)])

        # Commit
        commit_msg = f"""fix(drift): Auto-fix drift in {self.stack}

Automated drift remediation - updated Terraform code to match AWS reality.

Stack: {self.stack}
Files updated: {', '.join(self.changes_made)}
Timestamp: {datetime.now().isoformat()}

This PR achieves 0 drift by updating .tf files to reflect actual AWS state.
After applying this PR, 'tofu plan' should show no changes."""

        subprocess.run(['git', 'commit', '-m', commit_msg])
        log_success("Changes committed")

    def push_branch(self, branch_name: str):
        """Push branch to remote"""
        log_info("Pushing branch to remote...")

        subprocess.run(['git', 'push', '-u', 'origin', branch_name])
        log_success(f"Branch pushed: {branch_name}")

    def create_pr(self, branch_name: str) -> str:
        """Create pull request"""
        log_info("Creating pull request...")

        pr_title = f"[Drift Fix] Auto-fix drift in {self.stack}"

        pr_body = f"""## Drift Auto-Fix

**Stack:** `{self.stack}`
**Generated:** {datetime.now().strftime('%Y-%m-%d %H:%M:%S')}
**Files Updated:** {', '.join(self.changes_made)}

---

## Summary

This PR automatically updates Terraform configuration files to match the actual AWS state, achieving **0 drift**.

### Changes Made
- Updated {len(self.changes_made)} file(s) in `{self.stack}`
- All changes align Terraform state with AWS reality
- No destructive actions required

---

## Verification

```bash
# Checkout this branch
git checkout {branch_name}

# Navigate to stack
cd {self.stack}

# Run plan (should show 0 changes)
tofu plan
```

Expected output: `No changes. Your infrastructure matches the configuration.`

---

## Test Checklist

- [ ] Verified `tofu plan` shows 0 changes
- [ ] Reviewed all attribute updates
- [ ] Confirmed changes match drift report
"""

        if self.dry_run:
            log_info("[DRY-RUN] Would create PR:")
            print(f"Title: {pr_title}")
            print(pr_body)
            return ""

        # Create PR with labels (try with labels first, fallback without if they don't exist)
        labels = ['drift-fix', 'automation']

        # Try creating PR with labels
        result = subprocess.run(
            ['gh', 'pr', 'create',
             '--title', pr_title,
             '--body', pr_body,
             '--base', 'master',
             '--label', ','.join(labels)],
            capture_output=True,
            text=True
        )

        if result.returncode == 0:
            pr_url = result.stdout.strip()
            log_success(f"PR created: {pr_url}")
            return pr_url
        elif 'not found' in result.stderr.lower() and 'label' in result.stderr.lower():
            # Labels don't exist, create PR without labels
            log_warning("Labels not found, creating PR without labels")
            result = subprocess.run(
                ['gh', 'pr', 'create',
                 '--title', pr_title,
                 '--body', pr_body,
                 '--base', 'master'],
                capture_output=True,
                text=True
            )
            if result.returncode == 0:
                pr_url = result.stdout.strip()
                log_success(f"PR created: {pr_url}")
                return pr_url

        log_error("Failed to create PR")
        print(result.stderr)
        return ""

    def run(self) -> bool:
        """Main execution"""
        print(f"{Colors.CYAN}╔════════════════════════════════════════════════════════════╗{Colors.NC}")
        print(f"{Colors.CYAN}║          AUTO-FIX DRIFT & CREATE PR                        ║{Colors.NC}")
        print(f"{Colors.CYAN}╚════════════════════════════════════════════════════════════╝{Colors.NC}")
        print()

        # Check prerequisites
        if not self.check_prerequisites():
            return False

        # Run plan
        plan_json = self.run_plan()
        if not plan_json:
            return False

        # Extract changes
        changes = self.extract_drift_changes(plan_json)
        if not changes:
            log_info("No drift detected - nothing to fix!")
            return True

        if self.dry_run:
            # In dry-run mode, just show what would be done
            if not self.update_terraform_files(changes):
                return False
            self.format_files()
            log_info("[DRY-RUN] Skipping git operations")
            return True

        # Create branch FIRST (before making file changes)
        branch_name = self.create_git_branch()

        # Now update files on the new branch
        if not self.update_terraform_files(changes):
            return False

        # Format files
        self.format_files()

        # Git operations - commit, push, PR
        self.commit_changes()
        self.push_branch(branch_name)
        pr_url = self.create_pr(branch_name)

        # Summary
        print()
        print(f"{Colors.GREEN}╔════════════════════════════════════════════════════════════╗{Colors.NC}")
        print(f"{Colors.GREEN}║          SUCCESS                                           ║{Colors.NC}")
        print(f"{Colors.GREEN}╚════════════════════════════════════════════════════════════╝{Colors.NC}")
        print()
        print(f"Stack: {self.stack}")
        print(f"Files updated: {len(self.changes_made)}")
        print(f"Branch: {branch_name}")
        if pr_url:
            print(f"PR: {pr_url}")
        print()

        return True


def main():
    parser = argparse.ArgumentParser(
        description='Auto-fix drift and create PR',
        formatter_class=argparse.RawDescriptionHelpFormatter,
        epilog='''
Examples:
  # Auto-fix drift in a stack and create PR
  python3 auto-fix-drift-pr.py --stack terraform/environments/admin/iam/roles --aws-profile aws-heyjobs_admin-admin

  # Dry-run mode (don't make changes)
  python3 auto-fix-drift-pr.py --stack terraform/environments/staging/iam/groups --aws-profile web_staging_sso --dry-run
        '''
    )

    parser.add_argument('--stack', required=True,
                       help='Stack path to fix (e.g., terraform/environments/admin/iam/roles)')
    parser.add_argument('--aws-profile', required=False,
                       help='AWS Vault profile to use (e.g., aws-heyjobs_admin-admin)')
    parser.add_argument('--dry-run', action='store_true',
                       help='Dry-run mode (no changes made)')

    args = parser.parse_args()

    fixer = DriftAutoFixer(stack=args.stack, dry_run=args.dry_run, aws_profile=args.aws_profile)
    success = fixer.run()

    sys.exit(0 if success else 1)


if __name__ == '__main__':
    main()
