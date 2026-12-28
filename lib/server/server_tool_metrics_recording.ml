let restore ~base_path =
  match
    Tool_metrics_persist.hydrate
      ~base_path
      ~retention_days:(Env_config_runtime_services.Maintenance.jsonl_retention_days ())
  with
  | Ok report ->
    Log.Metrics.info
      "tool_metrics_persist: hydrated %d record(s), pruned=%d record(s)"
      report.loaded_records
      report.pruned_records
  | Error error ->
    Log.Metrics.warn "tool_metrics_persist: startup hydration failed: %s" error
;;

(* The calls are recorded only after the restore, which would overwrite one that
   completed meanwhile. *)
let start ~base_path =
  Cancel_safe.observe
    ~on_exn:(fun exn ->
      Log.Metrics.warn
        "tool_metrics_persist: startup hydration crashed: %s"
        (Printexc.to_string exn))
    (fun () -> restore ~base_path);
  Tool_dispatch.register_dispatch_observer (fun outcome result ->
    match outcome, result with
    | Dispatch_outcome.Handled, Some r ->
      Tool_metrics.record r;
      Tool_metrics_persist.enqueue
        ~base_path
        ?caller:(Dispatch_caller.current_keeper ())
        r
    | (Dispatch_outcome.Handled, None) | (Dispatch_outcome.No_handler, _) -> ())
;;
