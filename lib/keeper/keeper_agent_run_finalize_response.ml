let persist_tool_observations
      ~(meta : Keeper_meta_contract.keeper_meta)
      ~turn_ref
      ~session
      tool_observations
  =
  List.iter
    (fun (detail : Keeper_agent_result.tool_call_detail) ->
       Keeper_context_runtime.persist_tool_observation
         ~keeper_name:meta.name
         ~turn_ref
         ?command_result:detail.command_result
         session
         ~tool_name:
           (Keeper_tool_descriptor_resolution.canonical_tool_name detail.tool_name)
         ~outcome:detail.execution_outcome)
    tool_observations
;;

(* The ledger line of a turn an official client answered (RFC
   librarian-call-only-proposes §11.8): the turn log does not say which
   executor answered a turn. The turn has ended, so a line that cannot be
   written is reported and the turn finishes all the same. *)
let record_client_turn
      ~(config : Workspace.config)
      ~(meta : Keeper_meta_contract.keeper_meta)
      ~turn_ref
      ~settled_session
  =
  match
    Keeper_turn_bridge.record_client_turn
      ~base_path:config.base_path
      ~keeper_name:meta.name
      { Keeper_turn_bridge.turn_ref; session = settled_session }
  with
  | Ok () -> Option.is_some settled_session
  | Error detail ->
    let turn_id = Ids.Turn_ref.absolute_turn turn_ref in
    Log.Keeper.warn ~keeper_name:meta.name ~turn_id
      "official-client turn ledger line not written turn=%d: %s" turn_id detail;
    false
;;

let record_errored_official_turn
      ~config
      ~(meta : Keeper_meta_contract.keeper_meta)
      ~turn_ref
      ~session
      ~tool_observations
  =
  ignore (record_client_turn ~config ~meta ~turn_ref ~settled_session:None : bool);
  persist_tool_observations ~meta ~turn_ref ~session tool_observations;
  Keeper_agent_run_post_turn_memory.completed_history_changed
    ~config ~keeper_name:meta.name
;;

let remember_reply
      ~(config : Workspace.config)
      ~(meta : Keeper_meta_contract.keeper_meta)
      ~turn_ref
      ~session
      ~source
      ~agent_core_turn
      reply
  =
  Keeper_turn_reply.count_withheld ~keeper_name:meta.name reply;
  Option.iter
    (fun words ->
       (* This line is the turn's record of what it said; the durable consumer
          reads it back by [turn_ref]. *)
       Keeper_context_runtime.persist_message
         ~keeper_name:meta.name
         ~turn_ref
         ~source
         session
         (Agent_core.Types.make_message
            ~role:Agent_core.Types.Assistant
            [ Agent_core.Types.Text words ]);
       Keeper_wire_capture.capture_response
         ~base_path:config.base_path
         ~keeper_name:meta.name
         ~turn_id:(Ids.Turn_ref.absolute_turn turn_ref)
         ~agent_core_turn
         ~trace_id:meta.runtime.trace_id
         ~response_text:words
         ())
    (Keeper_turn_reply.replayed reply)
;;

let checkpoint_failed ~(meta : Keeper_meta_contract.keeper_meta) ~turn_id ~runtime_id ~site detail =
  Log.Keeper.error ~keeper_name:meta.name ~turn_id "runtime=%s %s" runtime_id detail;
  Otel_metric_store.inc_counter
    Keeper_metrics.(to_string CheckpointFailures)
    ~labels:[ "keeper", meta.name; "site", site ]
    ();
  Error (Keeper_agent_error.checkpoint_persistence_error ~keeper_name:meta.name ~detail)
;;

