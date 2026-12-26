(** The compact dashboard makes no message or lease observations. *)
open Backend_store_fixture

let with_dashboard f =
  let previous = Fs_compat.get_fs_opt () in
  let restore () =
    match previous with
    | Some fs -> Fs_compat.set_fs fs
    | None -> Fs_compat.clear_fs ()
  in
  Fun.protect ~finally:restore @@ fun () ->
  with_store @@ fun ~fs ~config store ->
  Fs_compat.set_fs fs;
  f ~fs ~config store

let test_requested_reads () =
  with_dashboard @@ fun ~fs ~config store ->
  ignore (Workspace_core.init config ~agent_name:None);
  Eio.Path.mkdirs ~exists_ok:true ~perm:0o700 Eio.Path.(fs / Workspace_core.messages_dir config);
  Alcotest.(check bool) "a lease records a nonempty root" true
    (require (Backend.FileSystem.acquire_lock store ~key:"observed" ~owner:"fixture" ~ttl_seconds:60));
  let locks = Filename.concat config.backend_config.base_path Storage_lock_path.directory_name in
  let visited = ref false in
  let observe path =
    if String.equal path locks || String.starts_with ~prefix:(locks ^ "/") path then visited := true
  in
  let observed = observe_fs fs ~on_read:observe ~input:(fun path -> observe path; path) in
  let reader = Backend.FileSystem.create ~fs:observed config.backend_config in
  let config = { config with backend = Workspace_core.FileSystem reader } in
  (* A file in place of the message directory refuses whoever reads it. *)
  let messages = Workspace_core.messages_dir config in
  let aside = messages ^ ".aside" in
  Unix.rename messages aside;
  Out_channel.with_open_bin messages ignore;
  ignore (Dashboard.generate_compact config);
  Alcotest.(check bool) "compact skips lease inventory" false !visited;
  (match Dashboard.generate config with
   | exception Sys_error _ -> ()
   | (_ : string) -> Alcotest.fail "the full view did not read the message directory");
  Unix.unlink messages;
  Unix.rename aside messages;
  ignore (Dashboard.generate config);
  Alcotest.(check bool) "full read the lease inventory" true !visited

let test_one_observation () =
  with_dashboard @@ fun ~fs ~config _ ->
  ignore (Workspace_core.init config ~agent_name:None);
  let state = Workspace_core.state_path config in
  let checks = ref 0 in
  let stating path = if String.equal path state then incr checks in
  Fs_compat.set_fs (observe_fs fs ~stating);
  let counted read =
    checks := 0;
    ignore (read config);
    !checks
  in
  Alcotest.(check bool) "the probe sees a separate presence check" true
    (counted Workspace_core.is_initialized > 0);
  let membership = counted Workspace_core.get_active_agent_sources_observed in
  Alcotest.(check int) "compact reuses membership" membership (counted Dashboard.generate_compact);
  Alcotest.(check int) "full reuses membership" membership (counted (fun c -> Dashboard.generate c))

let () =
  Alcotest.run "Dashboard reads"
    [ "inventory",
      [ Alcotest.test_case "only the requested data" `Quick test_requested_reads
      ; Alcotest.test_case "one initialization observation" `Quick test_one_observation
      ] ]
