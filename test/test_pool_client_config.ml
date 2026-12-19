(* The configuration the pool gives every client it creates. The value is the
   pool's own: the suite reads it, and does not observe what the HTTP library
   does with a redirect. *)

let config = Masc_http_client.Pool.client_config

let test_no_redirect_is_followed () =
  Alcotest.(check bool) "follow_redirects" false config.Piaf.Config.follow_redirects

let () =
  Alcotest.run "pool_client_config"
    [ ( "client config"
      , [ Alcotest.test_case "no redirect is followed" `Quick test_no_redirect_is_followed ] )
    ]
