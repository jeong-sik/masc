(** The compact dashboard makes no message or lease observations. *)
open Backend_store_fixture

let message_reads () =
  let hits, misses, _ = Workspace_core.message_dir_cache_stats () in
  hits + misses

let test_requested_reads () =
  with_store @@ fun ~fs ~config store ->
  Fs_compat.set_fs fs;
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
  let before = message_reads () in
  ignore (Dashboard.generate_compact config);
  Alcotest.(check int) "compact skips message inventory" before (message_reads ());
  Alcotest.(check bool) "compact skips lease inventory" false !visited;
  ignore (Dashboard.generate config);
  Alcotest.(check bool) "full read the message inventory" true (message_reads () > before);
  Alcotest.(check bool) "full read the lease inventory" true !visited

let () =
  Alcotest.run "Dashboard reads"
    [ "inventory", [ Alcotest.test_case "only the requested data" `Quick test_requested_reads ] ]
