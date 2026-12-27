# Tests run in a Neovim that ignores your config and uses throwaway XDG directories.
ISOLATE = env -u NVIM XDG_CONFIG_HOME=$(TMP)/config XDG_DATA_HOME=$(TMP)/data XDG_STATE_HOME=$(TMP)/state XDG_CACHE_HOME=$(TMP)/cache
TMP := $(shell mktemp -d)
NVIM ?= nvim

.PHONY: test smoke-claude smoke-codex

test:
	$(ISOLATE) $(NVIM) --headless -u NONE -i NONE -l tests/run.lua $(FILTER)

# These call a real agent CLI with your credentials on a temporary fixture.
smoke-claude:
	$(ISOLATE) $(NVIM) --headless -u NONE -i NONE -l tests/smoke_real.lua claude

smoke-codex:
	$(ISOLATE) $(NVIM) --headless -u NONE -i NONE -l tests/smoke_real.lua codex
