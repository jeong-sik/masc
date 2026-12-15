.PHONY: all build dashboard dev-dashboard build-all doc install install-deps pin-external-deps dev-setup run

# Default target — OCaml + dashboard
all: build-all

# Build OCaml and keep the Dashboard on the checkout source revision
build:
	scripts/dune-local.sh build
	@scripts/build-dashboard-if-needed.sh

# Build dashboard SPA (Vite) — force rebuild
dashboard:
	cd dashboard && pnpm install --frozen-lockfile && pnpm run build

# Dashboard dev server (Vite HMR, proxies /api + /mcp to MASC :8935)
dev-dashboard:
	cd dashboard && pnpm dev

# Build everything: main masc + React dashboard.
build-all: build

# Read the literal Make value and quote it once for the recipe shell.
base_path_arg = $(if $(strip $(value BASE_PATH)),--base-path '$(subst ','"'"',$(value BASE_PATH))')

# Build and install local binaries into ~/.local/bin (or PREFIX).
# BASE_PATH names the workspace the new build must accept; without it the
# install checks the workspace masc itself would start on.
install:
	bash scripts/install-local-build.sh $(if $(PREFIX),--prefix "$(PREFIX)") $(base_path_arg)

# Generate documentation
doc:
	scripts/dune-local.sh build @doc
	@echo "Documentation generated at _build/default/_doc/_html/index.html"

# Install dependencies
install-deps:
	opam install ./masc.opam --deps-only --with-test -y

# Align external opam pins to repo SSOT.
pin-external-deps:
	bash scripts/opam-pin-external-deps.sh

# Development setup (installs pinned external packages + opam deps)
dev-setup:
	bash scripts/opam-pin-external-deps.sh --install
	$(MAKE) install-deps
	@echo "Development environment ready!"

# Start the MCP server (local development, standard port 8935) on BASE_PATH,
# or on the workspace masc itself picks when BASE_PATH is empty.
run:
	dune exec --root . masc -- start --port 8935 $(base_path_arg)
