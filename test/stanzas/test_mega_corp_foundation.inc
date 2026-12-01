(test
 (name test_mega_corp_foundation)
 (modules test_mega_corp_foundation)
 (deps ../docs/examples/corporation-farm/corporation_farm.toml)
 (libraries
  alcotest
  yojson
  zarith
  masc.attention_scheduler
  masc.candle_exchange
  masc.farm_charter))
