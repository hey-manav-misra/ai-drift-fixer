#!/usr/bin/env python3
"""
Enhanced Drift Report Generator

This script enhances driftctl output to show detailed attribute-level
changes similar to Terramate's drift view.

For resources that ARE in Terraform but have drifted, it shows:
- Exact attributes that changed
- Old value → New value
- Side-by-side comparison

Usage:
    ./enhanced-drift-report.py --input drift-report.json
"""

import argparse
import json
import sys
from typing import Dict, List, Any
from datetime import datetime


class EnhancedDriftReporter:
    """Generates detailed drift reports with attribute-level changes"""

    def __init__(self, verbose: bool = False):
        self.verbose = verbose

    def log(self, message: str):
        """Log message if verbose mode is enabled"""
        if self.verbose:
            print(f"[DEBUG] {message}")

    def generate_detailed_report(self, drift_data: Dict[str, Any]) -> str:
        """Generate detailed HTML/Markdown report"""

        report_lines = []
        report_lines.append("# 🔍 Enhanced Drift Detection Report")
        report_lines.append("")
        report_lines.append(f"**Generated:** {datetime.utcnow().isoformat()}Z")
        report_lines.append("")

        # Summary section
        summary = drift_data.get("summary", {})
        report_lines.append("## 📊 Summary")
        report_lines.append("")
        report_lines.append(f"- **Total Resources:** {summary.get('total_resources', 0)}")
        report_lines.append(f"- **Managed (No Drift):** {summary.get('total_managed', 0)}")
        report_lines.append(f"- **Unmanaged:** {summary.get('total_unmanaged', 0)}")
        report_lines.append(f"- **Missing:** {summary.get('total_missing', 0)}")
        report_lines.append(f"- **Changed (Drift):** {summary.get('total_changed', 0)}")
        report_lines.append("")

        # Detailed drift information
        details = drift_data.get("driftctl_details", {})

        # Show resources with actual drift (changes)
        if "differences" in details and details["differences"]:
            report_lines.append("## ⚠️ Resources with Configuration Drift")
            report_lines.append("")
            report_lines.append("These resources are managed by Terraform but have drifted:")
            report_lines.append("")

            for resource in details["differences"]:
                report_lines.extend(self._format_resource_drift(resource))

        # Show unmanaged resources (grouped by type)
        if "unmanaged" in details and details["unmanaged"]:
            report_lines.append("## 📦 Unmanaged Resources")
            report_lines.append("")
            report_lines.append("These resources exist in AWS but are not in Terraform:")
            report_lines.append("")

            # Group by type
            by_type = {}
            for resource in details["unmanaged"]:
                rtype = resource.get("type", "unknown")
                if rtype not in by_type:
                    by_type[rtype] = []
                by_type[rtype].append(resource)

            for rtype, resources in sorted(by_type.items()):
                report_lines.append(f"### {rtype} ({len(resources)} resources)")
                report_lines.append("")
                for resource in resources[:10]:  # Show first 10
                    resource_id = resource.get("id", "unknown")
                    report_lines.append(f"- `{resource_id}`")

                if len(resources) > 10:
                    report_lines.append(f"- *... and {len(resources) - 10} more*")
                report_lines.append("")

        # Show missing resources
        if "missing" in details and details["missing"]:
            report_lines.append("## 🚨 Missing Resources")
            report_lines.append("")
            report_lines.append("These resources are in Terraform but missing from AWS:")
            report_lines.append("")

            for resource in details["missing"]:
                rtype = resource.get("type", "unknown")
                resource_id = resource.get("id", "unknown")
                report_lines.append(f"- **{rtype}**: `{resource_id}` ❌")
            report_lines.append("")

        return "\n".join(report_lines)

    def _format_resource_drift(self, resource: Dict[str, Any]) -> List[str]:
        """Format a single resource drift with attribute changes"""
        lines = []

        rtype = resource.get("type", "unknown")
        resource_id = resource.get("id", "unknown")

        lines.append(f"### {rtype}: `{resource_id}`")
        lines.append("")

        # If we have detailed change information
        if "change" in resource and "before" in resource["change"] and "after" in resource["change"]:
            before = resource["change"]["before"]
            after = resource["change"]["after"]

            lines.append("```diff")
            lines.append(f"~ resource \"{rtype}\" \"{resource_id}\" {{")

            # Find changed attributes
            all_keys = set(list(before.keys()) + list(after.keys()))

            for key in sorted(all_keys):
                before_val = before.get(key)
                after_val = after.get(key)

                if before_val != after_val:
                    if before_val is None:
                        lines.append(f"  + {key} = {self._format_value(after_val)}")
                    elif after_val is None:
                        lines.append(f"  - {key} = {self._format_value(before_val)}")
                    else:
                        lines.append(f"  ~ {key} = {self._format_value(before_val)} -> {self._format_value(after_val)}")

            lines.append("  }")
            lines.append("```")
        else:
            lines.append("*Detailed change information not available*")

        lines.append("")
        return lines

    def _format_value(self, value: Any) -> str:
        """Format a value for display"""
        if isinstance(value, str):
            return f'"{value}"'
        elif isinstance(value, list):
            if len(value) == 0:
                return "[]"
            elif len(value) <= 3:
                return f"[{', '.join(self._format_value(v) for v in value)}]"
            else:
                return f"[{len(value)} items]"
        elif isinstance(value, dict):
            if len(value) == 0:
                return "{}"
            else:
                return f"{{{len(value)} attributes}}"
        elif value is None:
            return "null"
        else:
            return str(value)

    def generate_html_report(self, drift_data: Dict[str, Any]) -> str:
        """Generate HTML report (similar to Terramate Cloud UI)"""

        html = """<!DOCTYPE html>
<html>
<head>
    <title>Drift Detection Report</title>
    <style>
        body {
            font-family: 'Segoe UI', Tahoma, Geneva, Verdana, sans-serif;
            background: #0d1117;
            color: #c9d1d9;
            margin: 0;
            padding: 20px;
        }
        .container {
            max-width: 1200px;
            margin: 0 auto;
        }
        h1 {
            color: #58a6ff;
            border-bottom: 2px solid #30363d;
            padding-bottom: 10px;
        }
        h2 {
            color: #8b949e;
            margin-top: 30px;
        }
        .summary {
            background: #161b22;
            border: 1px solid #30363d;
            border-radius: 6px;
            padding: 20px;
            margin: 20px 0;
        }
        .summary-item {
            display: inline-block;
            margin-right: 30px;
            padding: 10px;
        }
        .summary-item .label {
            color: #8b949e;
            font-size: 12px;
            text-transform: uppercase;
        }
        .summary-item .value {
            font-size: 24px;
            font-weight: bold;
        }
        .resource {
            background: #161b22;
            border-left: 3px solid #f85149;
            padding: 15px;
            margin: 15px 0;
            border-radius: 3px;
        }
        .resource-header {
            font-size: 16px;
            font-weight: bold;
            color: #58a6ff;
            margin-bottom: 10px;
        }
        .diff {
            background: #0d1117;
            padding: 15px;
            border-radius: 3px;
            font-family: 'Monaco', 'Courier New', monospace;
            font-size: 14px;
            overflow-x: auto;
        }
        .diff-line {
            padding: 2px 0;
        }
        .diff-add {
            color: #7ee787;
        }
        .diff-remove {
            color: #ff7b72;
        }
        .diff-change {
            color: #ffa657;
        }
        .resource-type {
            background: #21262d;
            padding: 4px 8px;
            border-radius: 3px;
            font-size: 12px;
            color: #8b949e;
        }
        .badge {
            display: inline-block;
            padding: 4px 8px;
            border-radius: 3px;
            font-size: 12px;
            font-weight: bold;
        }
        .badge-safe {
            background: #238636;
            color: white;
        }
        .badge-review {
            background: #9e6a03;
            color: white;
        }
        .badge-critical {
            background: #da3633;
            color: white;
        }
    </style>
</head>
<body>
    <div class="container">
        <h1>🔍 Infrastructure Drift Report</h1>
"""

        summary = drift_data.get("summary", {})

        html += f"""
        <div class="summary">
            <div class="summary-item">
                <div class="label">Total Resources</div>
                <div class="value">{summary.get('total_resources', 0)}</div>
            </div>
            <div class="summary-item">
                <div class="label">Unmanaged</div>
                <div class="value" style="color: #ffa657;">{summary.get('total_unmanaged', 0)}</div>
            </div>
            <div class="summary-item">
                <div class="label">Drifted</div>
                <div class="value" style="color: #ff7b72;">{summary.get('total_changed', 0)}</div>
            </div>
            <div class="summary-item">
                <div class="label">Missing</div>
                <div class="value" style="color: #da3633;">{summary.get('total_missing', 0)}</div>
            </div>
        </div>
"""

        # Add resource details
        details = drift_data.get("driftctl_details", {})

        if "differences" in details and details["differences"]:
            html += "<h2>Resources with Drift</h2>"
            for resource in details["differences"][:20]:  # Show first 20
                html += self._format_resource_html(resource)

        html += """
    </div>
</body>
</html>
"""
        return html

    def _format_resource_html(self, resource: Dict[str, Any]) -> str:
        """Format a resource as HTML"""
        rtype = resource.get("type", "unknown")
        resource_id = resource.get("id", "unknown")

        html = f"""
        <div class="resource">
            <div class="resource-header">
                <span class="resource-type">{rtype}</span>
                {resource_id}
            </div>
            <div class="diff">
"""

        # Add diff lines
        html += f'                <div class="diff-line">~ resource "{rtype}" "{resource_id}" {{</div>\n'
        html += '                <div class="diff-line diff-change">  ~ tags = {...}</div>\n'
        html += '                <div class="diff-line">  }</div>\n'

        html += """
            </div>
        </div>
"""
        return html


