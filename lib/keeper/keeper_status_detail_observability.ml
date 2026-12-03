(** Model observability helpers for keeper status detail. *)

let nonempty_trimmed raw =
  let trimmed = String.trim raw in
  if trimmed = "" then None else Some trimmed

type runtime_sample =
  { runtime_id : string option
  ; turn_id : int option
  ; observed_at : string option
  ; attempts_observed : int option
  }

let runtime_sample_of_row ~base_dir:_ = function
  | Dated_jsonl.Malformed_json { path; detail; _ } ->
      Safe_ops.report_persistence_read_drop_counted
        ~surface:"keeper_metrics_latest" ~reason:Read_drop_reason.Json_syntax_error ~path ~detail;
      None
  | Dated_jsonl.Parsed row ->
      (match Keeper_metrics_record.kind_of_json row, Json_util.assoc_object_opt "runtime" row with
       | Some Keeper_metrics_record.Turn, Some runtime ->
           let attempts_observed =
             match Json_util.assoc_member_opt "attempt_details_available" runtime,
                   Json_util.assoc_member_opt "attempts" runtime with
             | Some (`Bool true), Some (`List attempts)
             | None, Some (`List (_ :: _ as attempts)) -> Some (List.length attempts)
             | _ -> None
           in
           Some
             { runtime_id = Json_util.assoc_string_opt "runtime_id" runtime
             ; turn_id = Json_util.assoc_int_opt "keeper_turn_id" row
             ; observed_at = Json_util.assoc_string_opt "ts" row
             ; attempts_observed
             }
       | Some Keeper_metrics_record.Turn, None
       | Some Keeper_metrics_record.Heartbeat, _ | None, _ -> None)

let newest_runtime_sample =
  Dated_jsonl.newest_selected ~name:"keeper_turn_runtime_observation" ~select:runtime_sample_of_row

let latest_runtime_sample ~metrics_store =
  match Dated_jsonl.read_fact metrics_store newest_runtime_sample with
  | Fact_cell.Held sample | Fact_cell.Read_and_kept sample | Fact_cell.Read_not_kept sample -> Ok sample
  | Fact_cell.Read_failed error -> Error error

let first_some candidates =
  List.find_map Fun.id candidates

let selected_model_of_runtime_trust runtime_trust =
  let top_level =
    first_some
      [ (Json_util.assoc_string_opt "active_model" runtime_trust
         |> Option.map (fun model -> model, "runtime_trust.active_model"))
      ]
  in
  match top_level with
  | Some _ as value -> value
  | None ->
      Option.bind
        (Json_util.assoc_member_opt "execution" runtime_trust)
        (fun execution ->
           Json_util.assoc_string_opt "provider_selected_model" execution
           |> Option.map (fun model ->
             model, "runtime_trust.execution.provider_selected_model"))

let lightweight_runtime_contract_json ~runtime_blocker_class ~selected_model
    ~runtime_verified =
  let source =
    match selected_model with
    | Some (_, source) -> source
    | None -> "none"
  in
  let proof_note =
    match runtime_verified, selected_model with
    | true, Some _ ->
        "The recorded turn matches the configured runtime. The selected model label is \
         AGENT_CORE-owned."
    | false, Some _ ->
        "Selected model label is available, but no scoped runtime observation \
         verified it. Concrete provider identity remains AGENT_CORE-owned."
    | true, None ->
        "The recorded turn matches the configured runtime. Provider/model identity is owned \
         by AGENT_CORE."
    | false, None ->
        "Provider/model identity is owned by AGENT_CORE. MASC status exposes only \
         runtime signals."
  in
  `Assoc
    [ "source", `String source
    ; "verified", `Bool runtime_verified
    ; "provider_reachable", `Null
    ; "actual_model_id", `Null
    ; "actual_slots", `Null
    ; "actual_ctx", `Null
    ; "chat_completion_compatible", `Null
    ; "runtime_blocker", Json_util.string_opt_to_json runtime_blocker_class
    ; "note", `String proof_note
    ]

type runtime_observation_scope =
  | Runtime_observation_absent
  | Runtime_observation_matched of runtime_sample
  | Runtime_observation_missing_runtime_id
  | Runtime_observation_mismatched
  | Runtime_observation_unreadable of Dated_jsonl.read_error

let runtime_observation_scope_to_string = function
  | Runtime_observation_absent -> "absent"
  | Runtime_observation_matched _ -> "matched"
  | Runtime_observation_missing_runtime_id -> "missing_runtime_id"
  | Runtime_observation_mismatched -> "mismatched_runtime_id"
  | Runtime_observation_unreadable _ -> "unreadable"

let latest_runtime_for_current_config ~current_runtime_id = function
  | Error error -> Runtime_observation_unreadable error
  | Ok None -> Runtime_observation_absent
  | Ok (Some { runtime_id = None; _ }) -> Runtime_observation_missing_runtime_id
  | Ok (Some ({ runtime_id = Some id; _ } as sample)) ->
      if String.equal id current_runtime_id then Runtime_observation_matched sample
      else Runtime_observation_mismatched

let attempt_summary_json ~selected_model scope =
  let attempts, summary =
    match scope with
    | Runtime_observation_matched sample ->
        let summary =
          match sample.attempts_observed, selected_model with
          | Some count, Some (_, source) ->
              Printf.sprintf "%d attempt(s); selected model observed from %s." count source
          | Some count, None -> Printf.sprintf "%d attempt(s) recorded." count
          | None, _ -> "The turn metrics do not report attempt details."
        in
        sample.attempts_observed, summary
    | Runtime_observation_unreadable _ -> None, "The runtime metrics could not be read."
    | Runtime_observation_absent | Runtime_observation_missing_runtime_id | Runtime_observation_mismatched ->
        let summary = match selected_model with
          | Some (_, source) -> Printf.sprintf "Runtime selected model observed from %s." source
          | None -> "No runtime observation for the current Keeper configuration."
        in
        None, summary
  in
  `Assoc ["summary", `String summary; "attempts_observed", Json_util.int_opt_to_json attempts]

let model_observability_json ~current_runtime_id ~runtime_blocker_class
    ~runtime_trust reading =
  let scope = latest_runtime_for_current_config ~current_runtime_id reading in
  let sample, read_error = match scope with
    | Runtime_observation_matched sample -> Some sample, None
    | Runtime_observation_unreadable error -> None, Some (Dated_jsonl.read_error_to_string error)
    | Runtime_observation_absent | Runtime_observation_missing_runtime_id | Runtime_observation_mismatched ->
        None, None
  in
  let selected_model = selected_model_of_runtime_trust runtime_trust in
  let runtime_verified = Option.is_some sample in
  let runtime_blocker_class =
    Option.map Keeper_status_bridge.runtime_blocker_class_to_string
      runtime_blocker_class
  in
  let runtime_id =
    Option.value ~default:"" (nonempty_trimmed current_runtime_id)
  in
  `Assoc
    [ ( "runtime_id"
      , if runtime_id = "" then `Null else `String runtime_id )
    ; ( "recent_turn_observation"
      , `Bool runtime_verified )
    ; ( "runtime_observation_scope"
      , `String (runtime_observation_scope_to_string scope) )
    ; "runtime_observation_turn_id", Json_util.int_opt_to_json (Option.bind sample (fun row -> row.turn_id))
    ; "runtime_observation_at", Json_util.string_opt_to_json (Option.bind sample (fun row -> row.observed_at))
    ; "runtime_observation_error", Json_util.string_opt_to_json read_error
    ; ( "selected_model"
      , Json_util.string_opt_to_json (Option.map fst selected_model) )
    ; "attempt_summary", attempt_summary_json ~selected_model scope
    ; ( "runtime_contract"
      , lightweight_runtime_contract_json ~runtime_blocker_class ~selected_model
          ~runtime_verified )
    ]
