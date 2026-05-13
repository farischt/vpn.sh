SHELL := /bin/bash

REPO_ROOT := $(shell pwd)
TF_DIR    := $(REPO_ROOT)/terraform
ANS_DIR   := $(REPO_ROOT)/ansible

.PHONY: help init lint fmt validate plan apply destroy bootstrap \
        ansible-syntax ansible-run \
        peer-add peer-remove

help:
	@awk 'BEGIN{FS=":.*##"} /^[a-zA-Z_-]+:.*##/ {printf "  %-18s %s\n",$$1,$$2}' $(MAKEFILE_LIST)

init: ## install workstation deps via brew bundle
	brew bundle --file=$(REPO_ROOT)/Brewfile

fmt: ## terraform fmt -recursive
	terraform -chdir=$(TF_DIR) fmt -recursive

lint: ## shellcheck + ansible-lint
	shellcheck $(REPO_ROOT)/scripts/*.sh $(REPO_ROOT)/scripts/_lib/*.sh
	ansible-lint $(ANS_DIR)

validate: ## terraform validate
	terraform -chdir=$(TF_DIR) init -backend=false
	terraform -chdir=$(TF_DIR) validate

plan: ## terraform plan
	@mkdir -p $(REPO_ROOT)/secrets
	terraform -chdir=$(TF_DIR) plan -out=$(REPO_ROOT)/secrets/plan.out

apply: ## terraform apply (uses prior plan)
	terraform -chdir=$(TF_DIR) apply $(REPO_ROOT)/secrets/plan.out

destroy: ## terraform destroy
	terraform -chdir=$(TF_DIR) destroy

ansible-syntax: ## ansible syntax check
	cd $(ANS_DIR) && ansible-playbook --syntax-check site.yml

ansible-run: ## run the playbook
	cd $(ANS_DIR) && ansible-playbook site.yml

bootstrap: ## end-to-end first-time setup (TF + inventory + Ansible)
	$(REPO_ROOT)/scripts/bootstrap.sh

peer-add: ## add a peer; usage: make peer-add NAME=faris-ipad
	@test -n "$(NAME)" || { echo "NAME is required" >&2; exit 1; }
	$(REPO_ROOT)/scripts/add-peer.sh "$(NAME)"

peer-remove: ## remove a peer; usage: make peer-remove NAME=faris-ipad
	@test -n "$(NAME)" || { echo "NAME is required" >&2; exit 1; }
	$(REPO_ROOT)/scripts/remove-peer.sh "$(NAME)"
