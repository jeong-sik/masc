module Laws = Reasoning_replay_laws
module RD = Llm_provider.Reasoning_dialect
module Decision = Llm_provider.Reasoning_replay_decision
module Projection = Llm_provider.Reasoning_history_projection
module LT = Llm_provider.Types
module Scan = Server_dashboard_http_keeper_runtime_manifest_scan

type status =
  | Admitted
  | Admitted_with_exclusions
  | Refused
  | Not_applicable
  | Unavailable

type unavailable_reason =
  | Official_client_owned
  | Trace_not_owned
  | Runtime_unresolved
  | Runtime_not_found
  | Invalid_reasoning_target
  | Checkpoint_absent
  | Checkpoint_unreadable
  | Checkpoint_turn_mismatch

type refusal_kind =
  | Invalid_control_lowering
  | Invalid_reasoning_source
  | Reasoning_source_on_non_assistant
  | Invalid_response_replay
  | Unbound_reasoning_artifact
  | Incompatible_reasoning_artifact
  | Required_reasoning_unreadable
  | Invalid_reasoning_artifact_role
  | Unsupported_reasoning_block

type evaluation_scope =
  | Checkpoint_recomputed

type tools_present_source =
  | Checkpoint_tools

type message_verdict =
  { message_index : int
  ; position : Laws.position
  ; has_tool_call : bool
  ; admission : LT.Reasoning_source.t Laws.admission
  ; projection : LT.Reasoning_source.t Laws.projection
  ; admitted : bool
  }

type counts =
  { admit_compatible : int
  ; admit_excluded : int
  ; refuse_unbound : int
  ; refuse_invalid_source : int
  ; refuse_incompatible : int
  ; refuse_required : int
  ; replay_reasoning : int
  ; strip_opaque_text : int
  ; drop_by_policy : int
  ; drop_incompatible : int
  ; drop_missing_source : int
  ; drop_invalid_source : int
  }

type verdict =
  { status : status
  ; reason : unavailable_reason option
  ; refusal_kind : refusal_kind option
  ; evaluation_scope : evaluation_scope
  ; tools_present_source : tools_present_source option
  ; caller_excluded : bool
  ; runtime_id : string option
  ; policy : Laws.replay_policy option
  ; effective_policy : Laws.replay_policy option
  ; obligation : Laws.replay_obligation option
  ; source_change_policy : Laws.source_change_policy option
  ; boundary : Laws.boundary option
  ; admitted : bool option
  ; reasoning_message_count : int
  ; counts : counts
  ; message_verdicts : message_verdict list
  }

let empty_counts =
  { admit_compatible = 0
  ; admit_excluded = 0
  ; refuse_unbound = 0
  ; refuse_invalid_source = 0
  ; refuse_incompatible = 0
  ; refuse_required = 0
  ; replay_reasoning = 0
  ; strip_opaque_text = 0
  ; drop_by_policy = 0
  ; drop_incompatible = 0
  ; drop_missing_source = 0
  ; drop_invalid_source = 0
  }

let status_to_string = function
  | Admitted -> "admitted"
  | Admitted_with_exclusions -> "admitted_with_exclusions"
  | Refused -> "refused"
  | Not_applicable -> "not_applicable"
  | Unavailable -> "unavailable"

let unavailable_reason_to_string = function
  | Official_client_owned -> "official_client_owned"
  | Trace_not_owned -> "trace_not_owned"
  | Runtime_unresolved -> "runtime_unresolved"
  | Runtime_not_found -> "runtime_not_found"
  | Invalid_reasoning_target -> "invalid_reasoning_target"
  | Checkpoint_absent -> "checkpoint_absent"
  | Checkpoint_unreadable -> "checkpoint_unreadable"
  | Checkpoint_turn_mismatch -> "checkpoint_turn_mismatch"

