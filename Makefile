# Plateia — thin wrapper over the app's npm scripts.
#
#   make            # list targets
#   make dev        # Vite + the API
#   make check      # lint + SQL format check + typecheck + unit
#
# Everything delegates to ./app, so you can drive the project from the repo root.

APP := app
NPM := npm --prefix $(APP)

.DEFAULT_GOAL := help
.PHONY: help install up dev dev-users build start preview lint lint-sql fmt-sql typecheck test unit e2e check \
        db-start db-reset db-seed db-seed-play db-fresh db-fresh-play db-test db-types functions-serve test-functions \
        translations-push translations-pull translations-pull-reviewed translations-validate \
        landing-build landing-preview

help: ## List available targets
	@grep -E '^[a-zA-Z_-]+:.*?## .*$$' $(MAKEFILE_LIST) \
		| awk 'BEGIN {FS = ":.*?## "}; {printf "  %-14s %s\n", $$1, $$2}'

install: ## Install dependencies
	$(NPM) install

up: ## Start local Supabase, Edge Functions, API + web together
	$(NPM) run dev:all

dev: ## Run Vite (:5178) and the API (:8787) together
	$(NPM) run dev

dev-users: ## Create local dev users a-z (COUNT=3 default, max 26)
	$(NPM) run dev:users -- $(if $(COUNT),$(COUNT),3)

build: ## Typecheck, build the SPA, compile the server
	$(NPM) run build

start: ## Run the built app (serves dist/ + /api)
	$(NPM) start

preview: ## Serve the built SPA with Vite preview
	$(NPM) run preview

lint: ## ESLint
	$(NPM) run lint

lint-sql: ## Check SQL formatting with pg_format (no changes)
	@command -v pg_format >/dev/null 2>&1 || { echo "pg_format not found. Install it with: brew install pgformatter (macOS) or see https://github.com/darold/pgFormatter"; exit 1; }
	@tmp=$$(mktemp -d); fail=0; \
	for f in $$(cd $(APP) && find supabase -name '*.sql' | sort); do \
		(cd $(APP) && pg_format -c .pg_format "$$f") > "$$tmp/formatted.sql" || { rm -rf "$$tmp"; exit 1; }; \
		if ! diff -u "$(APP)/$$f" "$$tmp/formatted.sql"; then fail=1; fi; \
	done; \
	rm -rf "$$tmp"; \
	if [ $$fail -ne 0 ]; then echo "SQL files need formatting. Run 'make fmt-sql'."; exit 1; fi; \
	echo "SQL formatting OK"

fmt-sql: ## Format app/supabase/**/*.sql in place with pg_format
	@command -v pg_format >/dev/null 2>&1 || { echo "pg_format not found. Install it with: brew install pgformatter (macOS) or see https://github.com/darold/pgFormatter"; exit 1; }
	cd $(APP) && find supabase -name '*.sql' -print0 | xargs -0 pg_format -c .pg_format -i
	@echo "SQL formatted"

typecheck: ## tsc --noEmit for client and server
	$(NPM) run typecheck

test: ## Unit tests (Vitest)
	$(NPM) run test:unit

unit: test ## Alias for `test`

test-functions: ## Edge Function handler tests (mocked provider)
	$(NPM) run test:functions

e2e: ## End-to-end tests (Playwright; needs the local stack)
	$(NPM) run test:e2e

translations-validate: ## Validate enabled translation catalogs
	$(NPM) run i18n:validate

check: lint lint-sql typecheck translations-validate test test-functions ## Lint + SQL format check + typecheck + i18n + unit + function tests

translations-push: ## Validate and push English source catalogs to Transifex (needs TX_TOKEN)
	$(NPM) run translations:push

translations-pull: ## Pull all translations from Transifex and validate (needs TX_TOKEN)
	$(NPM) run translations:pull

translations-pull-reviewed: ## Pull reviewed/proofread translations and validate (needs TX_TOKEN)
	$(NPM) run translations:pull:reviewed

landing-build: ## Compile static landing pages into landing_page/dist
	$(NPM) run landing:build

landing-preview: ## Serve compiled landing pages locally
	$(NPM) run landing:preview

db-start: ## Start the local Supabase stack
	$(NPM) run db:start

functions-serve: ## Serve Supabase Edge Functions locally
	$(NPM) run functions:serve

db-reset: ## Re-apply migrations — clean, empty database (no seed)
	$(NPM) run db:reset

db-seed: ## Load the test fixture (run before db-test)
	$(NPM) run db:seed

db-seed-play: ## Load the fixture plus ~300 users / ~500 posts
	$(NPM) run db:seed:play

db-fresh: ## db-reset then db-seed
	$(NPM) run db:fresh

db-fresh-play: ## db-reset then db-seed:play
	$(NPM) run db:fresh:play

db-test: ## pgTAP DB/RLS tests (run db-seed first)
	$(NPM) run db:test

db-types: ## Regenerate src/lib/supabase/database.types.ts
	$(NPM) run db:types
