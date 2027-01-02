SHELL := /bin/bash
REGION ?= eu-north-1
INFRA_DIR ?= infra
BUCKET ?= nuscene-meta-bucket-264524063905
INGEST_FN ?= nuscenes-catalog-v0-ingest

.PHONY: up sync backfill smoke viewer-config all
check-env:
	@if [ -z "$${AWS_ACCESS_KEY_ID:-}" ] && [ -z "$${AWS_PROFILE:-}" ]; then \
		echo "Erreur : ni AWS_ACCESS_KEY_ID ni AWS_PROFILE n'est exporté."; \
		echo "Exemple : export AWS_PROFILE=mon-profil   (ou aws sso login)"; \
		exit 1; \
	fi
	@aws sts get-caller-identity --region "$(REGION)" >/dev/null 2>&1 || { \
		echo "Erreur : credentials AWS invalides ou expirées."; \
		exit 1; \
	}
	@echo "Auth AWS OK"
	
up:
	terraform -chdir=$(INFRA_DIR) apply -auto-approve
	@$(MAKE) viewer-config

viewer-config:
	@BASE_URL=$$(terraform -chdir=$(INFRA_DIR) output -raw api_base_url); \
	printf '{"apiBaseUrl":"%s"}\n' "$$BASE_URL" > viewer/config.json; \
	echo "viewer/config.json -> $$BASE_URL"

sync:
	aws s3 sync ./v1.0-mini/ "s3://$(BUCKET)/v1.0-mini/" --region "$(REGION)" --exclude "sweeps/*"
	aws s3 sync ./v1.0-mini/ "s3://$(BUCKET)/media/v1.0-mini/" --region "$(REGION)" --exclude "sweeps/*"

backfill:
	aws lambda invoke \
	  --region "$(REGION)" \
	  --function-name "$(INGEST_FN)" \
	  --payload '{"action":"backfill_cam_front"}' \
	  --cli-binary-format raw-in-base64-out \
	  /tmp/backfill.json && cat /tmp/backfill.json && echo

smoke:
	@BASE_URL=$$(terraform -chdir=$(INFRA_DIR) output -raw api_base_url); \
	echo "GET $$BASE_URL/scenes?limit=2"; \
	curl -fsS "$$BASE_URL/scenes?limit=2" | head -c 600 && echo

all: up sync backfill smoke