let refusal_kind_to_string = function
  | Invalid_control_lowering -> "invalid_control_lowering"
  | Invalid_reasoning_source -> "invalid_reasoning_source"
  | Reasoning_source_on_non_assistant -> "reasoning_source_on_non_assistant"
  | Invalid_response_replay -> "invalid_response_replay"
  | Unbound_reasoning_artifact -> "unbound_reasoning_artifact"
  | Incompatible_reasoning_artifact -> "incompatible_reasoning_artifact"
  | Required_reasoning_unreadable -> "required_reasoning_unreadable"
  | Invalid_reasoning_artifact_role -> "invalid_reasoning_artifact_role"
  | Unsupported_reasoning_block -> "unsupported_reasoning_block"

let evaluation_scope_to_string = function
  | Checkpoint_recomputed -> "checkpoint_recomputed"

let tools_present_source_to_string = function
  | Checkpoint_tools -> "checkpoint_tools"

let policy_to_string = function
  | Laws.No_replay -> "no_replay"
  | Laws.All_assistant_messages -> "all_assistant_messages"
  | Laws.Tool_call_assistant_messages_all_history ->
    "tool_call_assistant_messages_all_history"
  | Laws.Tool_call_assistant_messages_latest_user_turn ->
    "tool_call_assistant_messages_latest_user_turn"
  | Laws.Provider_opaque_state -> "provider_opaque_state"

let obligation_to_string = function
  | Laws.Every_selected_message -> "every_selected_message"
  | Laws.Open_exchange_messages -> "open_exchange_messages"

let position_to_string = function
  | Laws.Closed_prior -> "closed_prior"
  | Laws.Open_exchange -> "open_exchange"
  | Laws.Unbounded -> "unbounded"

let boundary_to_string = function
  | Laws.Checkpoint_restore -> "checkpoint_restore"
  | Laws.Provider_dispatch -> "provider_dispatch"

let source_change_policy_to_string = function
  | Laws.Reject_incompatible -> "reject_incompatible"
  | Laws.Exclude_unselected -> "exclude_unselected"

let admission_to_string = function
  | Laws.Admit_compatible -> "admit_compatible"
  | Laws.Admit_excluded _ -> "admit_excluded"
  | Laws.Refuse_unbound -> "refuse_unbound"
  | Laws.Refuse_invalid_source -> "refuse_invalid_source"
  | Laws.Refuse_incompatible _ -> "refuse_incompatible"
  | Laws.Refuse_required _ -> "refuse_required"

let projection_to_string = function
  | Laws.Replay_reasoning -> "replay_reasoning"
  | Laws.Strip_opaque_text -> "strip_opaque_text"
  | Laws.Drop_by_policy -> "drop_by_policy"
  | Laws.Drop_incompatible _ -> "drop_incompatible"
  | Laws.Drop_missing_source -> "drop_missing_source"
  | Laws.Drop_invalid_source -> "drop_invalid_source"

let make_fallback ~status ?runtime_id ?policy ?obligation ?source_change_policy
    ?boundary reason =
  { status
  ; reason = Some reason
  ; refusal_kind = None
  ; evaluation_scope = Checkpoint_recomputed
  ; tools_present_source = None
  ; caller_excluded = false
  ; runtime_id
  ; policy
  ; effective_policy = None
  ; obligation
  ; source_change_policy
  ; boundary
  ; admitted = None
  ; reasoning_message_count = 0
  ; counts = empty_counts
  ; message_verdicts = []
  }

