let reconciler ~sw ~clock ~(config : Workspace.config) =
  let base_path = config.base_path in
  let fork_channel = Server_keeper_fork_channel.channel ~sw ~clock ~config in
  fun () ->
    let failed why = Log.Server.warn "keeper fork supervisor unavailable: %s" why in
    match Keeper_fork_workspace.find ~base_path with
    | Some runner -> Keeper_fork_runner.pulse runner
    | None ->
      let start () =
        let panel = Server_keeper_fork_radio.panel ~sw ~config in
        match Keeper_fork_service.start ~sw ~base_path
                ~panel ~channel:fork_channel with
        | Ok _ -> ()
        | Error why -> failed why in
      let directory = Common.masc_dir_from_base_path ~base_path in
      match Systhread_host.run ~label:"keeper-fork-presence"
              (fun () -> Keeper_fork_store.exists ~directory) with
      | Error error -> failed (Keeper_fork_store.describe error)
      | Ok true -> start ()
      | Ok false ->
        (* A workspace without an operator Keeper that can fork gets no journal. *)
        let can_fork (entry : Keeper_registry.registry_entry) =
          Keeper_fork_access.can_fork ~keeper:entry.meta.name in
        if List.exists can_fork (Keeper_registry.all ~base_path ()) then start ()
;;
