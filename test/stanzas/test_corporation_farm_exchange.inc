(test
 (name test_corporation_farm_exchange)
 (modules test_corporation_farm_exchange)
 (deps
  ../docs/examples/corporation-farm/corporation_farm.toml
  ../docs/examples/corporation-farm/dry_wit_catalog.toml)
 (libraries
  alcotest
  yojson
  zarith
  masc.candle_exchange
  masc.candle_exchange_mcp
  masc.rbac_projection
  masc.world_pack))