let count_message (acc : counts) (mv : message_verdict) : counts =
  let acc =
    match mv.admission with
    | Laws.Admit_compatible -> { acc with admit_compatible = acc.admit_compatible + 1 }
    | Laws.Admit_excluded _ -> { acc with admit_excluded = acc.admit_excluded + 1 }
    | Laws.Refuse_unbound -> { acc with refuse_unbound = acc.refuse_unbound + 1 }
    | Laws.Refuse_invalid_source ->
      { acc with refuse_invalid_source = acc.refuse_invalid_source + 1 }
    | Laws.Refuse_incompatible _ ->
      { acc with refuse_incompatible = acc.refuse_incompatible + 1 }
    | Laws.Refuse_required _ -> { acc with refuse_required = acc.refuse_required + 1 }
  in
  match mv.projection with
  | Laws.Replay_reasoning -> { acc with replay_reasoning = acc.replay_reasoning + 1 }
  | Laws.Strip_opaque_text -> { acc with strip_opaque_text = acc.strip_opaque_text + 1 }
  | Laws.Drop_by_policy -> { acc with drop_by_policy = acc.drop_by_policy + 1 }
  | Laws.Drop_incompatible _ ->
    { acc with drop_incompatible = acc.drop_incompatible + 1 }
  | Laws.Drop_missing_source ->
    { acc with drop_missing_source = acc.drop_missing_source + 1 }
  | Laws.Drop_invalid_source ->
    { acc with drop_invalid_source = acc.drop_invalid_source + 1 }

