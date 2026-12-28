let install ~sw ~clock ~(config : Workspace.config) =
  let base_path = config.base_path in
  (* The announcement neither yields nor raises, so the ledger writer can make
     it right after its append. *)
  let announce () = Workspace_dataset_event.announce Workspace_dataset_event.Keeper_costs in
  Keeper_types_support.install_cost_row_written_observer (fun ~base_path:_ -> announce ());
  let kept_rows = Change_signal.create () in
  Dashboard_http_keeper_feeds.install_keeper_costs_kept_observer (fun ~base_path:read ->
    if String.equal read base_path then Change_signal.announce kept_rows);
  Server_window_edges.announce_leaving ~sw ~clock ~label:"Keeper cost window" ~kept_rows
    ~next_edge:(fun ~now ->
      Domain_pool_ref.submit_cpu_or_inline ~name:__FUNCTION__ (fun () ->
        Dashboard_http_keeper_feeds.keeper_costs_next_change ~base_path ~now))
    ~announce
;;
