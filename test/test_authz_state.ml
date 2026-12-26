(* The state that the records of the authorization log add up to. The mode
   events are checked pair by pair, every kind that no layer reads yet is
   refused before and after the bootstrap, and the log that the real
   Fresh_bootstrap writes folds to the workspace it set up. *)

let () =
  Alcotest.run
    "authz_state"
    (List.concat
       [ Test_authz_state_membership.suites
       ; Test_authz_state_credentials.suites
       ; Test_authz_state_keepers.suites
       ])
