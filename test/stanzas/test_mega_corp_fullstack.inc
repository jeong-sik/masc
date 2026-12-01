(test
 (name test_mega_corp_fullstack)
 (modules test_mega_corp_fullstack)
 (deps
  ../docs/examples/corporation-farm/corporation_farm.toml
  ../docs/examples/corporation-farm/dry_wit_catalog.toml)
 (libraries
  alcotest
  yojson
  zarith
  masc.attention_scheduler
  masc.candle_exchange
  masc.candle_exchange_mcp
  masc.checkpoint_header
  masc.core_signal
  masc.farm_charter
  masc.rbac_projection
  masc.sandbox_tenancy
  masc.temporal_graph
  masc.tool_morphism
  masc.tui_studio
  masc.world_pack))
