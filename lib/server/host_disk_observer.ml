let watch ~clock ~period ~read ~announce =
  let rec loop previous =
    Eio.Time.sleep clock period;
    let current = read () in
    if not (Keeper_disk_pressure.equal_reading previous current) then announce ();
    loop current
  in
  loop (read ())
;;

let install ~state ~sw ~clock =
  Server_observation_refresh.install_scoped ~state ~sw
    ~install:(fun ~scope ~sw ~is_current ->
      let config = scope.Mcp_server.config in
      let masc_root = Workspace.masc_dir config in
      let announce () =
        if is_current ()
        then
          Dashboard_observation_commit.written ~base_path:config.base_path
            ~scope:`Workspace `Host_disk
      in
      Server_bootstrap_loops_fiber.fork_logged_fiber ~sw
        ~on_error:(fun exn ->
          Llm_provider.Reserved_exn.reraise_if_reserved exn;
          Server_bootstrap_loops_fiber.log_server_fiber_crash "host disk observer" exn)
        (fun () ->
          (* Read inside the fiber, like every other reader of this setting:
             a malformed value stops this observer only, and the disk section
             of the Shell reports the same error to its readers. *)
          let period = Keeper_disk_pressure.snapshot_ttl_sec () in
          watch ~clock ~period
            ~read:(fun () -> Keeper_disk_pressure.reading ~masc_root ())
            ~announce))
;;
