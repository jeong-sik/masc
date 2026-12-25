let rollover_subdir = "acp-rollover"

let valid_rollover_keeper_id keeper_id =
  keeper_id <> ""
  && keeper_id <> "."
  && keeper_id <> ".."
  && not (String.contains keeper_id '/')
  && not (String.contains keeper_id '\\')
;;

(* Both values are counted or declared, never estimated: the window the agent
   reports ([usage_update.size]) and the operator's declared limit. The
   smaller one is where this session ends. *)
let effective_context_limit_tokens ~context_size ~(input_limit : Llm_provider.Input_budget.t) =
  let limit = Llm_provider.Input_budget.to_int input_limit in
  match context_size with
  | Some size when size > 0 -> min size limit
  | Some _ | None -> limit
;;

(* A session that has used [threshold] of its window by the agent's
   own count ends after this turn, and the next turn opens a fresh one. *)
type rollover =
  { used_tokens : int
  ; limit_tokens : int
  }

let rollover_of_usage ~context_used ~context_size ~input_limit ~threshold =
  let threshold =
    match threshold with
    | Some threshold -> threshold
    | None -> Env_config_runtime.Official_clients.context_rollover_threshold ()
  in
  let limit_tokens = effective_context_limit_tokens ~context_size ~input_limit in
  match context_used with
  | Some used_tokens
    when used_tokens > 0
         && Float.of_int used_tokens /. Float.of_int limit_tokens >= threshold ->
    Some { used_tokens; limit_tokens }
  | Some _ | None -> None
;;

(* Kimi Code answers [session/prompt] before it sends the turn's
   [usage_update], so a turn can settle without a count and arm no rollover.
   Before the next turn resumes that session, its newest count decides what
   the settlement would have. A Gate continuation stays on its settled
   session. *)
let rollover_before_resume ~is_gate_continuation ~threshold ~input_limit latest =
  match latest with
  | Some { Runtime_acp_connection.held_tokens; window_tokens } when not is_gate_continuation ->
    rollover_of_usage
      ~threshold
      ~context_used:(Some held_tokens)
      ~context_size:window_tokens
      ~input_limit
  | Some _ | None -> None
;;

let rollover_dir_for_base_path ~base_path =
  Filename.concat
    (Filename.concat
       (Common.masc_dir_from_base_path ~base_path)
       Config_dir_resolver.runtime_dirname)
    rollover_subdir
;;

let rollover_marker_path ~base_path ~keeper_id =
  Filename.concat (rollover_dir_for_base_path ~base_path) (keeper_id ^ ".json")
;;

let record_rollover_marker ~base_path ~keeper_id ~runtime_id ~session_id =
  if valid_rollover_keeper_id keeper_id
  then (
    let dir = rollover_dir_for_base_path ~base_path in
    let path = rollover_marker_path ~base_path ~keeper_id in
    let payload =
      `Assoc [ "runtime_id", `String runtime_id; "session_id", `String session_id ]
      |> Yojson.Safe.to_string
    in
    try
      Fs_compat.mkdir_p dir;
      match Fs_compat.save_file_atomic path payload with
      | Ok () -> ()
      | Error msg ->
        Log.Keeper.warn "record_rollover_marker failed keeper=%s path=%s: %s"
          keeper_id path msg
    with
    | Sys_error msg ->
      Log.Keeper.warn "record_rollover_marker failed keeper=%s path=%s: %s"
        keeper_id path msg
    | Unix.Unix_error (err, fn, _) ->
      Log.Keeper.warn "record_rollover_marker failed keeper=%s path=%s (%s): %s"
        keeper_id path fn (Unix.error_message err))
;;

let rollover_marker_matches ~base_path ~keeper_id ~runtime_id ~session_id =
  if not (valid_rollover_keeper_id keeper_id)
  then false
  else (
    let path = rollover_marker_path ~base_path ~keeper_id in
    if not (Sys.file_exists path)
    then false
    else (
      match Fs_compat.load_file path with
      | raw ->
        (match Yojson.Safe.from_string raw with
         | `Assoc fields ->
           (match List.assoc_opt "runtime_id" fields, List.assoc_opt "session_id" fields with
            | Some (`String rt), Some (`String sid) ->
              String.equal rt runtime_id && String.equal sid session_id
            | _ -> false)
         | _ -> false
         | exception (Yojson.Json_error _ | Failure _) -> false)
      | exception (Sys_error _ | Unix.Unix_error _) -> false))
;;

let clear_rollover_marker ~base_path ~keeper_id =
  if valid_rollover_keeper_id keeper_id
  then (
    let path = rollover_marker_path ~base_path ~keeper_id in
    try if Sys.file_exists path then Unix.unlink path with
    | Sys_error _ | Unix.Unix_error _ -> ())
;;

let prefer_handoff_for_start ~planned_fresh_rollover ~force_fresh_retry =
  planned_fresh_rollover || force_fresh_retry
;;
