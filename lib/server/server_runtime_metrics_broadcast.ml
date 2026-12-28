let install ~sw ~clock ~(config : Workspace.config) =
  let base_path = config.base_path in
  let announce () = Workspace_dataset_event.announce Workspace_dataset_event.Runtime_metrics in
  let own_masc_root = Common.masc_dir_from_base_path ~base_path in
  Cost_ledger_row_signal.install (fun ~masc_root ->
    if String.equal masc_root own_masc_root then announce ());
  let kept_rows = Change_signal.create () in
  Model_inference_metrics_kept.install_shared_observer
    (fun ~base_path:read ~window_minutes ->
      if window_minutes = Runtime_metrics_history.window_minutes && String.equal read base_path
      then Change_signal.announce kept_rows);
  Server_window_edges.announce_leaving ~sw ~clock ~label:"runtime metrics window" ~kept_rows
    ~next_edge:(fun ~now -> Runtime_metrics_history.next_change ~base_path ~after:now)
    ~announce
;;
