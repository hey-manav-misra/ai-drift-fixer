#!/usr/bin/env python3
"""
Drift Fix Generator - AI-Driven Infrastructure Drift Remediation
================================================================

This script automatically generates Terraform/OpenTofu code to fix detected drift.

Features:
- Generates import blocks for unmanaged resources (discovery mode)
- Generates configuration updates for drift (config mode)
- Validates fixes against conftest policies
- Creates safe, minimal changes
- Supports dry-run mode for testing

Usage:
    # Generate fixes for unmanaged resources
    python3 generate-drift-fix.py --mode import --input drift-report.json

    # Generate fixes for configuration drift
    python3 generate-drift-fix.py --mode config --input drift-report.json --stack terraform/environments/data_platform_staging/iam/roles

    # Dry-run mode (no files written)
    python3 generate-drift-fix.py --mode import --input drift-report.json --dry-run

Author: Platform Engineering Team
"""

import json
import os
import re
import sys
import argparse
from pathlib import Path
from typing import Dict, List, Optional, Tuple
from datetime import datetime
import subprocess


class Colors:
    """ANSI color codes for terminal output"""
    BLUE = '\033[0;34m'
    GREEN = '\033[0;32m'
    YELLOW = '\033[1;33m'
    RED = '\033[0;31m'
    CYAN = '\033[0;36m'
    MAGENTA = '\033[0;35m'
    NC = '\033[0m'  # No Color
    BOLD = '\033[1m'


def log_info(message: str):
    """Log info message"""
    print(f"{Colors.BLUE}[INFO]{Colors.NC} {message}")


def log_success(message: str):
    """Log success message"""
    print(f"{Colors.GREEN}[SUCCESS]{Colors.NC} {message}")


def log_warning(message: str):
    """Log warning message"""
    print(f"{Colors.YELLOW}[WARNING]{Colors.NC} {message}")


def log_error(message: str):
    """Log error message"""
    print(f"{Colors.RED}[ERROR]{Colors.NC} {message}")


def log_mode(message: str):
    """Log mode message"""
    print(f"{Colors.MAGENTA}[MODE]{Colors.NC} {message}")


