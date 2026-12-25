(** The declared-provider contract and the exchange it drives.

    Every case here runs without a provider: the exchange takes its HTTP call
    as an argument, so what is pinned is the request this builds and the
    answer it accepts, which is the part a live provider cannot tell us
    anything about anyway. *)

let () =
  Alcotest.run "keeper_oauth_identity"
    (List.concat
       [ Test_keeper_oauth_identity_declaration.suites
       ; Test_keeper_oauth_identity_exchange.suites
       ; Test_keeper_oauth_identity_discovery.suites
       ; Test_keeper_oauth_identity_login.suites
       ; Test_keeper_oauth_identity_clients.suites
       ; Test_keeper_oauth_identity_pending.suites
       ])
