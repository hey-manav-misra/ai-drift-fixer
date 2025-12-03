
AWS_PROFILE ?= default
AWS_VAULT_SESSION ?= 12h
TERRAFORM_COMMAND = terramate
TERRAFORM_PLAN_BINARY = tfplan.binary
TERRAFORM_PLAN_JSON = tfplan.json
OPA_POLICY = policy.rego

# Default target
all: check

# Authenticate on AWS with AWS Vault
auth:
	@echo ">>> Authenticating on AWS using aws-vault..."
	aws-vault exec $(AWS_PROFILE) --duration=$(AWS_VAULT_SESSION) -- true

# Initialize Terragrunt
init:
	@echo ">>> Initializing $(TERRAFORM_COMMAND)..."
	$(TERRAFORM_COMMAND) init

# Generate Terraform plan (authenticated)
plan: auth
	@echo ">>> Generating Terraform plan..."
	$(TERRAFORM_COMMAND) plan -out=$(TERRAFORM_PLAN_BINARY)

# Convert plan to JSON
convert: auth
	@echo ">>> Convert Terraform plan to JSON..."
	$(TERRAFORM_COMMAND) show -json $(TERRAFORM_PLAN_BINARY) > $(TERRAFORM_PLAN_JSON)

# Check plan with OPA
opa-check:
	@echo ">>> Checking Terraform plan with OPA..."
	opa eval -i $(TERRAFORM_PLAN_JSON) -d $(OPA_POLICY) "data.terraform.tags_check.deny"

# Main target: execute all steps
check: auth plan convert opa-check

# Clean generated files
clean:
	@echo ">>> Cleaning generated files..."
	rm -f $(TERRAFORM_PLAN_BINARY) $(TERRAFORM_PLAN_JSON)

# Help
help:
	@echo "Makefile for Infrastructure repository"
	@echo ""
	@echo "Available commands:"
	@echo "  make auth    - Authenticate on AWS using aws-vault"
	@echo "  make plan        - Generate Terraform plan (authenticated)"
	@echo "  make convert     - Convert Terraform plan to JSON"
	@echo "  make opa-check   - Check Terraform plan using OPA"
	@echo "  make check       - Execute all steps (aws-auth, plan, convert and opa-check)"
	@echo "  make clean       - Remove generated files"