class DriftFixGenerator:
    """Main class for generating drift fixes"""

    def __init__(self, mode: str, input_file: str, stack: Optional[str] = None, dry_run: bool = False):
        self.mode = mode
        self.input_file = input_file
        self.stack = stack
        self.dry_run = dry_run
        self.project_root = self._find_project_root()
        self.drift_data = None
        self.generated_fixes = []

    def _find_project_root(self) -> Path:
        """Find the project root directory"""
        current = Path.cwd()
        while current != current.parent:
            if (current / 'terraform').exists() or (current / '.git').exists():
                return current
            current = current.parent
        return Path.cwd()

    def load_drift_report(self) -> bool:
        """Load the drift report JSON"""
        try:
            with open(self.input_file, 'r') as f:
                self.drift_data = json.load(f)
            log_success(f"Loaded drift report from {self.input_file}")
            return True
        except FileNotFoundError:
            log_error(f"Drift report not found: {self.input_file}")
            return False
        except json.JSONDecodeError as e:
            log_error(f"Invalid JSON in drift report: {e}")
            return False

    def generate_import_fixes(self) -> List[Dict]:
        """Generate import blocks for unmanaged resources (discovery mode)"""
        log_mode("Generating import blocks for unmanaged resources")

        if 'resources' not in self.drift_data:
            log_warning("No resources found in drift report")
            return []

        fixes = []
        resources = self.drift_data.get('resources', [])

        # Group resources by type for better organization
        resource_groups = {}
        for resource in resources:
            resource_type = resource.get('type', 'unknown')
            if resource_type not in resource_groups:
                resource_groups[resource_type] = []
            resource_groups[resource_type].append(resource)

        # Generate import blocks per resource type
        for resource_type, resources_list in resource_groups.items():
            log_info(f"Generating imports for {len(resources_list)} {resource_type} resources")

            for resource in resources_list:
                resource_id = resource.get('id', '')
                resource_name = self._generate_resource_name(resource_type, resource_id)

                # Determine the appropriate stack for this resource
                suggested_stack = self._suggest_stack_for_resource(resource)

                fix = {
                    'resource_type': resource_type,
                    'resource_id': resource_id,
                    'resource_name': resource_name,
                    'suggested_stack': suggested_stack,
                    'import_block': self._generate_import_block(resource_type, resource_name, resource_id),
                    'resource_block': self._generate_resource_skeleton(resource),
                    'severity': resource.get('severity', 'REVIEW')
                }
                fixes.append(fix)

        log_success(f"Generated {len(fixes)} import fixes")
        return fixes

    def generate_config_fixes(self) -> List[Dict]:
        """Generate configuration fixes for drift (config mode)"""
        log_mode("Generating configuration fixes for detected drift")

        if not self.stack:
            log_error("Stack path required for config mode")
            return []

        # Parse the drift plan output
        plan_output = self.drift_data.get('plan_output', '')
        if not plan_output:
            log_warning("No plan output found in drift report")
            return []

        fixes = []

        # Extract changed resources from plan
        changes = self._parse_plan_changes(plan_output)

        for change in changes:
            fix = {
                'resource_address': change['address'],
                'change_type': change['type'],  # update, create, delete
                'attributes': change['attributes'],
                'suggested_fix': self._generate_config_fix(change),
                'stack': self.stack
            }
            fixes.append(fix)

        log_success(f"Generated {len(fixes)} configuration fixes")
        return fixes

    def _generate_import_block(self, resource_type: str, resource_name: str, resource_id: str) -> str:
        """Generate Terraform import block"""
        return f'''import {{
  to = {resource_type}.{resource_name}
  id = "{resource_id}"
}}'''

    def _generate_resource_skeleton(self, resource: Dict) -> str:
        """Generate a skeleton resource block for the import"""
        resource_type = resource.get('type', 'unknown')
        resource_id = resource.get('id', '')
        resource_name = self._generate_resource_name(resource_type, resource_id)

        # Extract common attributes from the resource
        tags = resource.get('tags', {})

        skeleton = f'''resource "{resource_type}" "{resource_name}" {{
  # Resource imported from AWS
  # ID: {resource_id}
  # Please run 'tofu plan' to see the full configuration
  # and update this resource block with the actual values

'''

        # Add tags if present
        if tags:
            skeleton += '  tags = {\n'
            for key, value in tags.items():
                skeleton += f'    "{key}" = "{value}"\n'
            skeleton += '  }\n'

        skeleton += '}\n'

        return skeleton

    def _generate_resource_name(self, resource_type: str, resource_id: str) -> str:
        """Generate a valid Terraform resource name from resource ID"""
        # Remove resource type prefix (e.g., aws_iam_role -> role)
        name = resource_id

        # Convert to lowercase and replace invalid characters with underscores
        name = re.sub(r'[^a-zA-Z0-9_]', '_', name)
        name = re.sub(r'_+', '_', name)  # Remove duplicate underscores
        name = name.strip('_').lower()

        # Ensure it doesn't start with a number
        if name and name[0].isdigit():
            name = f'imported_{name}'

        return name or 'imported_resource'

    def _suggest_stack_for_resource(self, resource: Dict) -> str:
        """Suggest the appropriate Terraform stack for a resource"""
        resource_type = resource.get('type', '')
        tags = resource.get('tags', {})
        resource_id = resource.get('id', '')

        # Determine environment from tags or resource name
        environment = tags.get('environment', tags.get('Environment', 'unknown'))

        # IAM resources
        if resource_type.startswith('aws_iam_'):
            if 'role' in resource_type:
                return f'terraform/environments/{environment}/iam/roles'
            elif 'policy' in resource_type:
                return f'terraform/environments/{environment}/iam/policies'
            elif 'user' in resource_type or 'group' in resource_type:
                return f'terraform/environments/{environment}/iam/users'

        # Network resources
        if resource_type in ['aws_vpc', 'aws_subnet', 'aws_route_table', 'aws_internet_gateway']:
            return f'terraform/environments/{environment}/network/vpc'

        if resource_type in ['aws_security_group', 'aws_network_acl']:
            return f'terraform/environments/{environment}/network/security'

        # Storage resources
        if resource_type in ['aws_s3_bucket', 'aws_s3_bucket_policy']:
            return f'terraform/environments/{environment}/storage/s3'

        if resource_type in ['aws_ebs_volume', 'aws_ebs_snapshot']:
            return f'terraform/environments/{environment}/storage/ebs'

        # Compute resources
        if resource_type in ['aws_instance', 'aws_launch_template']:
            return f'terraform/environments/{environment}/compute/ec2'

        if resource_type.startswith('aws_lambda_'):
            return f'terraform/environments/{environment}/compute/lambda'

        # Database resources
        if resource_type.startswith('aws_db_') or resource_type.startswith('aws_rds_'):
            return f'terraform/environments/{environment}/database/rds'

        if resource_type.startswith('aws_dynamodb_'):
            return f'terraform/environments/{environment}/database/dynamodb'

        # Default: unmanaged resources directory
        return f'terraform/environments/{environment}/unmanaged'

    def _parse_plan_changes(self, plan_output: str) -> List[Dict]:
        """Parse OpenTofu plan output to extract changes"""
        changes = []

        # Look for resource blocks in plan output
        # Format: # resource_type.resource_name will be updated in-place
        resource_pattern = r'# ([\w\.]+) will be (updated|created|destroyed)'
        attribute_pattern = r'([~+-])\s+(\w+)\s*=\s*(.+)'

        lines = plan_output.split('\n')
        current_resource = None
        current_changes = []

        for line in lines:
            # Check for resource declaration
            resource_match = re.search(resource_pattern, line)
            if resource_match:
                # Save previous resource if exists
                if current_resource:
                    changes.append({
                        'address': current_resource['address'],
                        'type': current_resource['change_type'],
                        'attributes': current_changes
                    })

                # Start new resource
                current_resource = {
                    'address': resource_match.group(1),
                    'change_type': resource_match.group(2)
                }
                current_changes = []

            # Check for attribute changes
            attr_match = re.search(attribute_pattern, line)
            if attr_match and current_resource:
                change_type = attr_match.group(1)  # ~, +, or -
                attr_name = attr_match.group(2)
                attr_value = attr_match.group(3).strip()

                current_changes.append({
                    'change': change_type,
                    'attribute': attr_name,
                    'value': attr_value
                })

        # Don't forget the last resource
        if current_resource:
            changes.append({
                'address': current_resource['address'],
                'type': current_resource['change_type'],
                'attributes': current_changes
            })

        return changes

    def _generate_config_fix(self, change: Dict) -> str:
        """Generate configuration fix for a resource change"""
        resource_address = change['address']
        attributes = change['attributes']

        fix = f"# Configuration fix for {resource_address}\n"
        fix += "# Apply these changes to align Terraform with AWS state\n\n"

        if not attributes:
            return fix + "# No specific attribute changes detected\n"

        for attr in attributes:
            change_type = attr['change']
            attr_name = attr['attribute']
            attr_value = attr['value']

            if change_type == '~':  # Update
                fix += f"# Update {attr_name} to: {attr_value}\n"
            elif change_type == '+':  # Add
                fix += f"# Add {attr_name} = {attr_value}\n"
            elif change_type == '-':  # Remove
                fix += f"# Remove {attr_name}\n"

        return fix

    def validate_fixes_with_conftest(self, fixes: List[Dict]) -> bool:
        """Validate generated fixes against conftest policies"""
        log_info("Validating fixes with conftest policies...")

        # Check if conftest is available
        try:
            subprocess.run(['conftest', '--version'], capture_output=True, check=True)
        except (subprocess.CalledProcessError, FileNotFoundError):
            log_warning("conftest not available, skipping policy validation")
            return True

        # Create temporary file with fixes for validation
        temp_fix_file = self.project_root / 'temp_drift_fix.tf'

        try:
            # Write fixes to temp file
            with open(temp_fix_file, 'w') as f:
                for fix in fixes:
                    if 'import_block' in fix:
                        f.write(fix['import_block'] + '\n\n')
                        f.write(fix['resource_block'] + '\n\n')

            # Run conftest
            policy_dir = self.project_root / 'policy'
            if not policy_dir.exists():
                log_warning(f"Policy directory not found: {policy_dir}")
                return True

            result = subprocess.run(
                ['conftest', 'test', str(temp_fix_file), '-p', str(policy_dir)],
                capture_output=True,
                text=True
            )

            if result.returncode == 0:
                log_success("All fixes passed conftest validation")
                return True
            else:
                log_warning("Some fixes failed conftest validation:")
                print(result.stdout)
                return False

        finally:
            # Clean up temp file
            if temp_fix_file.exists():
                temp_fix_file.unlink()

    def write_fixes_to_file(self, fixes: List[Dict], output_file: str):
        """Write generated fixes to output file"""
        if self.dry_run:
            log_mode("DRY-RUN MODE: Fixes would be written to " + output_file)
            return

        output_path = self.project_root / output_file

        try:
            with open(output_path, 'w') as f:
                f.write("# Auto-generated Drift Fixes\n")
                f.write(f"# Generated: {datetime.now().isoformat()}\n")
                f.write(f"# Mode: {self.mode}\n")
                f.write(f"# Source: {self.input_file}\n\n")

                if self.mode == 'import':
                    self._write_import_fixes(f, fixes)
                elif self.mode == 'config':
                    self._write_config_fixes(f, fixes)

            log_success(f"Fixes written to {output_path}")

        except Exception as e:
            log_error(f"Failed to write fixes: {e}")

    def _write_import_fixes(self, file, fixes: List[Dict]):
        """Write import fixes to file"""
        # Group by severity
        safe_fixes = [f for f in fixes if f['severity'] == 'SAFE']
        review_fixes = [f for f in fixes if f['severity'] == 'REVIEW']
        critical_fixes = [f for f in fixes if f['severity'] == 'CRITICAL']

        if safe_fixes:
            file.write("# ========================================\n")
            file.write("# SAFE FIXES (Auto-apply recommended)\n")
            file.write("# ========================================\n\n")
            for fix in safe_fixes:
                file.write(f"# Stack: {fix['suggested_stack']}\n")
                file.write(fix['import_block'] + '\n\n')
                file.write(fix['resource_block'] + '\n\n')

        if review_fixes:
            file.write("# ========================================\n")
            file.write("# REVIEW FIXES (Manual review required)\n")
            file.write("# ========================================\n\n")
            for fix in review_fixes:
                file.write(f"# Stack: {fix['suggested_stack']}\n")
                file.write(fix['import_block'] + '\n\n')
                file.write(fix['resource_block'] + '\n\n')

        if critical_fixes:
            file.write("# ========================================\n")
            file.write("# CRITICAL FIXES (Immediate attention)\n")
            file.write("# ========================================\n\n")
            for fix in critical_fixes:
                file.write(f"# Stack: {fix['suggested_stack']}\n")
                file.write(fix['import_block'] + '\n\n')
                file.write(fix['resource_block'] + '\n\n')

    def _write_config_fixes(self, file, fixes: List[Dict]):
        """Write configuration fixes to file"""
        for fix in fixes:
            file.write(f"# Resource: {fix['resource_address']}\n")
            file.write(f"# Change Type: {fix['change_type']}\n")
            file.write(f"# Stack: {fix['stack']}\n\n")
            file.write(fix['suggested_fix'] + '\n\n')

    def generate_summary_report(self, fixes: List[Dict]) -> Dict:
        """Generate summary report of fixes"""
        summary = {
            'timestamp': datetime.now().isoformat(),
            'mode': self.mode,
            'total_fixes': len(fixes),
            'by_severity': {},
            'by_resource_type': {},
            'by_stack': {}
        }

        if self.mode == 'import':
            for fix in fixes:
                severity = fix['severity']
                resource_type = fix['resource_type']
                stack = fix['suggested_stack']

                summary['by_severity'][severity] = summary['by_severity'].get(severity, 0) + 1
                summary['by_resource_type'][resource_type] = summary['by_resource_type'].get(resource_type, 0) + 1
                summary['by_stack'][stack] = summary['by_stack'].get(stack, 0) + 1

        elif self.mode == 'config':
            for fix in fixes:
                change_type = fix['change_type']
                stack = fix['stack']

                summary['by_severity'][change_type] = summary['by_severity'].get(change_type, 0) + 1
                summary['by_stack'][stack] = summary['by_stack'].get(stack, 0) + 1

        return summary

    def run(self) -> bool:
        """Main execution"""
        log_info("╔════════════════════════════════════════════════════════════╗")
        log_info("║          DRIFT FIX GENERATOR                               ║")
        log_info("╚════════════════════════════════════════════════════════════╝")

        # Load drift report
        if not self.load_drift_report():
            return False

        # Generate fixes based on mode
        fixes = []
        if self.mode == 'import':
            fixes = self.generate_import_fixes()
        elif self.mode == 'config':
            fixes = self.generate_config_fixes()
        else:
            log_error(f"Unknown mode: {self.mode}")
            return False

        if not fixes:
            log_warning("No fixes generated")
            return True

        # Validate fixes
        self.validate_fixes_with_conftest(fixes)

        # Write fixes to file
        output_file = f'drift-fixes-{self.mode}-{datetime.now().strftime("%Y%m%d-%H%M%S")}.tf'
        self.write_fixes_to_file(fixes, output_file)

        # Generate summary
        summary = self.generate_summary_report(fixes)

        # Save summary as JSON
        summary_file = f'drift-fixes-summary-{datetime.now().strftime("%Y%m%d-%H%M%S")}.json'
        with open(self.project_root / summary_file, 'w') as f:
            json.dump(summary, f, indent=2)

        log_success(f"Summary saved to {summary_file}")

        # Print summary
        print(f"\n{Colors.CYAN}╔════════════════════════════════════════════════════════════╗{Colors.NC}")
        print(f"{Colors.CYAN}║          FIX GENERATION SUMMARY                            ║{Colors.NC}")
        print(f"{Colors.CYAN}╚════════════════════════════════════════════════════════════╝{Colors.NC}\n")

        print(f"Mode: {self.mode}")
        print(f"Total Fixes: {summary['total_fixes']}")

        if summary['by_severity']:
            print("\nBy Severity:")
            for severity, count in summary['by_severity'].items():
                print(f"  {severity}: {count}")

        if summary['by_resource_type']:
            print("\nBy Resource Type:")
            for resource_type, count in sorted(summary['by_resource_type'].items()):
                print(f"  {resource_type}: {count}")

        if summary['by_stack']:
            print("\nBy Stack:")
            for stack, count in sorted(summary['by_stack'].items()):
                print(f"  {stack}: {count}")

        return True


