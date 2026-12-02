(test
 (name test_server_refusal)
 (modules test_server_refusal)
 (libraries
  masc_test_deps
  masc.server
  masc.json_field
  masc.keeper_contract
  masc
  masc_types
  httpun
  yojson
  alcotest))
