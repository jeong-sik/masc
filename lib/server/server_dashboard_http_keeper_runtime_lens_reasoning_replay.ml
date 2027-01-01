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
  | Runtime_unresolved
  | Runtime_not_found
  | Invalid_reasoning_target
  | Checkpoint_absent
  | Checkpoint_unreadable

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
  | Runtime_unresolved -> "runtime_unresolved"
  | Runtime_not_found -> "runtime_not_found"
  | Invalid_reasoning_target -> "invalid_reasoning_target"
  | Checkpoint_absent -> "checkpoint_absent"
  | Checkpoint_unreadable -> "checkpoint_unreadable"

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
  match RD.replay_capability_for_provider_config ~tools_present provider_config with
  | Error _ ->
    make_fallback
      ~status:Unavailable
      ~runtime_id
      ~policy:declared_policy
      ~obligation
      ~source_change_policy
      ~boundary
      Invalid_reasoning_target
  | Ok capability ->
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
           if not (content_has_reasoning_artifact message.content)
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
    let any_refused =
      List.exists (fun (mv : message_verdict) -> not mv.admitted) message_verdicts
    in
    let any_excluded = counts.admit_excluded > 0 in
    let status, admitted =
      if any_refused then Refused, false
      else if any_excluded then Admitted_with_exclusions, true
      else Admitted, true
    in
    { status
    ; reason = None
    ; runtime_id = Some runtime_id
    ; policy = Some declared_policy
    ; effective_policy = Some effective_policy
    ; obligation = Some obligation
    ; source_change_policy = Some source_change_policy
    ; boundary = Some boundary
    ; admitted = Some admitted
    ; reasoning_message_count = List.length message_verdicts
    ; counts
    ; message_verdicts
    }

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

let read ~config ~keeper_name ~trace_id ~(scan : Scan.runtime_manifest_scan) =
  match resolve_runtime_id ~keeper_name scan with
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
          let provider_config = Runtime_account_access.api_declaration sealed in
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
               Checkpoint_unreadable)))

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
