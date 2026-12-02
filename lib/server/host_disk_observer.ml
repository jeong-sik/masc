let watch ~clock ~read ~announce =
  let rec loop previous =
    Eio.Time.sleep clock (Keeper_disk_pressure.snapshot_ttl_sec ());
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
      Eio.Fiber.fork ~sw (fun () ->
        watch ~clock ~read:(fun () -> Keeper_disk_pressure.reading ~masc_root ()) ~announce))
;;
