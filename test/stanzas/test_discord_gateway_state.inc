; Pure state-machine tests.
; Direct minimal deps instead of masc_test_deps superset so we don't
; transitively pull modules currently broken on main (runtime/keeper
; type drift, ref MEMORY.md CI gate skip two-strikes 24h note).
(test
 (name test_discord_gateway_state)
 (modules
   test_discord_gateway_state
   test_discord_gateway_state_connection
   test_discord_gateway_state_controls
   test_discord_gateway_state_decode
   test_discord_gateway_state_fixture
   test_discord_gateway_state_routing)
 (libraries alcotest yojson masc.gate masc.board_addressing))