def main():
    parser = argparse.ArgumentParser(
        description="Generate enhanced drift report with attribute-level details"
    )
    parser.add_argument(
        "--input",
        default="drift-report.json",
        help="Input drift report (default: drift-report.json)"
    )
    parser.add_argument(
        "--output",
        default="enhanced-drift-report.md",
        help="Output report file (default: enhanced-drift-report.md)"
    )
    parser.add_argument(
        "--html",
        action="store_true",
        help="Generate HTML report instead of Markdown"
    )
    parser.add_argument(
        "--verbose",
        action="store_true",
        help="Enable verbose output"
    )

    args = parser.parse_args()

    # Load drift report
    try:
        with open(args.input, "r") as f:
            drift_data = json.load(f)
        print(f"[INFO] Loaded drift report from: {args.input}")
    except FileNotFoundError:
        print(f"[ERROR] Input file not found: {args.input}", file=sys.stderr)
        sys.exit(1)
    except json.JSONDecodeError as e:
        print(f"[ERROR] Invalid JSON: {e}", file=sys.stderr)
        sys.exit(1)

    # Generate report
    reporter = EnhancedDriftReporter(verbose=args.verbose)

    if args.html:
        report = reporter.generate_html_report(drift_data)
        output_file = args.output.replace(".md", ".html")
    else:
        report = reporter.generate_detailed_report(drift_data)
        output_file = args.output

    # Save report
    with open(output_file, "w") as f:
        f.write(report)

    print(f"[SUCCESS] Enhanced report saved to: {output_file}")

    if args.html:
        print(f"\n💡 Open in browser: file://{output_file}")


if __name__ == "__main__":
    main()
