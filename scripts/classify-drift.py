#!/usr/bin/env python3
"""
Drift Classification Script

This script analyzes drift detection results and classifies each drift
by severity level: SAFE, REVIEW, or CRITICAL.

Usage:
    ./classify-drift.py [options]

Options:
    --input FILE        Input drift report JSON file (default: drift-report.json)
    --output FILE       Output classified report (default: classified-drift-report.json)
    --verbose           Enable verbose output
    --help              Show this help message

Classification Levels:
    SAFE     - Minor drifts that can be auto-fixed (tags, descriptions, etc.)
    REVIEW   - Configuration changes that need human review
    CRITICAL - Security-sensitive or destructive changes
"""

import argparse
import json
import sys
from datetime import datetime
from typing import Dict, List, Any
from enum import Enum


class DriftSeverity(str, Enum):
    """Drift severity levels"""
    SAFE = "SAFE"
    REVIEW = "REVIEW"
    CRITICAL = "CRITICAL"


class DriftClassifier:
    """Classifies infrastructure drift by severity"""

    # Resource types and attributes that are considered SAFE to auto-fix
    SAFE_ATTRIBUTES = {
        "tags": ["tags", "tags_all"],
        "descriptions": ["description", "comment"],
        "names": ["name_prefix"],
    }

    # Resource types that are always CRITICAL
    CRITICAL_RESOURCE_TYPES = [
        "aws_iam_role",
        "aws_iam_policy",
        "aws_security_group",
        "aws_db_instance",
        "aws_kms_key",
        "aws_s3_bucket_policy",
        "aws_lambda_function",
    ]

    # Attributes that are always CRITICAL
    CRITICAL_ATTRIBUTES = [
        "publicly_accessible",
        "deletion_protection",
        "encryption",
        "kms_key_id",
        "iam_role",
        "policy",
        "security_group_ids",
        "ingress",
        "egress",
        "password",
        "master_password",
        "key_policy",
    ]

    # Resource changes that indicate REVIEW needed
    REVIEW_INDICATORS = [
        "instance_type",
        "allocated_storage",
        "engine_version",
        "parameter_group",
        "subnet_ids",
        "vpc_id",
        "cidr_block",
        "ami",
        "availability_zone",
    ]

    def __init__(self, verbose: bool = False):
        self.verbose = verbose

    def log(self, message: str):
        """Log message if verbose mode is enabled"""
        if self.verbose:
            print(f"[DEBUG] {message}")

    def classify_resource_type(self, resource_type: str) -> DriftSeverity:
        """Classify drift based on resource type"""
        if resource_type in self.CRITICAL_RESOURCE_TYPES:
            return DriftSeverity.CRITICAL
        return DriftSeverity.REVIEW  # Default to review

    def classify_attribute_change(self, attribute: str, old_value: Any, new_value: Any) -> DriftSeverity:
        """Classify drift based on attribute changes"""

        # Check if attribute is in SAFE list
        for safe_category, safe_attrs in self.SAFE_ATTRIBUTES.items():
            if attribute in safe_attrs:
                self.log(f"Attribute '{attribute}' classified as SAFE ({safe_category})")
                return DriftSeverity.SAFE

        # Check if attribute is CRITICAL
        if any(crit_attr in attribute.lower() for crit_attr in self.CRITICAL_ATTRIBUTES):
            self.log(f"Attribute '{attribute}' classified as CRITICAL")
            return DriftSeverity.CRITICAL

        # Check if attribute indicates REVIEW needed
        if any(review_ind in attribute.lower() for review_ind in self.REVIEW_INDICATORS):
            self.log(f"Attribute '{attribute}' classified as REVIEW")
            return DriftSeverity.REVIEW

        # Default to REVIEW for unknown attributes
        return DriftSeverity.REVIEW

    def classify_drift_item(self, drift_item: Dict[str, Any]) -> Dict[str, Any]:
        """Classify a single drift item"""
        resource_type = drift_item.get("type", "")
        resource_id = drift_item.get("id", "")
        changes = drift_item.get("changes", {})

        self.log(f"Classifying {resource_type}: {resource_id}")

        # Start with resource type classification
        severity = self.classify_resource_type(resource_type)

        # Check attribute-level changes if available
        attribute_severities = []
        if changes:
            for attr, change_info in changes.items():
                old_val = change_info.get("old")
                new_val = change_info.get("new")
                attr_severity = self.classify_attribute_change(attr, old_val, new_val)
                attribute_severities.append(attr_severity)

        # If any attribute is CRITICAL, the whole resource is CRITICAL
        if DriftSeverity.CRITICAL in attribute_severities:
            severity = DriftSeverity.CRITICAL
        # If all attributes are SAFE, the resource is SAFE
        elif all(s == DriftSeverity.SAFE for s in attribute_severities):
            severity = DriftSeverity.SAFE
        # If no CRITICAL but some REVIEW, it's REVIEW
        elif DriftSeverity.REVIEW in attribute_severities:
            severity = DriftSeverity.REVIEW

        # Add classification to drift item
        classified_item = drift_item.copy()
        classified_item["severity"] = severity.value
        classified_item["classification_reason"] = self._get_classification_reason(
            severity, resource_type, attribute_severities
        )

        return classified_item

    def _get_classification_reason(
        self, severity: DriftSeverity, resource_type: str, attribute_severities: List[DriftSeverity]
    ) -> str:
        """Generate human-readable reason for classification"""
        if severity == DriftSeverity.CRITICAL:
            if resource_type in self.CRITICAL_RESOURCE_TYPES:
                return f"Critical resource type: {resource_type}"
            return "Contains critical security or infrastructure changes"
        elif severity == DriftSeverity.SAFE:
            return "Only safe attributes changed (tags, descriptions, etc.)"
        else:
            return "Configuration changes require manual review"

    def classify_drift_report(self, report: Dict[str, Any]) -> Dict[str, Any]:
        """Classify all drifts in a report"""
        classified_report = report.copy()
        classified_report["classification_date"] = datetime.utcnow().isoformat() + "Z"

        # Initialize counters
        counters = {
            "safe": 0,
            "review": 0,
            "critical": 0,
        }

        # Classify driftctl details
        if "driftctl_details" in report:
            details = report["driftctl_details"]

            # Classify unmanaged resources
            if "unmanaged" in details and details["unmanaged"]:
                classified_unmanaged = []
                for item in details["unmanaged"]:
                    classified_item = self.classify_drift_item(item)
                    classified_unmanaged.append(classified_item)
                    counters[classified_item["severity"].lower()] += 1

                classified_report["driftctl_details"]["unmanaged"] = classified_unmanaged

            # Classify missing resources
            if "missing" in details and details["missing"]:
                classified_missing = []
                for item in details["missing"]:
                    classified_item = self.classify_drift_item(item)
                    classified_item["severity"] = DriftSeverity.CRITICAL.value  # Missing resources are always critical
                    classified_item["classification_reason"] = "Resource defined in Terraform but missing in AWS"
                    classified_missing.append(classified_item)
                    counters["critical"] += 1

                classified_report["driftctl_details"]["missing"] = classified_missing

            # Classify changed/drifted resources
            if "differences" in details and details["differences"]:
                classified_differences = []
                for item in details["differences"]:
                    classified_item = self.classify_drift_item(item)
                    classified_differences.append(classified_item)
                    counters[classified_item["severity"].lower()] += 1

                classified_report["driftctl_details"]["differences"] = classified_differences

        # Add classification summary
        classified_report["classification_summary"] = {
            "total_classified": sum(counters.values()),
            "safe_drifts": counters["safe"],
            "review_drifts": counters["review"],
            "critical_drifts": counters["critical"],
            "recommended_action": self._get_recommended_action(counters),
        }

        return classified_report

    def _get_recommended_action(self, counters: Dict[str, int]) -> str:
        """Get recommended action based on classification counts"""
        if counters["critical"] > 0:
            return "ALERT: Critical drifts detected. Immediate attention required."
        elif counters["review"] > 0:
            return "Manual review required for configuration changes."
        elif counters["safe"] > 0:
            return "Safe drifts detected. Can be auto-fixed with approval."
        else:
            return "No drifts detected."


