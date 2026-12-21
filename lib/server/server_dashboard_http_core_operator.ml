(** Shared Operator read diagnostics and failure-only retry cadence. *)

let operator_refresh_interval_s () =
  Env_config_runtime_services.Operator.refresh_interval_sec ()
;;

let operator_snapshot_extra () =
  [ "readonly_pool", Workspace_utils.domain_local_pg_backend_diagnostics_json () ]
;;
