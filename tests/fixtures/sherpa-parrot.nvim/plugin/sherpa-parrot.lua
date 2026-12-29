-- An example of a provider in a plugin of its own, see |sherpa-adapter|. It is also what
-- tests/adapter_spec.lua runs. Without Sherpa it does nothing.
local ok, provider = pcall(require, "sherpa.provider")
if ok then
  provider.register("parrot", require("sherpa_parrot"))
end
