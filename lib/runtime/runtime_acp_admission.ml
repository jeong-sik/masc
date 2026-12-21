module Pool = Runtime_schema.Antigravity_pool
module Usage = Runtime_provider_usage_window

(* /usage carries protocol bucket IDs. The displayed name and position
   of a group can change between two readings. *)
let bucket_pool (row : Usage.recorded) : Pool.t option =
  if row.source <> Usage.Antigravity_usage_read || Option.is_none row.window.model_group
  then None
  else
    let decode kind (pool : Pool.t) = if row.window.kind = kind then Some pool else None in
    match row.window.limit_id with
    | Some "3p-weekly" -> decode Usage.Seven_day Third_party
    | Some "3p-5h" -> decode Usage.Five_hour Third_party
    | Some "gemini-weekly" -> decode Usage.Seven_day Gemini
    | Some "gemini-5h" -> decode Usage.Five_hour Gemini
    | Some _ | None -> None
;;

let check_pool ~now ~scope ~runtime_id pool =
  let applies row = bucket_pool row = Some pool in
  match Runtime_provider_usage_limits.latest_spent_reset ~now ~applies (Usage.state ~scope) with
  | None -> Ok ()
  | Some release_at ->
    Error
      (Keeper_internal_error.core_error_of_masc_internal_error
         (Provider_paths_waiting { runtime_id; release_at }))
;;

let check_quota ~now (runtime : Runtime_instance.t) =
  match runtime.execution with
  | Acp config ->
    (match config.driver, config.oauth_source with
     | Antigravity, Some _ ->
       (match config.model, runtime.binding.antigravity_quota_pool with
        | Keep_cli_default, _ | Explicit_model _, None -> Ok ()
        | Explicit_model _, Some pool ->
          check_pool ~now ~scope:(Runtime_instance.quota_scope_of_runtime runtime)
            ~runtime_id:runtime.id pool)
     | Antigravity, None
     | (Kimi_code | Mistral_vibe | Muse_code | Grok_build), _ -> Ok ())
  | Codex_app_server _ | Claude_code _ | Agent_core _ -> Ok ()
;;
