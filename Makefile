# Tests run in a Neovim that ignores your config and uses throwaway XDG directories.
ISOLATE = env -u NVIM XDG_CONFIG_HOME=$(TMP)/config XDG_DATA_HOME=$(TMP)/data XDG_STATE_HOME=$(TMP)/state XDG_CACHE_HOME=$(TMP)/cache
TMP := $(shell mktemp -d)
NVIM ?= nvim

export FILTER SPEC SHARD

.PHONY: test test-vanilla smoke-claude smoke-codex

# cquit is only reached when the runner itself fails to load.
test:
	$(ISOLATE) $(NVIM) --headless -u NONE -i NONE -c "luafile tests/run.lua" -c cquit

# Only the check that Sherpa works alone: stock Neovim, no config, no other plugin.
test-vanilla:
	$(MAKE) test SPEC=vanilla

# These call a real agent CLI with your credentials on a temporary fixture.
smoke-claude:
	$(ISOLATE) $(NVIM) --headless -u NONE -i NONE -l tests/smoke_real.lua claude

smoke-codex:
	$(ISOLATE) $(NVIM) --headless -u NONE -i NONE -l tests/smoke_real.lua codex
