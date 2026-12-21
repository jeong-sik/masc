let pool_reset = Runtime_provider_usage_limits.pool_reset

let reset_in ~now ~usage candidate =
  match Runtime_candidate_backpressure.antigravity_pool candidate with
  | None -> None
  | Some pool -> pool_reset ~now ~usage pool
;;

let reset_at ~now ~scope candidate =
  match Runtime_candidate_backpressure.antigravity_pool candidate with
  | None -> None
  | Some pool -> pool_reset ~now ~usage:(Runtime_provider_usage_window.state ~scope) pool
;;

let check_quota ~now (runtime : Runtime_instance.t) =
  let scope = Runtime_instance.quota_scope_of_runtime runtime in
  match reset_at ~now ~scope runtime.candidate_backpressure with
  | None -> Ok ()
  | Some release_at ->
    Error
      (Keeper_internal_error.core_error_of_masc_internal_error
         (Provider_paths_waiting { runtime_id = runtime.id; release_at }))
;;
