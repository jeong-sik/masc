(* The login routes over the server's HTTP/1 router (plan C3-8c): a browser's
   requests go in as bytes to a router that holds the routes of
   Server_login_http over a zone on real files, and the bytes that come back
   are read as a browser reads them. The test plays GitHub through the
   transport functions of the routes, so nothing leaves the process. What the
   routes decide is tested in test_login_routes and test_login_allowlist_routes;
   this suite is about what reaches them and what they write. *)

let () =
  Alcotest.run
    "server_login_http"
    (List.concat
       [ Test_server_login_http_browser.suites
       ; Test_server_login_http_mcp.suites
       ; Test_server_login_http_patch_plan.suites
       ; Test_server_login_http_patch_rehearsal.suites
       ; Test_server_login_http_patch_samples.suites
       ; Test_server_login_http_keys.suites
       ; Test_server_login_http_access.suites
       ; Test_server_login_http_world_reviews.suites
       ; Test_server_login_http_observers.suites
       ])
