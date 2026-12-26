(* fixture-frame unit tests for the pure
   state machine.

   No live WSS, no Eio. Drives Discord_gateway_state.step with
   typed inputs constructed in-process. *)

let () =
  Alcotest.run "discord_gateway_state"
    (List.concat
       [ Test_discord_gateway_state_controls.suites
       ; Test_discord_gateway_state_decode.suites
       ; Test_discord_gateway_state_routing.suites
       ; Test_discord_gateway_state_connection.suites
       ])