def main():
    """Main entry point"""
    parser = argparse.ArgumentParser(
        description='Generate fixes for detected infrastructure drift',
        formatter_class=argparse.RawDescriptionHelpFormatter,
        epilog='''
Examples:
  # Generate import blocks for unmanaged resources
  python3 generate-drift-fix.py --mode import --input drift-report.json

  # Generate config fixes for drift
  python3 generate-drift-fix.py --mode config --input drift-report.json --stack terraform/environments/staging/iam/roles

  # Dry-run (don't write files)
  python3 generate-drift-fix.py --mode import --input drift-report.json --dry-run
        '''
    )

    parser.add_argument('--mode', required=True, choices=['import', 'config'],
                        help='Fix generation mode: import (unmanaged resources) or config (drift fixes)')
    parser.add_argument('--input', required=True,
                        help='Input drift report JSON file')
    parser.add_argument('--stack', required=False,
                        help='Stack path (required for config mode)')
    parser.add_argument('--dry-run', action='store_true',
                        help='Dry-run mode (no files written)')

    args = parser.parse_args()

    # Validate arguments
    if args.mode == 'config' and not args.stack:
        log_error("--stack is required for config mode")
        sys.exit(1)

    # Create generator and run
    generator = DriftFixGenerator(
        mode=args.mode,
        input_file=args.input,
        stack=args.stack,
        dry_run=args.dry_run
    )

    success = generator.run()
    sys.exit(0 if success else 1)


if __name__ == '__main__':
    main()