(* Saves the messages the next turn reads and closes this one. It runs even
   when the pipeline already saved the same messages, because it writes the
   open ones as the turn's bundle. *)
let save_closing_checkpoint
      ~(meta : Keeper_meta_contract.keeper_meta)
      ~turn_ref
      ~(session : Keeper_types.session_context)
      ~(append_manifest : Keeper_agent_run_turn_helpers.append_manifest_fn)
      ~checkpoints
      ~history_messages
      ~completion
      ~(reply : Keeper_turn_reply.t)
      ~closing
      (run : Keeper_turn_driver.named_run_result)
      checkpoint
  =
  let turn_id = Ids.Turn_ref.absolute_turn turn_ref in
  let runtime_id = run.selected_runtime_id in
  let { Runtime_agent.turns; stop_reason; _ } = run.run_result in
  let last_persisted_checkpoint = Keeper_turn_checkpoint.last_persisted checkpoints in
  let closed =
    (* The choice encodes both checkpoints without their messages, tool
       schemas and all, and the replay edit compares the whole history
       prefix. *)
    Domain_pool_ref.submit_cpu_or_inline ~name:__FUNCTION__ (fun () ->
      Keeper_replay_checkpoint.checkpoint_for_replay_persistence
        ~history_messages
        ~session_id:(Keeper_id.Trace_id.to_string meta.runtime.trace_id)
        ~response_text:reply.text
        ~suppress_visible_response:(Keeper_turn_reply.withheld reply)
        ~stop_reason
        (Keeper_replay_checkpoint.select_finalization_checkpoint
           ~last_persisted_checkpoint
           checkpoint))
  in
  match closed with
  | Error detail ->
    Error (Keeper_agent_error.checkpoint_persistence_error ~keeper_name:meta.name ~detail)
  | Ok (closed, pruned) ->
    (match Keeper_turn_checkpoint.save_closing checkpoints closing closed with
     | Ok (Keeper_checkpoint_store.Saved { checkpoint = stored; written; _ }) ->
       append_manifest ~site:"checkpoint_saved"
         ~keeper_turn_id:turn_id
         ~agent_core_turn_count:turns
         ~checkpoint_path:
           (Keeper_checkpoint_store.agent_core_checkpoint_path
              ~session_dir:session.session_dir
              ~session_id:closed.session_id)
         ~decision:
           (`Assoc
             [ "session_id", `String closed.session_id
             ; "turns", `Int turns
             ; "model", `String Boundary_redaction.(to_string runtime_model_label)
             ; "replay_suffix_pruned", `Bool (Option.is_some pruned)
             ; ( "replay_suffix_prune_reason"
               , match pruned with
                 | Some reason ->
                   `String (Keeper_replay_checkpoint.replay_suffix_prune_reason_to_string reason)
                 | None -> `Null )
             ; ( "completion_contract_result"
               , `String
                   (Keeper_execution_receipt.completion_contract_result_to_string completion) )
             ])
         Keeper_runtime_manifest.Checkpoint_saved;
       Ok (Some (Keeper_turn_checkpoint.history_as_saved checkpoints stored written))
     | Ok (Keeper_checkpoint_store.Stale_noop { incoming_turn_count; known_turn_count }) ->
       Log.Keeper.warn ~keeper_name:meta.name ~turn_id
         "runtime=%s AGENT_CORE checkpoint stale no-op: incoming turn_count=%d, last saved=%d"
         runtime_id
         incoming_turn_count known_turn_count;
       Otel_metric_store.inc_counter
         "masc_keeper_checkpoint_stale_noop_total"
         ~labels:[ "keeper", meta.name; "site", "finalize" ]
         ();
       Ok None
     | Error detail ->
       checkpoint_failed ~meta ~turn_id ~runtime_id ~site:"save"
         ("AGENT_CORE checkpoint save failed: " ^ detail))
;;

(* Only a turn Agent Core ran has a checkpoint of ours. *)
let close_history
      ~meta
      ~turn_ref
      ~session
      ~append_manifest
      ~checkpoints
      ~turn_log
      ~history_messages
      ~completion
      ~reply
      (run : Keeper_turn_driver.named_run_result)
  =
  let failed =
    checkpoint_failed ~meta ~turn_id:(Ids.Turn_ref.absolute_turn turn_ref)
      ~runtime_id:run.selected_runtime_id
  in
  match run.checkpoint_owner, run.run_result.checkpoint with
  | Runtime_execution.Masc_agent_core, Some checkpoint ->
    let closing = Keeper_turn_checkpoint.closing_of_stop_reason run.run_result.stop_reason in
    let rollover =
      match closing with
      | Keeper_turn_checkpoint.Closes_the_turn -> false
      | Keeper_turn_checkpoint.Leaves_the_last_round_open -> true
    in
    save_closing_checkpoint ~meta ~turn_ref ~session ~append_manifest ~checkpoints
      ~history_messages ~completion ~reply ~closing run checkpoint
    |> Keeper_turn_log_turn.checkpoint_result turn_log ~rollover
  | Runtime_execution.Masc_agent_core, None ->
    failed ~site:"missing" "missing AGENT_CORE checkpoint after run"
  | Runtime_execution.Official_client, Some _ ->
    failed ~site:"owner_mismatch" "official-client runtime returned an AGENT_CORE checkpoint"
  | Runtime_execution.Official_client, None -> Ok None
