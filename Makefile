# Plateia — thin wrapper over the app's npm scripts.
#
#   make            # list targets
#   make dev        # Vite + the API
#   make check      # lint + typecheck + unit
#
# Everything delegates to ./app, so you can drive the project from the repo root.

APP := app
NPM := npm --prefix $(APP)

.DEFAULT_GOAL := help
.PHONY: help install dev build start preview lint typecheck test unit e2e check \
        db-start db-reset db-seed db-seed-play db-fresh db-fresh-play db-test db-types

help: ## List available targets
	@grep -E '^[a-zA-Z_-]+:.*?## .*$$' $(MAKEFILE_LIST) \
		| awk 'BEGIN {FS = ":.*?## "}; {printf "  %-14s %s\n", $$1, $$2}'

install: ## Install dependencies
	$(NPM) install

dev: ## Run Vite (:5178) and the API (:8787) together
	$(NPM) run dev

build: ## Typecheck, build the SPA, compile the server
	$(NPM) run build

start: ## Run the built app (serves dist/ + /api)
	$(NPM) start

preview: ## Serve the built SPA with Vite preview
	$(NPM) run preview

lint: ## ESLint
	$(NPM) run lint

typecheck: ## tsc --noEmit for client and server
	$(NPM) run typecheck

test: ## Unit tests (Vitest)
	$(NPM) run test:unit

unit: test ## Alias for `test`

e2e: ## End-to-end tests (Playwright; needs the local stack)
	$(NPM) run test:e2e

check: lint typecheck test ## Lint + typecheck + unit tests

db-start: ## Start the local Supabase stack
	$(NPM) run db:start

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
