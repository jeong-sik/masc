(* The server's pool domains collect on the 16M-word heap ([Minor_heap.Server]);
   a pool started from the plain manager would collect on the runtime's. *)
let test_domain_pools_collect_on_the_server_heap ~domain_mgr () =
  let words () = (Gc.get ()).Gc.minor_heap_size in
  let expected =
    match Sys.getenv_opt "OCAMLRUNPARAM" with
    | Some _ -> Domain.join (Domain.spawn words)
    | None -> 16 * 1024 * 1024
  in
  Eio.Switch.run @@ fun sw ->
  let shared, read =
    Server_runtime_bootstrap.For_testing.create_domain_pools ~sw
      ~domain_mgr ~shared:1 ~read:1
  in
  Alcotest.(check int) "shared pool" expected
    (Domain_pool.submit_cpu ~name:__FUNCTION__ shared words);
  Alcotest.(check int) "read pool" expected
    (Domain_pool.submit_cpu ~name:__FUNCTION__ read words)
;;

let suites ~domain_mgr =
  [ ( "minor heap"
    , [ Alcotest.test_case "the pools collect on the server's heap" `Quick
          (test_domain_pools_collect_on_the_server_heap ~domain_mgr)
      ] )
  ]