;;

let commit_canonical_turn
      ~keepers_dir
      ~(meta : Keeper_meta_contract.keeper_meta)
      ~turn_id
      ~tool_calls
      ~user_message
      ~input_speaker
      ~reply
      (run : Keeper_turn_driver.named_run_result)
  =
  let runtime_kind =
    match run.checkpoint_owner with
    | Runtime_execution.Masc_agent_core -> Keeper_canonical_turn_store.Agent_core_http
    | Runtime_execution.Official_client -> Keeper_canonical_turn_store.Official_cli
  in
  (* The turn store's tool calls have two readers:
     [Keeper_canonical_turn_store.messages_of_canonical_turn] renders them as
     text for model input, and the tool blob sweep scans them for blob
     references. Route evidence describes the descriptor and the route a call
     took and carries no blob reference; [Keeper_tool_call_log] writes it per
     call, and a model resuming the turn has no use for it. *)
  let tool_calls_json =
    `List
      (List.map
         (fun (detail : Keeper_agent_result.tool_call_detail) ->
            Keeper_agent_result.tool_call_detail_to_json { detail with route_evidence = None })
         tool_calls)
  in
  let response = run.run_result.response in
  let counts = Agent_core.Types.reported_tokens response in
  let cache = Agent_core.Types.attributed_cache_usage response in
  let usage_json =
    `Assoc
      [ "input_tokens", Json_encode.int_opt counts.reported_input_tokens
      ; "output_tokens", Json_encode.int_opt counts.reported_output_tokens
      ; "cache_creation_input_tokens",
        Json_encode.int_opt cache.cache_creation_input_tokens
      ; "cache_read_input_tokens",
        Json_encode.int_opt cache.cache_read_input_tokens
      ]
  in
  let compaction_epoch_id =
    match Keeper_compaction.latest_anchor ~keepers_dir ~keeper_id:meta.name with
    | Ok (Some anchor) -> Some anchor.Keeper_compaction.epoch_id
    | Ok None | Error _ -> None
  in
  Keeper_canonical_turn_store.commit_turn
    ~keepers_dir
    ~keeper_id:meta.name
    ~turn_id
    ~runtime_kind
    ~runtime_id:run.selected_runtime_id
    ~user_input:user_message
    ~input_speaker:(Some input_speaker)
    ~tool_calls_json
    ~assistant_output:(Option.value (Keeper_turn_reply.replayed reply) ~default:"")
    ~usage_json
    ?compaction_epoch_id
    ~created_at:(Time_compat.now ())
    ()
  |> Result.map ignore
;;

let keep_canonical_turn
      ~(config : Workspace.config)
      ~(meta : Keeper_meta_contract.keeper_meta)
      ~turn_ref
      ~tool_calls
      ~user_message
      ~input_speaker
      ~reply
      (run : Keeper_turn_driver.named_run_result)
  =
  let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path:config.base_path in
  let turn_id = Ids.Turn_id.of_string (Ids.Turn_ref.to_string turn_ref) in
  let kept, skipped =
    match run.official_client_settlement with
    | Some { Keeper_official_client_session_store.client_kind = Acp; _ } ->
      (* ACP already published the accepted turn under this reference, before
         rollover. Apply the final replay decision to that same row. *)
      ( (if Keeper_turn_reply.withheld reply
         then
           Keeper_canonical_turn_store.suppress_assistant_output
             ~keepers_dir ~keeper_id:meta.name ~turn_id
         else Ok ())
      , "ACP replay suppression" )
    | Some
        { Keeper_official_client_session_store.client_kind = Codex | Claude_code | Antigravity
        ; _
        }
    | None ->
      ( commit_canonical_turn ~keepers_dir ~meta ~turn_id ~tool_calls ~user_message
          ~input_speaker ~reply run
      , "commit" )
  in
  match kept with
  | Ok () -> ()
  | Error error ->
    let turn_id = Ids.Turn_ref.absolute_turn turn_ref in
    Log.Keeper.warn ~keeper_name:meta.name ~turn_id
      "canonical turn store %s skipped turn=%d: %s"
      skipped
      turn_id
      (Keeper_canonical_turn_store.store_error_to_string error)
;;

let settled_session = function
  | Some
      { Keeper_official_client_session_store.client_kind
      ; runtime_id
      ; phase = Keeper_official_client_session_store.Settled { session_id; _ }
      ; _
      } -> Some { Keeper_turn_bridge.client_kind; runtime_id; session_id }
  | None
  | Some
      { Keeper_official_client_session_store.phase =
          ( Ready | Start _ | Active _ | Turn_inflight _ | Recovery_required _ )
      ; _
      } -> None