def main():
    parser = argparse.ArgumentParser(
        description="Classify infrastructure drift by severity",
        formatter_class=argparse.RawDescriptionHelpFormatter,
        epilog=__doc__,
    )
    parser.add_argument(
        "--input",
        default="drift-report.json",
        help="Input drift report JSON file (default: drift-report.json)",
    )
    parser.add_argument(
        "--output",
        default="classified-drift-report.json",
        help="Output classified report (default: classified-drift-report.json)",
    )
    parser.add_argument(
        "--verbose",
        action="store_true",
        help="Enable verbose output",
    )

    args = parser.parse_args()

    # Load drift report
    try:
        with open(args.input, "r") as f:
            report = json.load(f)
        print(f"[INFO] Loaded drift report from: {args.input}")
    except FileNotFoundError:
        print(f"[ERROR] Input file not found: {args.input}", file=sys.stderr)
        sys.exit(1)
    except json.JSONDecodeError as e:
        print(f"[ERROR] Invalid JSON in input file: {e}", file=sys.stderr)
        sys.exit(1)

    # Classify drifts
    classifier = DriftClassifier(verbose=args.verbose)
    classified_report = classifier.classify_drift_report(report)

    # Save classified report
    with open(args.output, "w") as f:
        json.dump(classified_report, f, indent=2)

    print(f"[SUCCESS] Classified report saved to: {args.output}")

    # Print summary
    summary = classified_report.get("classification_summary", {})
    print("\n" + "=" * 50)
    print("      DRIFT CLASSIFICATION SUMMARY")
    print("=" * 50)
    print(f"Total classified:     {summary.get('total_classified', 0)}")
    print(f"  \033[0;32mSAFE:               {summary.get('safe_drifts', 0)}\033[0m")
    print(f"  \033[1;33mREVIEW:             {summary.get('review_drifts', 0)}\033[0m")
    print(f"  \033[0;31mCRITICAL:           {summary.get('critical_drifts', 0)}\033[0m")
    print("=" * 50)
    print(f"Recommended action:\n  {summary.get('recommended_action', 'N/A')}")
    print("=" * 50)
    print()

    # Exit with appropriate code
    if summary.get("critical_drifts", 0) > 0:
        sys.exit(2)  # Critical drifts detected
    elif summary.get("review_drifts", 0) > 0 or summary.get("safe_drifts", 0) > 0:
        sys.exit(0)  # Drifts detected but not critical
    else:
        sys.exit(0)  # No drifts


if __name__ == "__main__":
    main()
