(* Every [test_*] executable that links [masc_test_deps] publishes
   test-only operator access at startup
   ({!Runtime_account_access.For_testing.publish_test_operator_access}).
   Non-[test_*] helper executables that link [masc_test_deps] (such as
   [bench_keeper_checkpoint_store]) fall back to
   {!Runtime_account_access.publish_host_tool}.

   A process publishes its access once. A test that publishes another access
   itself, a multi-account zone or the publication under test, lists its
   libraries without [masc_test_deps] or uses
   {!Runtime_account_access.For_testing.with_published}. *)
let () =
  let root = Filename.temp_dir "masc-test-account-access-" "" in
  let published =
    if Host_config.is_test_mode (Host_config.host ()).test_mode
    then
      Runtime_account_access.For_testing.publish_test_operator_access ~base_path:root
      |> Result.map_error Runtime_account_access.publish_error_to_string
    else
      let sigchld_before = Sys.signal Sys.sigchld Sys.Signal_default in
      Fun.protect
        ~finally:(fun () -> Sys.set_signal Sys.sigchld sigchld_before)
        (fun () ->
           Eio_main.run (fun _env ->
             Runtime_account_access.publish_host_tool
               ~base_path:root
               ~config_dir:(Some (Filename.concat root "config"))
             |> Result.map_error fst))
  in
  Unix.rmdir root;
  match published with
  | Ok () -> ()
  | Error message -> failwith message
;;
