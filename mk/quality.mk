.PHONY: diagnostics-disk-hygiene fix-disk-hygiene fix-disk-hygiene-hard fmt fmt-check ci

# Disk hygiene snapshot for Dune cache drift, isolated builds, worktree fan-out.
diagnostics-disk-hygiene:
	bash scripts/disk-hygiene.sh

# Safe fixes only: trim the global Dune cache.
fix-disk-hygiene:
	bash scripts/disk-hygiene.sh --fix

# Hard reset path for cache drift: also reset ~/.cache/dune and remove stray _build_* dirs.
fix-disk-hygiene-hard:
	bash scripts/disk-hygiene.sh --fix --reset-dune-cache --clean-extra-build-dirs

# Format code (if ocamlformat is installed)
fmt:
	dune fmt --root . || true

# Check formatting (if ocamlformat is installed)
fmt-check:
	@if command -v ocamlformat >/dev/null 2>&1; then \
	  dune fmt --root . --preview; \
	else \
	  echo "fmt-check: skipped (ocamlformat not installed)"; \
	fi

# CI target (for GitHub Actions)
ci: fmt-check test test-contract test-transport
	@echo "CI checks passed!"