let content_has_reasoning_artifact (content : 'source LT.content_block_with list) =
  List.exists
    (function
      | LT.Thinking _ | LT.ReasoningDetails _ | LT.RedactedThinking _ -> true
      | LT.Text _
      | LT.ToolUse _
      | LT.ToolReference _
      | LT.ToolResult _
      | LT.Image _
      | LT.Document _
      | LT.Audio _ -> false)
    content

let message_has_reasoning_carrier (message : Agent_core.Types.message) =
  if content_has_reasoning_artifact message.content then true
  else
    match LT.Message_replay.check message with
    | Ok replay -> Option.is_some replay.inline
    | Error _ -> false

let projection_source_change_policy = function
  | Laws.Reject_incompatible -> Projection.Reject_incompatible
  | Laws.Exclude_unselected -> Projection.Exclude_unselected

let projection_boundary ~tools_present = function
  | Laws.Checkpoint_restore -> Projection.Checkpoint_restore
  | Laws.Provider_dispatch -> Projection.Provider_dispatch { tools_present }

let evaluate_message_verdicts
    ~caller_excluded
    ~source_change_policy
    ~boundary
    ~obligation
    ~(capability : RD.replay_capability)
    (messages : Agent_core.Types.message list) =
  let effective_policy = Decision.policy capability.contract.replay_policy in
  let indexed_rev =
    List.fold_left
      (fun (idx, acc) msg -> (idx + 1, (idx, msg) :: acc))
      (0, [])
      messages
    |> snd
  in
  let latest_user_message_index =
    Laws.newest_caller
      (fun (idx, msg) ->
        if Llm_provider.Message_origin_lowering.is_caller_query msg
        then Some idx
        else None)
      indexed_rev
  in
  let message_verdicts =
    List.rev indexed_rev
    |> List.filter_map (fun (message_index, (message : Agent_core.Types.message)) ->
         match message.role with
         | LT.System | LT.User | LT.Tool -> None
         | LT.Assistant ->
           if not (message_has_reasoning_carrier message)
           then None
           else
             let position =
               Decision.position ~message_index ~latest_user_message_index
             in
             let has_tool_call = Projection.content_has_tool_use message.content in
             let stored =
               Decision.stored_source
                 ~rotation_policy:capability.rotation
                 ~target:capability.target
                 (LT.Reasoning_source.classify message.metadata)
             in
             let admission =
               if caller_excluded then Laws.Admit_compatible
               else
                 Laws.check_continuity
                   source_change_policy
                   boundary
                   obligation
                   effective_policy
                   has_tool_call
                   position
                   stored
             in
             let projection =
               Laws.project_reasoning effective_policy has_tool_call position stored
             in
             let admitted = Laws.admitted admission in
             Some
               { message_index
               ; position
               ; has_tool_call
               ; admission
               ; projection
               ; admitted
               })
  in
  let counts = List.fold_left count_message empty_counts message_verdicts in
  effective_policy, counts, message_verdicts

let refusal_kind_of_error = function
  | Projection.Invalid_control_lowering _ -> Some Invalid_control_lowering
  | Projection.Invalid_reasoning_target _ -> None
  | Projection.Invalid_reasoning_source _ -> Some Invalid_reasoning_source
  | Projection.Reasoning_source_on_non_assistant _ ->
    Some Reasoning_source_on_non_assistant
  | Projection.Invalid_response_replay _ -> Some Invalid_response_replay
  | Projection.Unbound_reasoning_artifact _ -> Some Unbound_reasoning_artifact
  | Projection.Incompatible_reasoning_artifact _ ->
    Some Incompatible_reasoning_artifact
  | Projection.Required_reasoning_unreadable _ ->
    Some Required_reasoning_unreadable
  | Projection.Invalid_reasoning_artifact_role _ ->
    Some Invalid_reasoning_artifact_role
  | Projection.Unsupported_reasoning_block _ -> Some Unsupported_reasoning_block

let evaluate_messages
    ?(source_change_policy = Laws.Exclude_unselected)
    ?(boundary = Laws.Provider_dispatch)
    ?(tools_present = false)
    ~runtime_id
    ~(provider_config : Llm_provider.Provider_config.t)
    (messages : Agent_core.Types.message list) =
  let dialect = RD.for_provider_config provider_config in
  let declared_policy = Decision.policy dialect.replay_policy in
  let obligation = Decision.obligation (RD.replay_obligation dialect) in
  let continuity_result =
    Projection.validate_replay_continuity_for_provider_config
      ~source_change_policy:(projection_source_change_policy source_change_policy)
      ~boundary:(projection_boundary ~tools_present boundary)
      provider_config
      messages
  in
  match continuity_result with
  | Ok { capability; disposition } ->
    let caller_excluded, status =
      match disposition with
      | Projection.Caller_excluded_reasoning -> true, Admitted
      | Projection.Preserve_reasoning -> false, Admitted
      | Projection.Source_change_admitted [] -> false, Admitted
      | Projection.Source_change_admitted (_ :: _) -> false, Admitted_with_exclusions
    in
    let effective_policy, counts, message_verdicts =
      evaluate_message_verdicts
        ~caller_excluded
        ~source_change_policy
        ~boundary
        ~obligation
        ~capability
        messages
    in
    { status
    ; reason = None
    ; refusal_kind = None
    ; evaluation_scope = Checkpoint_recomputed
    ; tools_present_source = Some Checkpoint_tools
    ; caller_excluded
    ; runtime_id = Some runtime_id
    ; policy = Some declared_policy
    ; effective_policy = Some effective_policy
    ; obligation = Some obligation
    ; source_change_policy = Some source_change_policy
    ; boundary = Some boundary
    ; admitted = Some true
    ; reasoning_message_count = List.length message_verdicts
    ; counts
    ; message_verdicts
    }
  | Error err ->
    (match refusal_kind_of_error err with
     | None ->
       make_fallback
         ~status:Unavailable
         ~runtime_id
         ~policy:declared_policy
         ~obligation
         ~source_change_policy
         ~boundary
         Invalid_reasoning_target
     | Some refusal_kind ->
       let effective_policy, counts, message_verdicts =
         match RD.replay_capability_for_provider_config ~tools_present provider_config with
         | Ok capability ->
           let effective_policy, counts, message_verdicts =
             evaluate_message_verdicts
               ~caller_excluded:false
               ~source_change_policy
               ~boundary
               ~obligation
               ~capability
               messages
           in
           Some effective_policy, counts, message_verdicts
         | Error _ -> None, empty_counts, []
       in
       { status = Refused
       ; reason = None
       ; refusal_kind = Some refusal_kind
       ; evaluation_scope = Checkpoint_recomputed
       ; tools_present_source = Some Checkpoint_tools
       ; caller_excluded = false
       ; runtime_id = Some runtime_id
       ; policy = Some declared_policy
       ; effective_policy
       ; obligation = Some obligation
       ; source_change_policy = Some source_change_policy
       ; boundary = Some boundary
       ; admitted = Some false
       ; reasoning_message_count = List.length message_verdicts
       ; counts
       ; message_verdicts
       })

let resolve_runtime_id ~keeper_name (scan : Scan.runtime_manifest_scan) =
  match List.find_map Fun.id scan.terminal_runtime_ids with
  | Some _ as id -> id
  | None ->
    let from_rows =
      Scan.queue_to_list scan.returned_rows
      |> List.rev
      |> List.find_map (fun (row : Keeper_runtime_manifest.t) -> row.runtime_id)
    in
    (match from_rows with
     | Some _ as id -> id
     | None -> Runtime.runtime_id_for_keeper keeper_name)

let max_int_in = function
  | [] -> None
  | first :: rest -> Some (List.fold_left max first rest)

let trace_ownership ~config ~keeper_name ~trace_id ?full_scan
    ~(scan : Scan.runtime_manifest_scan) () =
  match Keeper_id.Trace_id.of_string trace_id with
  | Error _ -> Error ()
  | Ok _ ->
    let meta_opt =
      match Keeper_meta_store.read_meta_resolved config keeper_name with
      | Ok (Some (_, meta)) -> Some meta
      | Ok None | Error _ -> None
    in
    let active_trace_matches =
      match meta_opt with
      | Some meta ->
        String.equal (Keeper_id.Trace_id.to_string meta.runtime.trace_id) trace_id
      | None -> false
    in
    let scan_has_rows =
      scan.total_rows > 0
      ||
      match full_scan with
      | Some (full : Scan.runtime_manifest_scan) -> full.total_rows > 0
      | None -> false
    in
    if active_trace_matches || scan_has_rows
    then Ok (meta_opt, active_trace_matches)
    else Error ()

let checkpoint_matches_selected_turn
    ~runtime_id
    ?turn_id
    ?selected_turn_id
    ?unfiltered_latest_turn_id
    ~active_trace_matches
    ~(meta_opt : Keeper_meta_contract.keeper_meta option)
    ~(scan : Scan.runtime_manifest_scan)
    ~checkpoint_turn_count
    ~checkpoint_agent_name
    () =
  let effective_turn =
    match turn_id with
    | Some _ as explicit -> explicit
    | None -> selected_turn_id
  in
  let has_observed_rows =
    scan.total_rows > 0
    &&
    match turn_id with
    | None -> true
    | Some requested -> List.exists (Int.equal requested) scan.keeper_turn_ids
  in
  let agent_core_turn_matches =
    checkpoint_turn_count > 0
    &&
    match scan.max_agent_core_turn_count with
    | Some selected_tc ->
      selected_tc > 0 && Int.equal checkpoint_turn_count selected_tc
    | None -> false
  in
  let latest_turn_matches =
    match effective_turn with
    | None -> false
    | Some sel ->
      (match meta_opt with
       | Some meta when active_trace_matches ->
         let meta_matches =
           meta.runtime.last_turn_id > 0
           && Int.equal sel meta.runtime.last_turn_id
         in
         let unfiltered_consistent =
           match unfiltered_latest_turn_id with
           | Some max_turn -> max_turn > 0 && Int.equal sel max_turn
           | None -> true
         in
         meta_matches && unfiltered_consistent
       | Some _ | None ->
         (match unfiltered_latest_turn_id with
          | Some max_turn -> max_turn > 0 && Int.equal sel max_turn
          | None -> false))
  in
  let runtime_matches =
    String.equal checkpoint_agent_name ("agent_core-" ^ runtime_id)
  in
  has_observed_rows
  && agent_core_turn_matches
  && latest_turn_matches
  && runtime_matches

let resolve_unfiltered_latest_turn_id ~config ~keeper_name ~trace_id
    ?turn_id ?full_scan ~active_trace_matches () =
  match turn_id with
  | None ->
    Option.bind full_scan (fun (full : Scan.runtime_manifest_scan) ->
      max_int_in full.keeper_turn_ids)
  | Some _ ->
    (* When [turn_id] is specified, [full_scan] is already filtered to that
       single turn and cannot prove trace-wide recency. Active traces verify
       against [meta.runtime.last_turn_id]; archived traces read the newest
       unfiltered manifest row directly. *)
    if active_trace_matches then None
    else
      let unfiltered =
        Scan.read_runtime_manifest_scan
          ~config ~keeper_name ~trace_id ~limit:1 ()
      in
      (match unfiltered.window with
       | Ok _ -> max_int_in unfiltered.keeper_turn_ids
       | Error _ -> None)

let read ~config ~keeper_name ~trace_id ?turn_id ?selected_turn_id ?full_scan
    ~(scan : Scan.runtime_manifest_scan) () =
  match trace_ownership ~config ~keeper_name ~trace_id ?full_scan ~scan () with
  | Error () -> make_fallback ~status:Unavailable Trace_not_owned
  | Ok (meta_opt, active_trace_matches) ->
    let explicit_turn_missing_row =
      match turn_id with
      | Some requested ->
        scan.total_rows = 0
        || not (List.exists (Int.equal requested) scan.keeper_turn_ids)
      | None -> false
    in
    if explicit_turn_missing_row then
      make_fallback ~status:Unavailable Checkpoint_turn_mismatch
    else
      (match resolve_runtime_id ~keeper_name scan with
       | None -> make_fallback ~status:Unavailable Runtime_unresolved
       | Some runtime_id ->
         (match Runtime.get_runtime_by_id runtime_id with
          | None -> make_fallback ~status:Unavailable ~runtime_id Runtime_not_found
          | Some (runtime : Runtime_instance.t) ->
            (match runtime.execution with
             | Runtime_execution.Codex_app_server _
             | Runtime_execution.Claude_code _
             | Runtime_execution.Acp _ ->
               make_fallback ~status:Not_applicable ~runtime_id Official_client_owned
             | Runtime_execution.Agent_core sealed ->
               let thinking_seed = Runtime_thinking_seed.of_model runtime.model in
               let provider_config =
                 Runtime_thinking_seed.apply
                   thinking_seed
                   (Runtime_account_access.api_declaration sealed)
               in
               let dialect = RD.for_provider_config provider_config in
               let declared_policy = Decision.policy dialect.replay_policy in
               let obligation = Decision.obligation (RD.replay_obligation dialect) in
               let source_change_policy = Laws.Exclude_unselected in
               let boundary = Laws.Provider_dispatch in
               let session_dir = Keeper_types_support.keeper_session_dir config trace_id in
               (match
                  Keeper_checkpoint_store.load_agent_core ~session_dir ~session_id:trace_id
                with
                | Ok checkpoint ->
                  let unfiltered_latest_turn_id =
                    resolve_unfiltered_latest_turn_id
                      ~config
                      ~keeper_name
                      ~trace_id
                      ?turn_id
                      ?full_scan
                      ~active_trace_matches
                      ()
                  in
                  if not
                       (checkpoint_matches_selected_turn
                          ~runtime_id
                          ?turn_id
                          ?selected_turn_id
                          ?unfiltered_latest_turn_id
                          ~active_trace_matches
                          ~meta_opt
                          ~scan
                          ~checkpoint_turn_count:checkpoint.turn_count
                          ~checkpoint_agent_name:checkpoint.agent_name
                          ())
                  then
                    make_fallback
                      ~status:Unavailable
                      ~runtime_id
                      ~policy:declared_policy
                      ~obligation
                      ~source_change_policy
                      ~boundary
                      Checkpoint_turn_mismatch
                  else
                    evaluate_messages
                      ~source_change_policy
                      ~boundary
                      ~tools_present:(checkpoint.tools <> [])
                      ~runtime_id
                      ~provider_config
                      checkpoint.messages
                | Error
                    ( Keeper_checkpoint_store.Not_found
                    | Keeper_checkpoint_store.Superseded_version _ ) ->
                  make_fallback
                    ~status:Unavailable
                    ~runtime_id
                    ~policy:declared_policy
                    ~obligation
                    ~source_change_policy
                    ~boundary
                    Checkpoint_absent
                | Error
                    ( Keeper_checkpoint_store.Store_error _
                    | Keeper_checkpoint_store.Parse_error _
                    | Keeper_checkpoint_store.Newer_version _
                    | Keeper_checkpoint_store.Io_error _
                    | Keeper_checkpoint_store.Read_failed _
                    | Keeper_checkpoint_store.Agent_core_error _
                    | Keeper_checkpoint_store.Objects_invalid _ ) ->
                  make_fallback
                    ~status:Unavailable
                    ~runtime_id
                    ~policy:declared_policy
                    ~obligation
                    ~source_change_policy
                    ~boundary
                    Checkpoint_unreadable))))

let counts_to_json (c : counts) : Yojson.Safe.t =
  `Assoc
    [ "admit_compatible", `Int c.admit_compatible
    ; "admit_excluded", `Int c.admit_excluded
    ; "refuse_unbound", `Int c.refuse_unbound
    ; "refuse_invalid_source", `Int c.refuse_invalid_source
    ; "refuse_incompatible", `Int c.refuse_incompatible
    ; "refuse_required", `Int c.refuse_required
    ; "replay_reasoning", `Int c.replay_reasoning
    ; "strip_opaque_text", `Int c.strip_opaque_text
    ; "drop_by_policy", `Int c.drop_by_policy
    ; "drop_incompatible", `Int c.drop_incompatible
    ; "drop_missing_source", `Int c.drop_missing_source
    ; "drop_invalid_source", `Int c.drop_invalid_source
    ]

let message_verdict_to_json (mv : message_verdict) : Yojson.Safe.t =
  `Assoc
    [ "message_index", `Int mv.message_index
    ; "position", `String (position_to_string mv.position)
    ; "has_tool_call", `Bool mv.has_tool_call
    ; "admission", `String (admission_to_string mv.admission)
    ; "projection", `String (projection_to_string mv.projection)
    ; "admitted", `Bool mv.admitted
    ]

let opt_string_of f = function
  | None -> `Null
  | Some value -> `String (f value)

let to_json (v : verdict) : Yojson.Safe.t =
  `Assoc
    [ "status", `String (status_to_string v.status)
    ; "reason", opt_string_of unavailable_reason_to_string v.reason
    ; "refusal_kind", opt_string_of refusal_kind_to_string v.refusal_kind
    ; "evaluation_scope", `String (evaluation_scope_to_string v.evaluation_scope)
    ; ( "tools_present_source"
      , opt_string_of tools_present_source_to_string v.tools_present_source )
    ; "caller_excluded", `Bool v.caller_excluded
    ; "runtime_id", Json_encode.string_opt v.runtime_id
    ; "policy", opt_string_of policy_to_string v.policy
    ; "effective_policy", opt_string_of policy_to_string v.effective_policy
    ; "obligation", opt_string_of obligation_to_string v.obligation
    ; ( "source_change_policy"
      , opt_string_of source_change_policy_to_string v.source_change_policy )
    ; "boundary", opt_string_of boundary_to_string v.boundary
    ; "admitted", (match v.admitted with None -> `Null | Some b -> `Bool b)
    ; "reasoning_message_count", `Int v.reasoning_message_count
    ; "counts", counts_to_json v.counts
    ; "message_verdicts", `List (List.map message_verdict_to_json v.message_verdicts)
    ]
