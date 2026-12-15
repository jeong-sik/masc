let append_with_coverage_gap
      ~config
      ~receipt
      ~keeper_name
      ~trace_id
      ~on_committed
      ~on_appended
  : (unit, string) result
  =
  try
    Keeper_execution_receipt.append_notifying_commit config receipt ~on_committed;
    (match on_appended () with
     | () -> ()
     | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
     | exception exn when Keeper_owner_signals.is_owner_cancel_reason exn -> raise exn
     | exception exn ->
       Log.Keeper.warn ~keeper_name "receipt committed but manifest callback failed: %s"
         (Printexc.to_string exn));
    Ok ()
  with
  | Eio.Cancel.Cancelled _ as e -> raise e
  | e when Keeper_owner_signals.is_owner_cancel_reason e -> raise e
  | exn ->
    let err_msg = Printexc.to_string exn in
    Otel_metric_store.inc_counter
      Keeper_metrics.(to_string DispatchEventFailures)
      ~labels:[ "keeper", keeper_name; "site", "receipt_append" ]
      ();
    Log.Keeper.warn ~keeper_name:keeper_name
      "execution_receipt append failed: %s"
      err_msg;
    (try
       let masc_root = Workspace.masc_dir config in
       Telemetry_coverage_gap.record
         ~masc_root
         ~source:
           (Telemetry_unified_source.source_to_string
              Telemetry_unified_source.Execution_receipt)
         ~producer:
           (Telemetry_unified_source_meta.source_producer
              Telemetry_unified_source.Execution_receipt)
         ~durable_store:
           (Filename.concat
              (Filename.concat
                 (Filename.concat masc_root Common.keepers_runtime_dirname)
                 keeper_name)
              Keeper_types_support.execution_receipts_dirname)
         ~dashboard_surface:
           (Telemetry_unified_source_meta.source_dashboard_surface
              Telemetry_unified_source.Execution_receipt)
         ~stale_reason:"execution_receipt_append_failed"
         ~keeper_name
         ~trace_id
         ~error:err_msg
         ()
     with
     | Eio.Cancel.Cancelled _ as e -> raise e
     | exn when Keeper_owner_signals.is_owner_cancel_reason exn -> raise exn
     | gap_exn ->
       Otel_metric_store.inc_counter
         Keeper_metrics.(to_string DispatchEventFailures)
         ~labels:[ "keeper", keeper_name; "site", "coverage_gap_append" ]
         ();
       Log.Keeper.warn ~keeper_name:keeper_name
         "execution_receipt coverage gap append failed: %s"
         (Printexc.to_string gap_exn));
    Error err_msg
;;