;;

let ctx_composition
      ~attribution
      ~reported_input
      (observation : Runtime_observation.runtime_observation option)
  : Keeper_agent_prompt_metrics.ctx_composition_metrics
  =
  let input_tokens, input_provenance =
    match observation with
    | Some { request_context = Some context; _ } ->
      Some context.input_tokens, Some context.provenance
    | Some { usage_scope = Runtime_usage_scope.Per_request; _ } ->
      reported_input, Option.map (fun _ -> Turn_input_provenance.Measured_request) reported_input
    | Some
        { usage_scope =
            ( Runtime_usage_scope.Turn_total
            | Runtime_usage_scope.Conversation_cumulative
            | Runtime_usage_scope.Usage_scope_unavailable )
        ; _
        }
    | None -> None, None
  in
  { input_tokens; input_provenance; attribution }
;;

let finalize
      ~config
      ~meta
      ~turn_ref
      ~session
      ~append_manifest
      ~(acc : Keeper_run_tools_hook_accumulator.hook_accumulator)
      ~checkpoints
      ~turn_log
      ~history_messages
      ~history_assistant_source
      ~prompt_metrics
      ~attribution
      ~completion
      ~user_message
      ~input_speaker
      ~(reply : Keeper_turn_reply.t)
      (run : Keeper_turn_driver.named_run_result)
  =
  let open Result.Syntax in
  let post_turn_t0 = Keeper_timing.start () in
  let result = run.run_result in
  let reported = Keeper_usage_trust.reported_usage result.response in
  let usage = Option.value reported ~default:Agent_core.Types.zero_api_usage in
  let tool_calls = List.rev acc.tool_calls in
  remember_reply ~config ~meta ~turn_ref ~session ~source:history_assistant_source
    ~agent_core_turn:result.turns reply;
  let+ history =
    close_history ~meta ~turn_ref ~session ~append_manifest ~checkpoints ~turn_log
      ~history_messages ~completion ~reply run
  in
  keep_canonical_turn ~config ~meta ~turn_ref ~tool_calls ~user_message ~input_speaker
    ~reply run;
  (match run.checkpoint_owner with
   | Runtime_execution.Official_client ->
     persist_tool_observations ~meta ~turn_ref ~session tool_calls;
     if record_client_turn ~config ~meta ~turn_ref
          ~settled_session:(settled_session run.official_client_settlement)
     then Keeper_turn_log_turn.note_settled_client turn_log
   | Runtime_execution.Masc_agent_core -> ());
  Keeper_agent_run_post_turn_memory.run
    ~config
    ~meta:acc.meta
    ~turn:(Ids.Turn_ref.absolute_turn turn_ref)
    ~agent_core_turn_count:result.turns
    ~checkpoint_owner:run.checkpoint_owner
    ~post_turn_t0
    ~inference_telemetry:result.response.telemetry
    ();
  { Keeper_agent_result.response_text = reply.text
  ; turn_outcome = reply.outcome
  ; terminal_effect_receipt = reply.effect_receipt
  ; model_used = Boundary_redaction.(to_string runtime_model_label)
  ; runtime_id = run.selected_runtime_id
  ; max_context = run.selected_max_context
  ; prompt_metrics
  ; ctx_composition = ctx_composition ~attribution
      ~reported_input:(Agent_core.Types.reported_tokens result.response).reported_input_tokens
      result.runtime_observation
  ; runtime_observation = result.runtime_observation
  ; cooperative_boundary = result.cooperative_boundary
  ; turn_count = result.turns
  ; final_agent_core_turn_ordinal = Runtime_agent.final_provider_turn_ordinal result.stop_reason
  ; usage
  ; usage_reported = Option.is_some reported
  ; usage_scope =
      (match result.runtime_observation with
       | Some observation -> observation.usage_scope
       | None -> Runtime_usage_scope.Usage_scope_unavailable)
  ; tool_calls
  ; completion_contract_result = completion
  ; operator_disposition = None
  ; official_client_settlement = run.official_client_settlement
  ; history
  ; trace_ref = result.trace_ref
  ; run_validation = result.run_validation
  ; stop_reason = result.stop_reason
  ; inference_telemetry = result.response.telemetry
  ; wire_prompt_tokens = acc.wire_prompt_tokens
  ; tool_surface = acc.tool_surface
  }
;;
