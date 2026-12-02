open Result.Syntax

module Host = Keeper_official_client_host
module Session_store = Keeper_official_client_session_store
module Effect_cell = Keeper_official_client_attempt.Effect_cell

let runtime_label = "Antigravity"

let config_error = Keeper_official_client_host.config_error
let internal_error = Keeper_official_client_host.internal_error

(* Where an unexpected exception left the Antigravity runtime. *)
let runtime_boundary_site = "antigravity.runtime_boundary"

let runtime_error_to_core_error = function
  | Runtime_antigravity.Invalid_config detail ->
    config_error ~field:"antigravity_cli" detail
  | Runtime_antigravity.Context_window_exceeded
      { message; tool_effect_attempted = false; response_emitted = false } ->
    Agent_core.Error.Api
      (Llm_provider.Retry.ContextOverflow { message; limit = None })
  | Runtime_antigravity.Context_window_exceeded
      { message; tool_effect_attempted = true; _ }
  | Runtime_antigravity.Context_window_exceeded
      { message; response_emitted = true; _ } ->
    Agent_core.Error.Provider
      (Llm_provider.Error.ProviderReportedError
         { provider = "antigravity_cli"
         ; error_type = Some "context_window_exceeded_after_activity"
         ; detail = message
         })
  | Runtime_antigravity.Turn_failed detail ->
    (match Runtime_antigravity.classify_turn_failure detail with
     | Some (Llm_provider.Retry.Signal_hard_quota { retry_after; _ }) ->
       Agent_core.Error.Provider
         (Llm_provider.Error.HardQuota
            { provider = "antigravity_cli"; retry_after; detail })
     | Some (Llm_provider.Retry.Signal_rate_limited { retry_after; _ }) ->
       Agent_core.Error.Provider
         (Llm_provider.Error.RateLimit
            { provider = "antigravity_cli"; retry_after; detail })
     | Some (Llm_provider.Retry.Signal_auth_error _) ->
       Agent_core.Error.Provider
         (Llm_provider.Error.AuthError { provider = "antigravity_cli"; detail })
     | Some (Llm_provider.Retry.Signal_authorization_error _) ->
       Agent_core.Error.Provider
         (Llm_provider.Error.AuthorizationError { provider = "antigravity_cli"; detail })
     | Some (Llm_provider.Retry.Signal_provider_unavailable _) ->
       Agent_core.Error.Provider
         (Llm_provider.Error.ProviderUnavailable { provider = "antigravity_cli"; detail })
     | Some (Llm_provider.Retry.Signal_request_body_too_large _) ->
       Agent_core.Error.Api
         (Agent_core.Retry.InvalidRequest
            { message = detail
            ; reason = Agent_core.Retry.Request_body_refused_by_provider { status = 413 }
            })
     | Some (Llm_provider.Retry.Signal_context_overflow _) | None ->
       Agent_core.Error.Provider
         (Llm_provider.Error.ProviderReportedError
            { provider = "antigravity_cli"
            ; error_type = Some "turn_failed"
            ; detail
            }))
  (* The same provider failure an empty SUCCESS already raises as
     [Turn_failed]; the refusal now names itself instead of hiding in a
     stderr tail, and a partial reply no longer passes as the answer. *)
  | Runtime_antigravity.Actions_denied _ as error ->
    Agent_core.Error.Provider
      (Llm_provider.Error.ProviderReportedError
         { provider = "antigravity_cli"
         ; error_type = Some "actions_denied"
         ; detail = Runtime_antigravity.error_to_string error
         })
  | Runtime_antigravity.Result_not_completed evidence ->
    Agent_core.Error.Provider
      (Llm_provider.Error.ProviderTerminal
         { provider = "antigravity_cli"
         ; kind = Llm_provider.Http_client.Other
             (Runtime_antigravity.noncompletion_status_to_string evidence.status)
         ; detail = Runtime_antigravity.noncompletion_result_to_json evidence |> Yojson.Safe.to_string
         })
  (* A file-table safety kill, not a spawn failure. The typed terminal must
     survive the candidate walk even before init has observed any effect. *)
  | Runtime_antigravity.Child_fd_ceiling_exceeded { count; ceiling } ->
    Agent_core.Error.Provider
      (Llm_provider.Error.ProviderTerminal
         { provider = "antigravity_cli"
         ; kind = Llm_provider.Http_client.Other "child_fd_ceiling_exceeded"
         ; detail =
             (match count with
              | Some count ->
                Printf.sprintf
                  "CLI held %d open files past the %d ceiling; clean the workspace and retry (#43259)"
                  count
                  ceiling
              | None ->
                Printf.sprintf
                  "CLI file usage unobservable under fd pressure at the %d-file ceiling; retry after pressure passes (#43259)"
                  ceiling)
         })
  | Runtime_antigravity.Timeout { seconds; _ } ->
    Agent_core.Error.Api
      (Agent_core.Retry.Timeout
         { message = Printf.sprintf "Antigravity turn timed out after %.3fs" seconds
         ; phase = None
         })
  | Runtime_antigravity.Process_exited detail ->
    Agent_core.Error.Provider
      (Llm_provider.Error.ProviderUnavailable
         { provider = "antigravity_cli"; detail })
  | (Runtime_antigravity.Spawn_refused _ | Runtime_antigravity.Spawn_capacity_busy _) as error ->
    Agent_core.Error.Provider
      (Llm_provider.Error.ProviderUnavailable
         { provider = "antigravity_cli"; detail = Runtime_antigravity.error_to_string error })
  | Runtime_antigravity.Protocol_error { stage; detail } ->
    Agent_core.Error.Provider
      (Llm_provider.Error.ParseError
         { detail = Printf.sprintf "%s: %s" stage detail })
  (* A host-side failure, not the CLI's reply; see the Claude Code runtime
     for why it is not a parse error (#39768). *)
  | Runtime_antigravity.Unhandled_exception exn_repr ->
    Keeper_internal_error.core_error_of_masc_internal_error
      (Keeper_internal_error.Internal_unhandled_exception
         { site = runtime_boundary_site; exn_repr; transport_error_kind = None })
  | Runtime_antigravity.State_callback_failed detail -> internal_error detail
  (* agy would cut this message (#41906), so the binding refuses the turn
     before the CLI starts, like the Claude Code admission probe (#47787).
     [Attempt_rejected] moves the walk to the next candidate
     ([Keeper_turn_driver_try_runtime.attempt_rejected_should_try_next]),
     records [Rejected_before_dispatch], and rests no account. It is not a
     size refusal, so the same candidate gets no shorter retry. *)
  | Runtime_antigravity.Message_over_client_limit _ as error ->
    Agent_core.Error.Api
      (Llm_provider.Retry.InvalidRequest
         { message = Runtime_antigravity.error_to_string error
         ; reason = Llm_provider.Retry.Attempt_rejected
         })
;;

let recovery_failure_of_runtime_error = function
  | Runtime_antigravity.Spawn_refused refusal ->
    Session_store.recovery_failure_of_spawn_refusal refusal
  | Runtime_antigravity.Spawn_capacity_busy _ -> Session_store.Spawn_resources_busy
  | Runtime_antigravity.Child_fd_ceiling_exceeded _ ->
    (* Killed mid-turn for file-table safety: Ambiguous, needs a look —
       a sick workspace (operator cleans) or system pressure (passes). *)
    Session_store.Transport_interrupted
  | Runtime_antigravity.Process_exited _
  | Runtime_antigravity.Timeout _ ->
    Session_store.Transport_interrupted
  | Runtime_antigravity.Result_not_completed _ ->
    (* A result state is not a safe resume or replay witness. Retain the
       admitted identity under the existing ambiguous recovery fence. *)
    Session_store.Transport_interrupted
  | Runtime_antigravity.Invalid_config _
  | Runtime_antigravity.Protocol_error _ ->
    Session_store.Protocol_failed
  (* No recovery kind names a host exception; Protocol_failed carries its
     Ambiguous disposition, and the record's detail names the exception. *)
  | Runtime_antigravity.Unhandled_exception _ -> Session_store.Protocol_failed
  | Runtime_antigravity.State_callback_failed _ ->
    Session_store.State_persistence_failed
  | Runtime_antigravity.Context_window_exceeded
      { tool_effect_attempted; response_emitted; _ } ->
    Session_store.Input_rejected
      (if tool_effect_attempted || response_emitted
       then Session_store.Effect_fenced
       else Session_store.Bootstrap_floor_exceeded)
  | Runtime_antigravity.Turn_failed _
  | Runtime_antigravity.Actions_denied _ -> Session_store.Provider_rejected
  | Runtime_antigravity.Message_over_client_limit _ -> Session_store.Pre_dispatch_failed
;;

let recovery_failure_of_attempt ~conversation_mode ~gate_continuation error =
  match conversation_mode, gate_continuation, error with
  | ( Runtime_antigravity.Resume _
    , true
    , Runtime_antigravity.Context_window_exceeded
        { tool_effect_attempted; response_emitted; _ } ) ->
    Session_store.Vendor_session_full
      (if tool_effect_attempted || response_emitted
       then Session_store.Activity_observed
       else Session_store.No_activity_observed)
  | ( (Runtime_antigravity.Start | Runtime_antigravity.Resume _)
    , (true | false)
    , ( Runtime_antigravity.Invalid_config _
      | Runtime_antigravity.Spawn_refused _
      | Runtime_antigravity.Spawn_capacity_busy _
      | Runtime_antigravity.Protocol_error _
      | Runtime_antigravity.State_callback_failed _
      | Runtime_antigravity.Context_window_exceeded _
      | Runtime_antigravity.Turn_failed _
      | Runtime_antigravity.Result_not_completed _
      | Runtime_antigravity.Actions_denied _
      | Runtime_antigravity.Process_exited _
      | Runtime_antigravity.Unhandled_exception _
      | Runtime_antigravity.Child_fd_ceiling_exceeded _
      | Runtime_antigravity.Timeout _
      | Runtime_antigravity.Message_over_client_limit _ ) ) ->
    recovery_failure_of_runtime_error error
;;

let unbounded_model_input_capacity_bytes = max_int

let measure_model_input_message_bytes message =
  String.length (Host.encode_history_message message)
;;

let load_compaction_anchor ~base_path ~keeper_name =
  if String.equal (String.trim base_path) ""
  then None
  else (
    let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
    match Keeper_compaction.latest_anchor ~keepers_dir ~keeper_id:keeper_name with
    | Ok anchor -> anchor
    | Error err ->
      Log.Keeper.warn ~keeper_name "Antigravity compaction anchor load failed: %s"
        (Keeper_compaction.store_error_to_string err);
      None)
;;

let commit_compaction_anchor_for_messages ~base_path ~keeper_name ~trigger ~prefix messages =
  if String.equal (String.trim base_path) "" || prefix <= 0
  then None
  else (
    let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
    match
      Keeper_compaction.compact_evicted_messages
        ~keepers_dir
        ~keeper_id:keeper_name
        ~trigger
        ~frame:Keeper_compaction_atom.Message_history
        ~messages
        ~eviction:{ Keeper_compaction_atom.prefix; later = [] }
        ()
    with
    | Ok (Some anchor) ->
      Log.Keeper.info ~keeper_name
        "Antigravity anchored compaction committed epoch=%d covers=%s"
        anchor.epoch_id
        (Keeper_compaction_atom.coverage_to_string anchor.coverage);
      Some anchor
    | Ok None -> load_compaction_anchor ~base_path ~keeper_name
    | Error err ->
      Log.Keeper.warn ~keeper_name "Antigravity anchored compaction commit failed: %s"
        (Keeper_compaction.store_error_to_string err);
      load_compaction_anchor ~base_path ~keeper_name)
;;

let attach_rollover_anchor_if_needed
      ~rollover_anchor
      ~commit_evicted_prefix
      ~minimal_anchor_only
      ~offered
      ~windowed
  =
  if List.exists Runtime_model_input_tail_window.is_working_state windowed
     || List.exists Runtime_model_input_tail_window.is_compaction_anchor windowed
  then windowed
  else (
    let offered_messages, dropped_atoms =
      Keeper_compaction.prefix_eviction_of_window ~offered ~windowed
    in
    let anchor =
      if dropped_atoms > 0
      then
        (match commit_evicted_prefix ~dropped_atoms offered_messages with
         | Some committed -> Some committed
         | None -> rollover_anchor)
      else if minimal_anchor_only
      then rollover_anchor
      else None
    in
    match anchor with
    | Some anchor when minimal_anchor_only || dropped_atoms > 0 ->
      Keeper_compaction.anchor_to_message anchor :: windowed
    | Some _ | None -> windowed)
;;

let model_input_projection_for_capacity ~input_source
    ?argument_projection
    ~conversation_mode
    ?(rollover_anchor = None)
    ?(commit_evicted_prefix = fun ~dropped_atoms:_ _ -> None)
    ?(minimal_anchor_only = false)
    ~capacity_bytes
    ~observed_next_shrink_capacity_bytes
    ~observed_floor_capacity_bytes
    ?on_model_input_window_observation
    ?carried_front_seed
    ?librarian_front
    ?on_carried_front
    ~turn_start
    ~base_path
    ~keeper_name
    ~runtime_id
    source_projection
    messages =
  match conversation_mode with
  | Runtime_antigravity.Resume _ ->
    (* A Resume sent none of this range; on overflow always offer a halved
       capacity step so [on_shrink_retry] triggers [Restart_fresh] even when
       local checkpoint history has 0 atoms. *)
    observed_next_shrink_capacity_bytes :=
      Some
        (Keeper_turn_driver_try_provider.default_context_overflow_shrink_capacity
           ~capacity:capacity_bytes);
    observed_floor_capacity_bytes := None;
    Host.project_source source_projection messages
  | Runtime_antigravity.Start ->
    let finish windowed =
      let windowed =
        attach_rollover_anchor_if_needed
          ~rollover_anchor
          ~commit_evicted_prefix
          ~minimal_anchor_only
          ~offered:messages
          ~windowed
      in
      if minimal_anchor_only
      then (
        observed_next_shrink_capacity_bytes := None;
        observed_floor_capacity_bytes := None)
      else
        Domain_pool_ref.submit_cpu_or_inline ~name:__FUNCTION__ (fun () ->
          let measured =
            Runtime_model_input_tail_window.measure_history
              ~measure_message_bytes:measure_model_input_message_bytes windowed
          in
          let target_capacity_bytes =
            if capacity_bytes = unbounded_model_input_capacity_bytes
            then
              Keeper_turn_driver_try_provider.default_context_overflow_shrink_capacity
                ~capacity:(Runtime_model_input_tail_window.measured_bytes measured)
            else
              Keeper_turn_driver_try_provider.default_context_overflow_shrink_capacity
                ~capacity:capacity_bytes
          in
          observed_next_shrink_capacity_bytes :=
            Runtime_model_input_tail_window.next_shrink_capacity_bytes
              ~allow_empty_history:true
              ~target_capacity_bytes
              measured;
          observed_floor_capacity_bytes :=
            Runtime_model_input_tail_window.minimum_capacity_bytes
              measured);
      Host.project_source source_projection windowed
    in
    if minimal_anchor_only
    then (
      let labelled, _ = Runtime_model_input_tail_window.annotate messages in
      finish
        (List.filter_map
           (fun (msg, label) ->
              match label with
              | Runtime_model_input_tail_window.Pinned -> Some msg
              | Runtime_model_input_tail_window.Atom _ -> None)
           labelled))
    else
      Host.start_range_projection
        ~input_source
        ?argument_projection
        ~capacity_bytes
        ~unbounded_capacity_bytes:unbounded_model_input_capacity_bytes
        ~reserved_bytes:0
        ?on_model_input_window_observation
        ?carried_front_seed
        ?librarian_front
        ?on_carried_front
        ~turn_start
        ~base_path
        ~keeper_name
        ~runtime_id
        ~finish
        messages
;;

let resolve_input_rejected_for_shrink_retry ~base_path ~keeper_name ~runtime_id () =
  match
    Session_store.load_for_runtime ~base_path ~keeper_name ~client_kind:Antigravity ~runtime_id
  with
  | Error _ -> ()
  | Ok
      (Some
         ({ Session_store.phase =
              Recovery_required
                { failure = Input_rejected Bootstrap_floor_exceeded
                ; recovery_id
                ; _
                }
          ; runtime_id = stored_runtime_id
          ; _
          } as expected))
    when String.equal stored_runtime_id runtime_id ->
    (match
       Session_store.resolve_recovery
         ~base_path
         ~keeper_name
         ~expected
         ~recovery_id
         ~resolution:Session_store.Restart_fresh
         ~resolved_by:"context-overflow-shrink-retry"
         ~resolved_at:(Time_compat.now ())
     with
     | Ok _ -> ()
     | Error _ -> ())
  | Ok None
  | Ok
      (Some
         { Session_store.phase =
             ( Ready | Start _ | Active _ | Turn_inflight _ | Settled _ )
         ; _
         })
  | Ok
      (Some
         { Session_store.phase =
             Recovery_required
               { failure =
                   ( Pre_dispatch_failed
                   | Spawn_resources_busy
                   | Spawn_refused_same_input
                   | Spawn_failed_cause_unknown
                   | Owner_stopped_turn
                   | Retryable_turn_failed
                   | Transport_interrupted
                   | Protocol_failed
                   | Provider_rejected
                   | Input_rejected (Bootstrap_floor_exceeded | Effect_fenced)
                   | Host_hook_failed
                   | State_persistence_failed
                   | Process_restarted
                   | Vendor_session_full _ )
               ; _
               }
         ; _
         }) -> ()
;;

let held_context_for_resume_turn
      ~resume_system_notice ~previously_held ~goal ~turn_observation ?composed_context messages
  =
  let effective_held =
    match resume_system_notice with
    | None -> previously_held
    | Some _ ->
      List.filter
        (fun (entry : Session_store.held_context) ->
           not
             (List.exists
                (fun block ->
                   entry.context = Session_store.Context_block block)
                Host.standing_system_blocks))
        previously_held
  in
  (Host.resume_prompt
     ~goal
     ~held:effective_held
     ~turn_observation
     ?composed_context
     messages)
    .held_context
;;

let home_error_to_core_error error =
  config_error
    ~field:"antigravity_home"
    (Runtime_antigravity_home.error_to_string error)
;;

let tool_spec (tool : Host.dynamic_tool) =
  `Assoc
    [ "name", `String tool.name
    ; "description", `String tool.description
    ; "inputSchema", tool.input_schema
    ]
;;

let tool_result (result : Host.dynamic_tool_result) =
  { Runtime_official_client_mcp.success = result.success
  ; content = result.content
  ; content_blocks = result.content_blocks
  }
;;

let find_tool tools name =
  List.find_opt (fun (tool : Host.dynamic_tool) -> String.equal tool.name name) tools
;;

let provider_turn_identity ~conversation_id ~num_turns =
  Printf.sprintf "%s:ordinal:%d" conversation_id num_turns
;;

type stream_projection =
  { on_runtime_event : Runtime_antigravity.stream_event -> unit
  ; on_tool_started :
      call_id:string -> tool_name:string -> arguments:Yojson.Safe.t -> unit
  ; on_tool_finished : call_id:string -> unit
  }

(* The CLI reports an exclusive prompt count: [parse_usage] accepts a frame
   only when total_tokens = input_tokens + output_tokens, so the cache it
   read is not in either. [api_usage.input_tokens] is the inclusive total, so
   the components go through the shared constructor -- assembling the record
   by hand put an exclusive count in an inclusive slot, and every cache hit
   went missing from context occupancy. The keeper's claude_code sibling
   builds through it too. *)
let api_usage_of_antigravity_usage (usage : Runtime_antigravity.usage) =
  Agent_core.Llm_provider.Backend_anthropic.usage_of_wire_counts
    ~input_tokens:usage.input_tokens
    ~output_tokens:usage.output_tokens
    ~cache_creation_input_tokens:0
    ~cache_read_input_tokens:usage.cache_read_tokens
;;

(* The CLI reports no cache write, so it stays unreported; spend counts it as
   none above. *)
let reported_cache_usage_of_antigravity_usage (usage : Runtime_antigravity.usage)
  : Agent_core.Types.reported_cache_usage
  =
  { cache_creation_input_tokens = None
  ; cache_read_input_tokens = Some usage.cache_read_tokens
  }
;;

(* The CLI's stdout and MASC's MCP server are two channels into one stream.
   agy prints init before it calls a tool, but MessageStart is emitted only
   after [on_conversation_ready] has written the session, and a tool call
   the MCP server answers during that write would open its blocks before
   the message. *)
type mcp_blocks =
  | Held of Agent_core.Types.sse_event list
      (** Blocks of tool calls answered before MessageStart, newest first. A
          turn that fails before init opens no message, and they are not
          streamed. *)
  | Streaming

let stream_projection ?on_native_tool_completion ~keeper_name ~raw_trace_run ~turn_count ~on_native_action ~on_usage_report
    ~observe_effect_unavailable
    ~position ~receipts on_event =
    let emit event = Option.iter (fun callback -> callback event) on_event in
    let next_tool_index = ref 1 in
    let tool_indexes = Hashtbl.create 8 in
    let native_tool_indexes = Hashtbl.create 8 in
    let emit event =
      try emit event with
      | Eio.Cancel.Cancelled _ as exn -> raise exn
      | exn when Keeper_operator_interrupt.is_operator_interrupt exn -> raise exn
      | exn ->
        Log.Runtime_agent.warn
          "Antigravity Keeper stream callback raised (error=%s)"
          (Printexc.to_string exn)
    in
    let text_indexes = Hashtbl.create 8 in
    let closed_content = Hashtbl.create 8 in
    let first_text = ref true in
    let last_text_index = ref None in
    let fresh_text_index () =
      if !first_text then (first_text := false; 0)
      else let index = !next_tool_index in incr next_tool_index; index
    in
    let text_index step_index =
      match Hashtbl.find_opt text_indexes step_index with
      | Some index -> index
      | None ->
          let index = fresh_text_index () in
          Hashtbl.add text_indexes step_index index;
          index
    in
    let stop_content index =
      if not (Hashtbl.mem closed_content index) then begin
        Hashtbl.add closed_content index ();
        emit (Agent_core.Types.ContentBlockStop {index})
      end
    in
    let mcp_blocks = ref (Held []) in
    let emit_mcp_block event =
      match !mcp_blocks with
      | Streaming -> emit event
      | Held held -> mcp_blocks := Held (event :: held)
    in
    (* Emitting can yield to the MCP server's fiber, which then holds more
       blocks; they go out in the next pass, and streaming starts only when
       a pass finds nothing held. *)
    let rec release_mcp_blocks () =
      match !mcp_blocks with
      | Streaming | Held [] ->
        mcp_blocks := Streaming;
        Option.iter Keeper_official_client_tool_receipts.release receipts
      | Held held ->
        mcp_blocks := Held [];
        List.iter emit (List.rev held);
        release_mcp_blocks ()
    in
    (* Each response step is one assistant message; agy names it by its
       [step_index]. *)
    let text_stream = Keeper_official_client_text_stream.create ~equal:Int.equal () in
    { on_runtime_event =
        (function
          | Runtime_antigravity.Turn_started { conversation_id; model } ->
            emit
              (Agent_core.Types.MessageStart
                 { id = provider_turn_identity ~conversation_id ~num_turns:turn_count
                 ; model
                 ; usage = None
                 });
            release_mcp_blocks ()
          | Runtime_antigravity.Text_delta { step_index; text } ->
            let index = text_index step_index in
            last_text_index := Some index;
            emit
              (Agent_core.Types.ContentBlockDelta
                 { index
                 ; delta =
                     Agent_core.Types.TextDelta
                       (Keeper_official_client_text_stream.forward
                          text_stream
                          ~message:step_index
                          text)
                 })
          | Runtime_antigravity.Text_completed {step_index; ending=_} ->
            (* No fallback to the latest or anonymous block: only the named
               response that the runtime actually ended may close. *)
            Option.iter stop_content (Hashtbl.find_opt text_indexes (Some step_index))
          | Runtime_antigravity.Native_tool_started observation ->
            (match observation.origin with
             | Runtime_native_tools.Built_in -> observe_effect_unavailable ()
             | Runtime_native_tools.Mcp_wrapper -> ());
            Option.iter
              (fun observe -> Runtime_native_tools.observe_exact_action ~official_turn:turn_count ~observe observation)
              on_native_action;
            Host.record_raw_native_tool
              ~keeper_name
              ~raw_trace_run
              ~phase:`Started
              observation;
            (* A MASC tool call already has its tool_use block from
               [on_tool_started]. Its [call_mcp_tool] step registers no
               index, so its end below finds no block (#39360). *)
            if Runtime_native_tools.opens_native_block observation then begin
              let index =
                match Option.bind observation.identity (Hashtbl.find_opt native_tool_indexes) with
                | Some index -> index
                | None ->
                    let index = !next_tool_index in
                    incr next_tool_index;
                    Option.iter
                      (fun identity -> Hashtbl.add native_tool_indexes identity index)
                      observation.identity;
                    index
              in
              emit
                (Agent_core.Types.ContentBlockStart
                   { index
                   ; content_type = Runtime_native_tools.stream_content_type
                   ; tool_id = Runtime_native_tools.call_id observation
                   ; tool_name = observation.tool_name
                   })
            end
          | Runtime_antigravity.Native_tool_finished {observation; completion} ->
            (match observation.origin with
             | Runtime_native_tools.Built_in -> observe_effect_unavailable ()
             | Runtime_native_tools.Mcp_wrapper -> ());
            Host.record_raw_native_tool
              ~keeper_name
              ~raw_trace_run
              ~phase:`Finished
              observation;
            Option.iter
              (fun identity ->
                 Option.iter
                   (fun index ->
                      Option.iter (fun finish -> finish ~block_index:index
                        ~tool_call_id:(Runtime_native_tools.call_id observation) completion)
                        on_native_tool_completion;
                      Hashtbl.remove native_tool_indexes identity;
                      emit (Agent_core.Types.ContentBlockStop { index }))
                   (Hashtbl.find_opt native_tool_indexes identity))
              observation.identity
          | Runtime_antigravity.Usage_reported { conversation_id; model; num_turns; usage } ->
            (* Keyed as the completion hook keys an Antigravity turn: the
               CLI's own turn count and the identity built from it. *)
            Option.iter
              (fun report ->
                 report
                   { Keeper_client_usage_report.official_turn = num_turns
                   ; response_id = provider_turn_identity ~conversation_id ~num_turns
                   ; model
                   ; conversation_id
                   ; position
                   ; usage_scope = Runtime_usage_scope.Conversation_cumulative
                   ; count =
                       Keeper_client_usage_report.Running_count
                         (Keeper_client_usage_report.counts_of_usage
                            (api_usage_of_antigravity_usage usage)
                            ~reported:(reported_cache_usage_of_antigravity_usage usage))
                   ; vendor_total_tokens = Some usage.total_tokens
                   })
              on_usage_report
          | Runtime_antigravity.Turn_finished { text } ->
            let continuation = Keeper_official_client_text_stream.remainder text_stream ~final_text:text in
            Option.iter (fun remainder ->
              let index = match continuation, !last_text_index with
                | Some _, Some index when not (Hashtbl.mem closed_content index) -> index
                | (Some _ | None), (Some _ | None) -> fresh_text_index () in
              emit (Agent_core.Types.ContentBlockDelta
                {index; delta=Agent_core.Types.TextDelta remainder});
              stop_content index)
              (Keeper_official_client_text_stream.finish_response text_stream ~final_text:text);
            emit
              (Agent_core.Types.MessageDelta
                 { stop_reason = Some Agent_core.Types.EndTurn; usage = None });
            emit Agent_core.Types.MessageStop)
    ; on_tool_started =
        (fun ~call_id ~tool_name ~arguments ->
          Keeper_official_client_text_stream.tool_row text_stream;
          let index = !next_tool_index in
          incr next_tool_index;
          Option.iter
            (fun receipts ->
               Keeper_official_client_tool_receipts.start receipts ~call_id ~block_index:index)
            receipts;
          Hashtbl.replace tool_indexes call_id index;
          emit_mcp_block
            (Agent_core.Types.ContentBlockStart
               { index
               ; content_type = "tool_use"
               ; tool_id = Some call_id
               ; tool_name = Some tool_name
               });
          emit_mcp_block
            (Agent_core.Types.ContentBlockDelta
               { index
               ; delta =
                   Agent_core.Types.InputJsonSnapshot
                     (Yojson.Safe.to_string arguments)
               }))
    ; on_tool_finished =
        (fun ~call_id ->
          Option.iter
            (fun receipts -> Keeper_official_client_tool_receipts.finish receipts ~call_id)
            receipts;
          Option.iter
            (fun index ->
               Hashtbl.remove tool_indexes call_id;
               emit_mcp_block (Agent_core.Types.ContentBlockStop { index }))
            (Hashtbl.find_opt tool_indexes call_id))
    }
;;

let run_without_lifecycle ~on_guidance_prepared ~result_scope ~input_source ~argument_source ~official_task_reference ~composed_context ~accepts_image_input ~on_session_settled ~on_results_ready ~retained_results ~rollover_anchor ~commit_evicted_prefix ~minimal_anchor_only_latched ~rollover_eviction_active ~capacity_bytes ~observed_next_shrink_capacity_bytes ~observed_floor_capacity_bytes ~required_native_posture ~official_client_continuation ~runtime_id ~host ~configured_reasoning_effort ~turn_timeout_s ~keeper_name ~keeper_turn_id
    ~on_model_input_window_observation
    ~carried_front_seed
    ~librarian_front
    ~on_carried_front
    ~turn_start
    ~pre_tool_rejects ~base_path ~goal ~goal_blocks
    ~system_prompt ~tools ~loading_plan ~initial_messages ~model_input_projection
    ~on_transmitted_model_input ~hooks
    ~context_injector ~context ~terminal_effect_state ~event_bus ~raw_trace ~on_event
    ~effect_cell ~context_overflow_retry_safe
    ~on_official_client_tool_boundary ~on_official_client_result_handoff ~on_native_action ~on_native_tool_completion
    ~on_usage_report ~on_tool_execution ~(config : Runtime_execution.antigravity_cli) =
  on_results_ready None;
  context_overflow_retry_safe := false;
  let observe_effect_attempted () = Effect_cell.attempted effect_cell in
  let observe_effect_unavailable () = Effect_cell.unobserved effect_cell in
  match Eio_context.get_env_opt (), Eio_context.get_clock_opt () with
  | None, _ ->
    Error
      (config_error
         ~field:"eio_env"
         "Antigravity runtime requires the initialized Eio standard environment")
  | _, None ->
    Error
      (config_error
         ~field:"eio_clock"
         "Antigravity runtime requires the initialized Eio clock")
  | Some env, Some clock ->
    let* git_author_environment =
      Keeper_id.Keeper_name.of_string keeper_name
      |> Result.map Host.git_author_environment
      |> Result.map_error (config_error ~field:"keeper_name")
    in
    let hooks = Option.value hooks ~default:Agent_core.Hooks.empty in
    (* The MCP server can answer a call before init opens the message; its
       receipt waits with its held block. *)
    let receipts =
      Option.map
        (fun notify ->
           Keeper_official_client_tool_receipts.create
             ~delivery:Keeper_official_client_tool_receipts.Held_until_released
             ~notify)
        on_tool_execution
    in
    let hooks =
      match receipts with
      | Some receipts -> Keeper_official_client_tool_receipts.hooks receipts hooks
      | None -> hooks
    in
    let owner_epoch = Session_store.process_epoch () in
    let* stored_session =
      Session_store.load_reconciled_for_runtime
        ~base_path
        ~keeper_name
        ~client_kind:Antigravity
        ~runtime_id
        ~current_owner_epoch:owner_epoch
        ~required_at:(Time_compat.now ())
    in
    let* claim_plan =
      Session_store.plan_claim
        ~expected:stored_session
        ~client_kind:Antigravity
        ~runtime_id
      |> Result.map_error Session_store.core_error_of_claim_error
    in
    let superseded_rejection =
      Session_store.superseded_input_rejection
        ~expected:stored_session
        ~client_kind:Antigravity
        ~runtime_id
    in
    let minimal_anchor_only =
      match superseded_rejection with
      | Session_store.Superseding_bootstrap_floor_exceeded ->
        rollover_eviction_active := true;
        if not !minimal_anchor_only_latched
        then (
          minimal_anchor_only_latched := true;
          Log.Keeper.info ~keeper_name
            "Antigravity superseding Input_rejected(Bootstrap_floor_exceeded) with minimal anchor-only fresh start runtime=%s"
            runtime_id);
        true
      | Session_store.Superseding_effect_fenced ->
        rollover_eviction_active := true;
        Log.Keeper.info ~keeper_name
          "Antigravity superseding Input_rejected(Effect_fenced) on next turn into fresh session runtime=%s"
          runtime_id;
        !minimal_anchor_only_latched
      | Session_store.Not_superseding_input_rejection -> !minimal_anchor_only_latched
    in
    (* Before the plan is read; see the note in keeper_codex_runtime.ml. A
       moved surface has to change conversation_mode and the ordinal too, not
       just what the store writes. *)
    let* native_posture =
      Host.resolve_native_posture
        ~posture_source:
          (Runtime_native_tools.posture_source_of_required required_native_posture)
        ~base_path
        ~keeper_name
        ~client_label:"Antigravity"
        ~default:Runtime_native_tools.antigravity_default
        ~none_supported:(Runtime_execution.supports_native_none (Antigravity_cli config))
    in
    let observe_native_effect_unavailable () =
      match native_posture with
      | Runtime_native_tools.Native_full -> observe_effect_unavailable ()
      | Runtime_native_tools.Native_none | Runtime_native_tools.Native_read -> ()
    in
    let* sandbox_profile = match required_native_posture with
      | Some _ -> Ok None
      | None ->
        let* defaults =
          Keeper_types_profile.load_keeper_profile_defaults_result_for_base_path
            ~base_path keeper_name
          |> Result.map_error (fun error -> config_error ~field:"keeper.sandbox_profile"
            (Keeper_types_profile.keeper_toml_load_error_to_string error)) in
        (match defaults.sandbox_profile with
         | Some profile -> Ok (Some profile)
         | None -> Error (config_error ~field:"keeper.sandbox_profile"
             "Antigravity requires an explicit Keeper sandbox profile")) in
    let* add_dirs =
      let rec canonicalize = function
        | [] -> Ok []
        | path :: rest ->
          let* actual = Runtime_antigravity_home.canonical_workspace path
            |> Result.map_error home_error_to_core_error in
          let* rest = canonicalize rest in Ok (actual :: rest) in
      canonicalize config.add_dirs in
    let native_workspace, workspace_guidance, workspace_vars =
      match sandbox_profile with
      | Some profile when Keeper_types_profile_sandbox.tree_location_of_profile profile
          = Keeper_types_profile_sandbox.Shared_mount ->
        let path = Filename.concat base_path
            (Keeper_sandbox.host_root_rel_of_profile profile keeper_name) in
        Runtime_antigravity_home.Shared_workspace path,
        Prompt_names.keeper_antigravity_workspace_shared,
        ["host_workspace", path; "keeper_workspace", Keeper_sandbox.container_root keeper_name]
      | None | Some _ ->
        Runtime_antigravity_home.Private_workspace,
        Prompt_names.keeper_antigravity_workspace_private, [] in
    let render_guidance key vars =
      Prompt_registry.render_prompt_template key vars
      |> Result.map String.trim
      |> Result.map_error (Keeper_internal_error.guidance_preparation_unavailable
          ~field:"antigravity.native_workspace_guidance") in
    let* native_workspace_note = render_guidance workspace_guidance workspace_vars in
    let* additional_directories_label = render_guidance
        Prompt_names.keeper_antigravity_additional_directories_label [] in
    let native_workspace_note = native_workspace_note ^ " " ^ additional_directories_label ^ " " ^
      Yojson.Safe.to_string (`List (List.map (fun path -> `String path) add_dirs)) in
    let* () = on_guidance_prepared () in
    let runtime_root = Common.masc_dir_from_base_path ~base_path in
    let owner_leaf = Runtime_antigravity_home.keeper_owner_leaf
        ~keeper_name ~oauth_source:config.oauth_source in
    let* home = Runtime_antigravity_home.prepare_account ~host ~runtime_root ~owner_leaf
        ~oauth_source:config.oauth_source
      |> Result.map_error home_error_to_core_error in
    let account_home = Runtime_antigravity_home.home_dir home in
    let tool_surface_sha256 =
      Session_store.tool_surface_sha256 ~account_home ~native_posture tools
    in
    let* () = match official_client_continuation with
      | None -> Ok ()
      | Some checkpoint ->
        Keeper_official_client_session_store.validate_continuation ~checkpoint
          ~expected:stored_session ~client_kind:Antigravity ~runtime_id ~tool_surface_sha256
        |> Result.map_error (fun (_ : string) ->
          Keeper_official_client_session_refusal.core_error Keeper_official_client_session_refusal.Gate_continuation_unresumable) in
    let claim_plan =
      Session_store.reconcile_tool_surface claim_plan ~tool_surface_sha256
    in
    (* Host hooks and MASC tool invocations share one attempt ordinal, frozen
       before composition. Reconciliation may restart the vendor conversation
       at 1; its claim, usage and provider identities keep that separate ordinal.
       Hooks must not run twice to seek a fixed point in turn-dependent prompts. *)
    let hook_turn_count = claim_plan.turn_count in
    let* goal =
      match goal_blocks with
      | None -> Ok goal
      | Some blocks -> Host.text_of_blocks ~runtime_label ~field:"goal_blocks" blocks
    in
    let* () = match official_task_reference with
      | None -> Ok ()
      | Some _ ->
        (* A limit of this client alone: the lane moves on to a candidate
           that carries task references (#38402). *)
        Error (Keeper_official_client_session_refusal.core_error Keeper_official_client_session_refusal.Task_reference_unsupported) in
    let* prepared =
      Host.prepare_turn
        ~composed_context
        ~configured_reasoning_effort
        ~runtime_label
        ~keeper_name
        ~turn_count:hook_turn_count
        ~system_prompt
        ~tools
        ~initial_messages
        ~model_input_projection:None
        ~hooks:(Some hooks)
    in
    let* tool_outbox, retained_carrier =
      Keeper_official_client_retained_results.load
        ~keeper_name
        ~superseded:
          (Session_store.superseded_size_refusal
             ~expected:stored_session
             ~client_kind:Antigravity
             ~runtime_id)
        retained_results
      |> Result.map_error internal_error in
    (* Hooks may replace the system prompt or append an ordinary Nudge. Bind
       the final non-carried composition, and retain the mandatory workspace
       note after a system-prompt override. Hooks run once with the candidate
       ordinal; their output determines whether the vendor session can resume. *)
    let raw_system_prompt = prepared.system_prompt in
    let prepared = { prepared with Host.system_prompt =
      raw_system_prompt ^ "\n\n" ^ native_workspace_note } in
    (* This CLI offers no replaceable configuration channel. A vendor session
       that settled against another canonical history or base system prompt is
       superseded by a fresh one seeded from the canonical source; ephemeral
       world context remains on the existing per-turn prompt path, bridged
       official-client turns are already witnessed by this session or handed
       off on Resume via [Keeper_turn_bridge.prepend_resume_handoff], and
       verified standing System observations refresh on Resume under an
       explicit replacement notice. *)
    let snapshot_messages =
      List.filter Host.is_canonical_source_snapshot_message prepared.messages
    in
    let system_guard =
      Host.canonical_system_guard
        ~raw_system_prompt
        ~static_notes:[ native_workspace_note ]
        ~composed_context:prepared.composed_context
    in
    let snapshot_sha256 = Keeper_official_client_context_codec.canonical_source_sha256
      ~system_prompt:system_guard.guard_system_prompt
      ~messages:snapshot_messages
      ~rest:system_guard.guard_rest in
    let admission_error reason =
      Keeper_official_client_session_refusal.core_error (Session_store.gate_context_refusal reason) in
    (* A Gate continuation is bound to its original vendor session: completion
       requires that session to settle again, so a fresh one would run the
       effects and then fail. It keeps the refusal, before any dispatch. *)
    let* reconciled_plan = match official_client_continuation with
      | Some _ when Option.is_some claim_plan.previous_settlement ->
        Session_store.validate_unchanged_context ~expected:stored_session ~snapshot_sha256
        |> Result.map (fun () -> claim_plan)
        |> Result.map_error admission_error
      | Some _ | None ->
        Ok (Session_store.reconcile_context claim_plan ~expected:stored_session ~snapshot_sha256) in
    (match claim_plan.previous_settlement, reconciled_plan.previous_settlement with
     | Some { session_id; _ }, None ->
       Log.Keeper.info
         "antigravity: keeper=%s vendor session %s did not settle against the current canonical history and system prompt; starting a fresh session"
         keeper_name session_id
     | Some _, Some _ | None, (Some _ | None) -> ());
    let claim_plan = reconciled_plan in
    let conversation_mode =
      match claim_plan.previous_settlement with
      | None -> Runtime_antigravity.Start
      | Some { session_id; _ } ->
        Runtime_antigravity.Resume { conversation_id = session_id }
    in
    let is_resume = Option.is_some claim_plan.previous_settlement in
    let turn_count = claim_plan.turn_count in
    let* () =
      match prepared.reasoning_effort with
      | None -> Ok ()
      | Some _ when Option.is_some config.effort ->
        Error
          (config_error
             ~field:"reasoning_effort"
             "Antigravity effort has two configured owners")
      | Some _ ->
        Error
          (config_error
             ~field:"reasoning_effort"
             "Antigravity effort must be declared by its runtime provider")
    in
    let* prepared =
      let observed callback = if is_resume then None else callback in
      let argument_projection =
        if is_resume
        then None
        else
          Option.bind argument_source (fun source ->
            Host.argument_projection source ~tools:prepared.tools ~history_prefix:[])
      in
      let project =
        model_input_projection_for_capacity
          ~input_source
          ?argument_projection
          ~conversation_mode
          ~rollover_anchor:!rollover_anchor
          ~commit_evicted_prefix
          ~minimal_anchor_only
          ~capacity_bytes
          ~observed_next_shrink_capacity_bytes
          ~observed_floor_capacity_bytes
          ?on_model_input_window_observation:(observed on_model_input_window_observation)
          ?carried_front_seed
          ?librarian_front
          ?on_carried_front:(observed on_carried_front)
          ~turn_start
          ~base_path
          ~keeper_name
          ~runtime_id
          model_input_projection
      in
      let* messages =
        try project prepared.messages with
        | Eio.Cancel.Cancelled _ as exn -> raise exn
        | exn when Keeper_operator_interrupt.is_operator_interrupt exn -> raise exn
        | exn ->
          Error
            (Host.internal_error
               (runtime_label
                ^ " runtime model input projection raised: "
                ^ Printexc.to_string exn))
      in
      Ok { prepared with messages }
    in
    (* Original returned results are not history. A range shrink or caller
       projection cannot erase them before a completed consumer ACKs them. *)
    let prepared = {prepared with Host.messages = prepared.messages
      @ Option.to_list (Keeper_client_tool_outbox.carrier_message retained_carrier)} in
    (* [Host.framed_prompt_for_turn] renders [prepared.system_prompt] as the
       system-instructions section; [Host.prepare_turn] has already refused a
       blank one, so the section is always present on a start (#33165). *)
    (* This is the prepared attribution, not transmission evidence. The
       runtime emits it only after writing the complete prompt to the CLI. *)
    let report_transmitted_input () =
      on_transmitted_model_input
        (if is_resume
         then Host.Held_by_client_session
         else Host.Whole_input_transmitted prepared.messages)
    in
    let composed_context = prepared.composed_context in
    let goal =
      match conversation_mode with
      | Runtime_antigravity.Start -> goal
      | Runtime_antigravity.Resume { conversation_id } ->
        Keeper_turn_bridge.prepend_resume_handoff
          ~input_source
          ~base_path
          ~keeper_name
          ~client_kind:Keeper_semantic_execution.Antigravity
          ~runtime_id
          ~session_id:conversation_id
          ~goal
    in
    (* Reuse standing-context digests settled by the resumed conversation so
       unchanged carried blocks are not resent on every resume turn. Standing
       System observations still refresh whenever [resume_system_notice] is
       present ({!Host.framed_prompt_for_turn}). *)
    let previously_held =
      Session_store.held_context_for_resume claim_plan ~expected:stored_session
    in
    let held_context =
      if is_resume
      then
        held_context_for_resume_turn
          ~resume_system_notice:system_guard.resume_system_notice
          ~previously_held
          ~goal
          ~turn_observation:prepared.turn_observation
          ?composed_context
          prepared.messages
      else
        Host.start_held_context
          ~turn_observation:prepared.turn_observation
          ?composed_context
          prepared.messages
    in
    let context_frontier : Session_store.context_frontier =
      { message_count = List.length snapshot_messages
      ; delivery = Canonical_source_guard { snapshot_sha256 }
      ; acknowledged_turn = None
      ; held_context
      }
    in
    let* prompt =
      Host.framed_prompt_for_turn ?composed_context
        ?resume_system_notice:system_guard.resume_system_notice
        ~held:previously_held
        ~delivery:(if is_resume then Host.Framed_resume
       else Host.Framed_start { started_at = Time_compat.now () })
        ~goal prepared
    in
    (* Recording the half this process controls, mirroring the Codex and
       Claude Code composition lines: an oversized prompt was invisible until
       the client's own log showed promptLength=11,386,764 (2026-08-14). *)
    Log.Keeper.info
      ~keeper_name
      "%s turn composition: mode=%s prompt_bytes=%d system_prompt_bytes=%d \
       goal_bytes=%d"
      runtime_label
      (if is_resume then "resume" else "start")
      (String.length prompt)
      (String.length prepared.system_prompt)
      (String.length goal);
    (* Measurement for the held-set decision: the same blocks with the same
       digest on consecutive resumes are what a held set would skip. *)
    if is_resume
    then
      Log.Keeper.info
        ~keeper_name
        "%s resume carried contexts: %s"
        runtime_label
        (Host.carried_summaries ~turn_observation:prepared.turn_observation
           ?composed_context prepared.messages
         |> List.map (fun (item : Host.carried_summary) ->
           Printf.sprintf
             "%s bytes=%d sha=%s%s"
             item.label
             item.bytes
             item.sha256_prefix
             (if item.resent_every_resume then " always_resent" else ""))
         |> String.concat "; ");
    let terminal_error = ref None in
    let* () =
      match native_workspace, sandbox_profile with
      | Runtime_antigravity_home.Shared_workspace _, Some profile ->
        (try
           (* See host_root_rel_of_profile above: only directory creation is needed here. *)
           ignore (Keeper_alerting_path.ensure_sandbox_bundle_for_profile
             ~config:(Workspace.default_config base_path) ~name:keeper_name
             ~sandbox_profile:profile : string list);
           Ok ()
         with
         | Sys_error detail -> Error (config_error ~field:"native_workspace" detail)
         | Unix.Unix_error (error, _, _) ->
           Error (config_error ~field:"native_workspace" (Unix.error_message error)))
      | (Runtime_antigravity_home.Shared_workspace _, None)
      | (Runtime_antigravity_home.Private_workspace, _) -> Ok () in
    let* native_cwd = Eio_guard.run_in_systhread ~label:"antigravity-native-workspace" (fun () ->
        Runtime_antigravity_home.prepare_native_workspace home ~workspace:native_workspace)
      |> Result.map_error home_error_to_core_error in
    (* Only the states that changed something or explain a later stall are
       worth a line; [Present] is every turn after the first. *)
    (match Runtime_antigravity_home.keychain_state home with
     | Runtime_antigravity_home.Present | Runtime_antigravity_home.Unsupported -> ()
     | Runtime_antigravity_home.Provisioned ->
       Log.Keeper.info
         ~keeper_name
         "%s login keychain provisioned for the isolated HOME"
         runtime_label
     | Runtime_antigravity_home.Failed _ as state ->
       Log.Keeper.warn
         ~keeper_name
         "%s login keychain unavailable (%s) — a token refresh will stall ~5s \
          and may raise an operator dialog"
         runtime_label
         (Runtime_antigravity_home.keychain_state_to_string state));
    let client_config : Runtime_antigravity.config =
      { cli_path = config.cli_path
      ; cwd = native_cwd
      ; add_dirs
      ; model = config.model
      ; agent = config.agent
      ; effort = config.effort
      ; (* Permission rules enforce read/full. Plan is an instruction mode;
           Accept_edits suppresses diff review only for admitted Yolo turns.
           The official client's host sandbox remains enabled in both. *)
        execution_mode =
          (match native_posture with
           | Runtime_native_tools.Native_full -> Runtime_antigravity.Accept_edits
           | Runtime_native_tools.Native_none | Runtime_native_tools.Native_read
             -> Runtime_antigravity.Plan)
      ; sandbox = true
      ; disable_slash_commands = true
      ; admission_timeout_s = config.timeout_s
      ; timeout_s = Runtime_inference.turn_timeout_s_of_declared ~default:config.timeout_s turn_timeout_s
      (* A keeper turn is a conversation, not a schema contract: nothing
         downstream parses its text against a domain schema. *)
      ; output_schema = None
      ; git_author_environment
      }
    in
    let* () =
      Runtime_antigravity.validate_turn
        ~conversation_mode
        client_config
        ~prompt
      |> Result.map_error runtime_error_to_core_error
    in
    let raw_trace_run =
      Host.start_raw_trace
        ~keeper_name
        ~raw_trace
        ~prompt
        ~model:config.model
        ?reasoning_effort:
          (Option.map
             (function
               | Runtime_antigravity.Low -> "low"
               | Runtime_antigravity.Medium -> "medium"
               | Runtime_antigravity.High -> "high"
               | Runtime_antigravity.Xhigh -> "xhigh")
             config.effort)
        ()
    in
    let* (dynamic_tools, result_producer) =
      Host.dynamic_tools
        ~result_scope:(Some result_scope)
        ~base_path
        ~arrived_stimuli:(Host.arrived_stimuli_of_input_source input_source)
        ~content_transport:Runtime_official_client_tool.Mcp
        ~accepts_image_input
        (* These lanes drive a provider CLI that has no place to show an
           operator prompt mid-turn, so a decision asking for one is rejected
           rather than admitted. *)
        ~tool_approval:None
        ~runtime_label
        ~keeper_name
        ~turn_count:hook_turn_count
        ~tools:prepared.tools
        ~loading_plan
        ~hooks
        ~event_bus
        ~context_injector
        ~context
        ~terminal_effect_state
        ~terminal_error
        ~pre_tool_rejects
        ~raw_trace_run
        ?on_tool_boundary:on_official_client_tool_boundary
        ~on_result_handoff:on_official_client_result_handoff
        ()
      |> Result.map_error (fun error ->
        Host.finish_raw_error ~keeper_name raw_trace_run error;
        error)
    in
    let produced_results = ref None in
    let close_delivery_frontier () =
      if Option.is_none !produced_results then
        produced_results := Option.map Keeper_client_tool_outbox.close_delivery_frontier result_producer
    in
    let natural_completion = ref false in
    let dynamic_tools =
      List.map
        (Keeper_official_client_attempt.fence_effect_capable_call ~observe_effect_attempted)
        dynamic_tools
    in
    let* claimed_session =
      match
        Session_store.claim_with_context_frontier
          ~context_frontier:(Some context_frontier)
          ~base_path
          ~keeper_name
          ~expected:stored_session
          ~client_kind:Antigravity
          ~owner_epoch
          ~runtime_id
          ~tool_surface_sha256
          ~updated_at:(Time_compat.now ())
      with
      | Ok session -> Ok session
      | Error detail ->
        let error = internal_error ("Antigravity session claim failed: " ^ detail) in
        Host.finish_raw_error ~keeper_name raw_trace_run error;
        Error error
    in
    let session_state = ref claimed_session in
    let recovery_failure = ref Session_store.Transport_interrupted in
    let update_session label transition =
      match transition !session_state with
      | Ok next ->
        session_state := next;
        Ok ()
      | Error detail ->
        recovery_failure := Session_store.State_persistence_failed;
        Error (Printf.sprintf "Antigravity session %s failed: %s" label detail)
    in
    let require_recovery detail =
      match !session_state with
      | { Session_store.phase = (Ready | Settled _ | Recovery_required _); _ } ->
        Ok ()
      | { Session_store.phase =
            ( Session_store.Start _
            | Session_store.Active _
            | Session_store.Turn_inflight _ )
        ; _
        } as expected ->
        Session_store.require_recovery
          ~base_path
          ~keeper_name
          ~expected
          ~failure:!recovery_failure
          ~detail
          ~required_at:(Time_compat.now ())
        |> Result.map (fun recovery -> session_state := recovery)
    in
    let settle_failed_claim detail =
      match Session_store.failure_disposition !recovery_failure with
      | Transient ->
        (match !session_state with
         | { phase = (Ready | Settled _ | Recovery_required _); _ } -> Ok ()
         | { phase =
               ( Session_store.Start _
               | Session_store.Active _
               | Session_store.Turn_inflight _ )
           ; _
           } as expected ->
           Session_store.release_transient
             ~base_path
             ~keeper_name
             ~expected
             ~failure:!recovery_failure
             ~released_at:(Time_compat.now ())
           |> Result.map (fun released -> session_state := released))
      | Ambiguous | Fatal -> require_recovery detail
    in
    let process_mgr = (Posix_spawn_process_mgr.foreground_mgr ~clock
      ~grace_seconds:Process_eio.child_exit_grace_seconds) in
    let process_cwd = Eio.Path.(Eio.Stdenv.fs env / native_cwd) in
    let started_at = Time_compat.now () in
      let stream =
        stream_projection ?on_native_tool_completion ~keeper_name ~raw_trace_run ~turn_count ~on_native_action
          ~on_usage_report
          ~observe_effect_unavailable:observe_native_effect_unavailable
          ~receipts
          ~position:
            (match conversation_mode with
             | Runtime_antigravity.Start -> Keeper_usage_resolution.Fresh
             | Runtime_antigravity.Resume _ -> Keeper_usage_resolution.Resumed)
          on_event
      in
    let settle_host_stop stop =
      match (!session_state).Session_store.phase with
      | Turn_inflight { session_id; turn_id; _ } ->
        let turn_id =
          Option.value
            turn_id
            ~default:(provider_turn_identity ~conversation_id:session_id ~num_turns:turn_count)
        in
        let* () =
          match turn_id, (!session_state).phase with
          | turn_id, Turn_inflight { turn_id = None; _ } ->
            update_session "host-stop turn identity transition" (fun expected ->
              Session_store.mark_turn_started
                ~base_path
                ~keeper_name
                ~expected
                ~session_id
                ~turn_id
                ~turn_count
                ~updated_at:(Time_compat.now ()))
            |> Result.map_error internal_error
          | _, Turn_inflight { turn_id = Some _; _ } -> Ok ()
          (* The phase carries six constructors and the entry guard admits
             three, so this arm is reachable by [Start] and [Active] as well as
             by anything a concurrent transition leaves behind. It was
             [assert false]: a claim of unreachability the compiler cannot
             check, in a chain that already returns [Error]. Returning one
             loses nothing the assert provided and does not take the process
             with it -- masc#28983's shape, where a wildcard promise became an
             Assert_failure at run time. *)
          | ( _
            , (( Session_store.Ready
               | Session_store.Start _
               | Session_store.Active _
               | Session_store.Recovery_required _
               | Session_store.Settled _ ) as other) ) ->
            let phase_name =
              match other with
              | Session_store.Ready -> "Ready"
              | Session_store.Start _ -> "Start"
              | Session_store.Active _ -> "Active"
              | Session_store.Turn_inflight _ -> "Turn_inflight"
              | Session_store.Recovery_required _ -> "Recovery_required"
              | Session_store.Settled _ -> "Settled"
            in
            Error
              (internal_error
                 (Printf.sprintf
                    "host-stop turn identity: expected Turn_inflight, phase is %s"
                    phase_name))
        in
        let projected =
          Host.host_stop_result
            ~keeper_name
            ?keeper_turn_id
            ~runtime_id
            ~model:config.model
            ~session_id
            ~turn_id
            ~provider_turn_ordinal:hook_turn_count
            ~turns_used:turn_count
            ~latency_ms:
              (Some (Int.of_float ((Time_compat.now () -. started_at) *. 1000.0)))
              (* The antigravity stream's counts are read only from its
                 terminal frame, which a host stop precedes, so no request's
                 occupancy is known here. *)
            ~request_context:None
            stop
        in
        let* () =
          match projected with
          | Error _ -> Ok ()
          | Ok result ->
            Host.invoke_turn_completion_hooks
              ~runtime_label
              ~keeper_name
              ~turn_count:hook_turn_count
              ~hooks
              result.response
        in
        recovery_failure := Session_store.State_persistence_failed;
        let* settled =
          Session_store.settle
            ~base_path
            ~keeper_name
            ~expected:!session_state
            ~session_id
            ~turn_id
            ~updated_at:(Time_compat.now ())
          |> Result.map_error (fun detail ->
            internal_error ("Antigravity host-stop settlement failed: " ^ detail))
        in
        session_state := settled;
           on_session_settled settled;
        projected
      | Ready | Start _ | Active _ | Recovery_required _ | Settled _ ->
        Error
          (internal_error
             "Antigravity host stop arrived without an admitted provider turn")
    in
    let run_client () =
      (* Only the successful session owner may change an active generation's
         native permissions. Rejected concurrent planners never reach here. *)
      let* _native_cwd = Eio_guard.run_in_systhread ~label:"antigravity-native-policy" (fun () ->
          let* cwd = Runtime_antigravity_home.prepare_native_tools home
            ~posture:native_posture ~workspace:native_workspace ~additional_workspaces:add_dirs in
          let* () = Runtime_antigravity_home.prepare_read_hook home
            ~posture:native_posture ~cwd ~additional_workspaces:add_dirs in
          Ok cwd)
        |> Result.map_error (fun error ->
             recovery_failure := Session_store.Pre_dispatch_failed;
             home_error_to_core_error error) in
      let cleanup_error = ref None in
      let turn_result =
        Eio.Switch.run (fun sw ->
          Eio.Switch.on_release sw (fun () ->
            match Eio.Cancel.protect (fun () -> Runtime_antigravity_home.clear_mcp_config home) with
            | Ok () -> ()
            | Error error -> cleanup_error := Some error);
          let bridge =
            Runtime_official_client_mcp_http.start
              ~sw
              ~net:(Eio.Stdenv.net env)
              ~secure_random:(Eio.Stdenv.secure_random env)
              ~server_name:Runtime_antigravity_home.mcp_server_name
              ~tool_specs:(fun () -> List.map tool_spec dynamic_tools)
              ~tool_execution_mode:(fun ~name ~arguments ->
                find_tool dynamic_tools name |> Option.map (fun (tool : Host.dynamic_tool) ->
                  tool.execution_mode arguments))
              ~call_tool:(fun ~name ~call_id ~arguments ->
                find_tool dynamic_tools name
                |> Option.map (fun (tool : Host.dynamic_tool) ->
                  stream.on_tool_started ~call_id ~tool_name:name ~arguments;
                  Fun.protect
                    ~finally:(fun () -> stream.on_tool_finished ~call_id)
                    (fun () ->
                      let result = tool.call ~call_id arguments in
                      let on_response_sent =
                        Runtime_official_client_tool.response_observer Mcp result in
                      { Runtime_official_client_mcp_http.outcome = tool_result result
                      ; stop = result.abort_turn
                      ; after_response_sent = (fun () ->
                          Runtime_official_client_tool.notify_response_sent on_response_sent)
                      })))
              ()
          in
          let* () =
            Runtime_antigravity_home.publish_mcp_config
              home
              (Runtime_official_client_mcp_http.mcp_config_json bridge)
            |> Result.map_error (fun error ->
              recovery_failure := Session_store.State_persistence_failed;
              home_error_to_core_error error)
          in
          (* A turn the runtime completed as the abort arrived is a
             completed turn: its answer stands and the abort is moot. *)
          match
            Watched_work.run
              (fun () ->
                 `Runtime
                   (Runtime_antigravity.run_turn
                      ~conversation_mode
                      ~home_dir:(Runtime_antigravity_home.home_dir home)
                      ~host
                      ~mgr:process_mgr
                      ~clock
                      ~cwd:process_cwd
                      ~on_conversation_ready:(fun ~conversation_id ->
                        (* A validated admission permits native effects that
                           the CLI need not report before exiting or timing out. *)
                        observe_native_effect_unavailable ();
                        let* () =
                          update_session "active transition" (fun expected ->
                            Session_store.mark_active
                              ~base_path
                              ~keeper_name
                              ~expected
                              ~session_id:conversation_id
                              ~updated_at:(Time_compat.now ()))
                        in
                        update_session "turn-starting transition" (fun expected ->
                          Session_store.mark_turn_starting
                            ~base_path
                            ~keeper_name
                            ~expected
                            ~session_id:conversation_id
                            ~updated_at:(Time_compat.now ())))
                      ~on_prompt_sent:report_transmitted_input
                      ~on_terminal_received:close_delivery_frontier
                      ~on_stream_event:stream.on_runtime_event
                      client_config
                      ~prompt))
              ~watcher:(fun () -> `Abort (Runtime_official_client_mcp_http.await_host_stop bridge))
          with
          | `Runtime client_result ->
            client_result
            |> Result.map (fun turn -> `Completed turn)
            |> Result.map_error (fun error ->
              let mcp_effect_attempted =
                Effect_cell.read effect_cell
                = Keeper_provider_attempt_effect.Effect_attempted
              in
              let error =
                match error with
                | Runtime_antigravity.Context_window_exceeded
                    ({ tool_effect_attempted = false; _ } as overflow)
                  when mcp_effect_attempted ->
                  Runtime_antigravity.Context_window_exceeded
                    { overflow with tool_effect_attempted = true }
                | Runtime_antigravity.Context_window_exceeded _
                | Runtime_antigravity.Invalid_config _
                | Runtime_antigravity.Spawn_refused _
                | Runtime_antigravity.Spawn_capacity_busy _
                | Runtime_antigravity.Protocol_error _
                | Runtime_antigravity.State_callback_failed _
                | Runtime_antigravity.Turn_failed _
                | Runtime_antigravity.Result_not_completed _
                | Runtime_antigravity.Actions_denied _
                | Runtime_antigravity.Process_exited _
                | Runtime_antigravity.Unhandled_exception _
                | Runtime_antigravity.Child_fd_ceiling_exceeded _
                | Runtime_antigravity.Timeout _
                | Runtime_antigravity.Message_over_client_limit _ -> error
              in
              context_overflow_retry_safe :=
                (match conversation_mode, official_client_continuation, error with
                 | Runtime_antigravity.Resume _, Some _, _ -> false
                 | ( (Runtime_antigravity.Start | Runtime_antigravity.Resume _)
                   , (Some _ | None)
                   , Runtime_antigravity.Context_window_exceeded
                       { tool_effect_attempted = false; response_emitted = false; _ } ) ->
                   true
                 | ( (Runtime_antigravity.Start | Runtime_antigravity.Resume _)
                   , (Some _ | None)
                   , ( Runtime_antigravity.Context_window_exceeded _
                     | Runtime_antigravity.Invalid_config _
                     | Runtime_antigravity.Spawn_refused _
                     | Runtime_antigravity.Spawn_capacity_busy _
                     | Runtime_antigravity.Protocol_error _
                     | Runtime_antigravity.State_callback_failed _
                     | Runtime_antigravity.Turn_failed _
                     | Runtime_antigravity.Result_not_completed _
                     | Runtime_antigravity.Actions_denied _
                     | Runtime_antigravity.Process_exited _
                     | Runtime_antigravity.Unhandled_exception _
                     | Runtime_antigravity.Child_fd_ceiling_exceeded _
                     | Runtime_antigravity.Timeout _
                     | Runtime_antigravity.Message_over_client_limit _ ) ) -> false);
              (match error with
               | Runtime_antigravity.Context_window_exceeded
                   { tool_effect_attempted = false; response_emitted = false; _ } ->
                 Effect_cell.quiet effect_cell
               | Runtime_antigravity.Context_window_exceeded _
               | Runtime_antigravity.Invalid_config _
               | Runtime_antigravity.Spawn_refused _
               | Runtime_antigravity.Spawn_capacity_busy _
               | Runtime_antigravity.Protocol_error _
               | Runtime_antigravity.State_callback_failed _
               | Runtime_antigravity.Turn_failed _
               | Runtime_antigravity.Result_not_completed _
               | Runtime_antigravity.Actions_denied _
               | Runtime_antigravity.Process_exited _
               | Runtime_antigravity.Unhandled_exception _
               | Runtime_antigravity.Child_fd_ceiling_exceeded _
               | Runtime_antigravity.Timeout _
               | Runtime_antigravity.Message_over_client_limit _ -> ());
              recovery_failure :=
                recovery_failure_of_attempt
                  ~conversation_mode
                  ~gate_continuation:(Option.is_some official_client_continuation)
                  error;
              runtime_error_to_core_error error)
          | `Abort stop -> Ok (`Stopped stop))
      in
      match !cleanup_error with
      | None -> turn_result
      | Some error ->
        recovery_failure := Session_store.State_persistence_failed;
        Error (home_error_to_core_error error)
    in
    let settle_cancellation exn =
      let backtrace = Printexc.get_raw_backtrace () in
      recovery_failure
        := (if Keeper_owner_signals.is_owner_cancel_reason exn then
              Session_store.Owner_stopped_turn
            else Session_store.Transport_interrupted);
      let detail = "Antigravity turn cancelled: " ^ Printexc.to_string exn in
      (match Eio.Cancel.protect (fun () -> settle_failed_claim detail) with
       | Ok () -> ()
       | Error recovery_detail ->
         Log.Keeper.error
           ~keeper_name
           "Antigravity cancellation recovery persistence failed: %s"
           recovery_detail);
      Eio.Cancel.protect (fun () ->
        Host.finish_raw_error ~keeper_name raw_trace_run (internal_error detail));
      Printexc.raise_with_backtrace exn backtrace
    in
    let settle_unexpected_exception exn =
      let backtrace = Printexc.get_raw_backtrace () in
      (match Session_store.failure_disposition !recovery_failure with
       | Transient -> recovery_failure := Session_store.Transport_interrupted
       | Ambiguous | Fatal -> ());
      let detail = "Antigravity turn raised unexpected exception: " ^ Printexc.to_string exn in
      (match Eio.Cancel.protect (fun () -> settle_failed_claim detail) with
       | Ok () -> ()
       | Error recovery_detail ->
         Log.Keeper.error
           ~keeper_name
           "Antigravity unexpected-exception recovery persistence failed: %s"
           recovery_detail);
      Eio.Cancel.protect (fun () ->
        Host.finish_raw_error ~keeper_name raw_trace_run (internal_error detail));
      Printexc.raise_with_backtrace exn backtrace
    in
    let turn_result =
      try
        match run_client () with
        | Error error -> Error error
        | Ok (`Stopped stop) ->
          recovery_failure := Session_store.Host_hook_failed;
          (match stop, !terminal_error with
           | Host.Terminal_tool_boundary _, _
          when Option.is_some on_official_client_tool_boundary -> settle_host_stop stop
           | Host.Terminal_tool_boundary _, Some detail ->
             Error (internal_error detail)
           | Host.Terminal_tool_boundary _, None ->
             settle_host_stop stop)
        | Ok (`Completed turn) ->
          natural_completion := true;
          recovery_failure := Session_store.Protocol_failed;
          (match turn.trajectory_error with
           | None -> ()
           | Some detail ->
             Log.Keeper.warn
               ~keeper_name
               "antigravity turn completed with %d tool error step(s); last step error: %s"
               turn.tool_errors
               detail);
          let turn_id =
            provider_turn_identity
              ~conversation_id:turn.conversation_id
              ~num_turns:turn.num_turns
          in
          let* () =
            update_session "turn identity transition" (fun expected ->
              Session_store.mark_turn_started
                ~base_path
                ~keeper_name
                ~expected
                ~session_id:turn.conversation_id
                ~turn_id
                ~turn_count:turn.num_turns
                ~updated_at:(Time_compat.now ()))
            |> Result.map_error internal_error
          in
          recovery_failure := Session_store.Host_hook_failed;
          let* () =
            match !terminal_error with
            | None -> Ok ()
            | Some detail -> Error (internal_error detail)
          in
          let latency_ms = Int.of_float ((Time_compat.now () -. started_at) *. 1000.0) in
          let usage = api_usage_of_antigravity_usage turn.usage in
          let response =
            { Agent_core.Types.id = turn_id
            ; model = turn.model
            ; unreadable_tool_uses = []
            ; stop_reason = EndTurn
            ; content = [ Text turn.text ]
            ; usage = Some usage
            ; telemetry =
                Some
                  { Agent_core.Types.default_inference_telemetry with
                    request_latency_ms = Some latency_ms
                  ; canonical_model_id = Some turn.model
                  ; reported_cache_usage =
                      Some (reported_cache_usage_of_antigravity_usage turn.usage)
                  }
            }
          in
          let* () =
            Host.invoke_turn_completion_hooks
              ~runtime_label
              ~keeper_name
              ~turn_count:hook_turn_count
              ~hooks
              response
          in
          recovery_failure := Session_store.State_persistence_failed;
          let* () =
            Session_store.settle
              ~base_path
              ~keeper_name
              ~expected:!session_state
              ~session_id:turn.conversation_id
              ~turn_id
              ~updated_at:(Time_compat.now ())
            |> Result.map (fun settled -> session_state := settled; on_session_settled settled)
            |> Result.map_error (fun detail ->
              internal_error ("Antigravity session settlement failed: " ^ detail))
          in
          let capture =
            Runtime_observation.create_attempt_capture
              ~runtime_id ~keeper_name ?turn_id:keeper_turn_id ()
          in
          Runtime_observation.record_attempt_terminal
            capture
            ~model_id:turn.model
            ~latency_ms:(Some latency_ms)
            ~error:None;
          let runtime_observation =
            Runtime_observation.runtime_observation_of_capture
              ~selected_model:(Some turn.model)
              ~capture
              ~attempt_details_source:"antigravity_cli"
              ~agent_core_internal_runtime_allowed:false
              ~usage_scope:Runtime_usage_scope.Conversation_cumulative
              ()
          in
          Ok
            { Runtime_agent.response
            ; checkpoint = None
            ; session_id = turn.conversation_id
            ; session_resumed = Some turn.resumed
            ; turns = turn.num_turns
            ; trace_ref = None
            ; run_validation = None
            ; runtime_observation = Some runtime_observation
            ; cooperative_boundary = None
            ; stop_reason = Completed { provider_turn_ordinal = hook_turn_count }
            }
      with
      (* A stop the owner raised is not an ambiguity: it knows the turn did
         not finish and why. Only an unexplained cancellation needs an
         operator to adjudicate what the transport left behind (#28012). *)
      | Eio.Cancel.Cancelled _ as exn -> settle_cancellation exn
      | exn when Keeper_owner_signals.is_owner_cancel_reason exn ->
        settle_cancellation exn
      | (Out_of_memory | Stack_overflow | Sys.Break) as exn -> raise exn
      | exn -> settle_unexpected_exception exn
    in
    let turn_result =
      let* result = turn_result in
      let produced = if !natural_completion then Option.to_list !produced_results else [] in
      on_results_ready (Some (Keeper_client_tool_outbox.pending_consumption (tool_outbox :: produced)));
      Ok result
    in
    match turn_result with
    | Ok result -> Ok (Host.finish_raw_success ~keeper_name raw_trace_run result)
    | Error original_error ->
      let original_detail = Agent_core.Error.to_string original_error in
      let final_error =
        match Eio.Cancel.protect (fun () -> settle_failed_claim original_detail) with
        | Ok () -> original_error
        | Error recovery_detail ->
          internal_error
            (Printf.sprintf
               "Antigravity turn failed and recovery persistence also failed: original=%s recovery=%s"
               original_detail
               recovery_detail)
      in
      Eio.Cancel.protect (fun () ->
        Host.finish_raw_error ~keeper_name raw_trace_run final_error);
      Error final_error
;;

let run ?(on_guidance_prepared = fun () -> Ok ()) ~input_source ?argument_source ?on_memory_capacity_refusal ?official_task_reference ?composed_context ~accepts_image_input ?required_native_posture ?official_client_continuation ~runtime_id ~host ~configured_reasoning_effort ~turn_timeout_s ~keeper_name ?keeper_turn_id ~pre_tool_rejects ~base_path ~outbox_viewer ~read_retained_media ~goal ~goal_blocks ~system_prompt
    ~tools ?(loading_plan = Keeper_official_client_host.All_on_demand) ~initial_messages ~model_input_projection
    ~on_transmitted_model_input ~hooks ~context_injector
    ~context
    ?(terminal_effect_state = fun () -> Keeper_tools_agent_core.Terminal_effect_open)
    ?on_model_input_window_observation
    ?carried_front_seed
    ?librarian_front
    ?on_carried_front
    ~turn_start
    ?on_official_client_tool_boundary
    ?(on_official_client_result_handoff = fun ~invocation:_ ~content:_ -> ())
    ?on_native_tool_completion
    ?on_native_action
    ?on_usage_report
    ?on_tool_execution
    ~event_bus ~raw_trace ~on_event ~config () =
  let observed_next_shrink_capacity_bytes = ref None in
  let observed_floor_capacity_bytes = ref None in
  let context_overflow_retry_safe = ref false in
  let rollover_anchor = ref (load_compaction_anchor ~base_path ~keeper_name) in
  let minimal_anchor_only_latched = ref false in
  let rollover_eviction_active = ref false in
  let committed_evicted_atoms = ref 0 in
  let shrink_trigger =
    ref (Keeper_compaction.Provider_context_overflow { provider_limit_tokens = None })
  in
  let commit_evicted_prefix ~dropped_atoms offered_messages =
    if !rollover_eviction_active && dropped_atoms > !committed_evicted_atoms
    then (
      match
        commit_compaction_anchor_for_messages
          ~base_path ~keeper_name ~trigger:!shrink_trigger ~prefix:dropped_atoms
          offered_messages
      with
      | Some anchor ->
        committed_evicted_atoms := dropped_atoms;
        rollover_anchor := Some anchor;
        Some anchor
      | None -> !rollover_anchor)
    else !rollover_anchor
  in
  let retained_results =
    Keeper_client_tool_outbox.run_carrier ~base_path ~keeper_name
      ~artifact_reader_available:
        (Result.is_ok (Keeper_recovery_transmission.require_reader tools))
      ~viewer:outbox_viewer ~read_media:read_retained_media
  in
  let on_memory_capacity_refusal =
    Keeper_client_tool_outbox.run_carrier_reprojection retained_results
      ~then_:
        (Option.value on_memory_capacity_refusal
           ~default:(fun ~refusal:_ -> Ok Keeper_memory_delivery_reprojection.Unchanged))
  in
  Keeper_official_client_attempt.run ~event_bus ~keeper_name
    (fun ~result_scope
         { Keeper_official_client_attempt.on_session_settled; on_results_ready; effect_cell; _ } ->
      Keeper_turn_driver_try_provider.context_overflow_shrink_sequence
        ~on_memory_capacity_refusal
        ~on_memory_retry:(fun () ->
          resolve_input_rejected_for_shrink_retry ~base_path ~keeper_name ~runtime_id ())
        ~starting_capacity:unbounded_model_input_capacity_bytes
        ~same_run_retry_authorized:(fun () ->
          (match input_source with
           | Keeper_request_source.Completion_review -> false
           | Keeper_request_source.Keeper_history _ -> !context_overflow_retry_safe)
          && Effect_cell.read effect_cell
             <> Keeper_provider_attempt_effect.Effect_attempted)
        ~shrink_capacity:(fun ~capacity ~default_capacity:_ ->
          Option.value !observed_next_shrink_capacity_bytes ~default:capacity)
        ~final_shrink_capacity:(fun ~capacity:_ -> !observed_floor_capacity_bytes)
        ~shrink_admits_history:(fun ~capacity:_ -> true)
        ~on_shrink_retry:
          (fun ~shrink_attempt ~previous_capacity:previous_capacity_bytes ~capacity:capacity_bytes ->
            resolve_input_rejected_for_shrink_retry
              ~base_path ~keeper_name ~runtime_id ();
            rollover_eviction_active := true;
            shrink_trigger :=
              if capacity_bytes < unbounded_model_input_capacity_bytes / 2
              then
                let observed_bytes =
                  if previous_capacity_bytes = unbounded_model_input_capacity_bytes
                  then min max_int (capacity_bytes * 2)
                  else previous_capacity_bytes
                in
                Keeper_compaction.Explicit_hard_limit { capacity_bytes; observed_bytes }
              else
                Keeper_compaction.Provider_context_overflow { provider_limit_tokens = None };
            Log.Keeper.warn
              ~keeper_name
              "Antigravity typed context overflow; shrinking provider-bound history: attempt=%d previous_capacity_bytes=%d capacity_bytes=%d"
              shrink_attempt
              previous_capacity_bytes
              capacity_bytes)
        ~attempt:(fun ~capacity:capacity_bytes ->
          run_without_lifecycle ~on_guidance_prepared ~result_scope ~input_source ~argument_source ~official_task_reference ~composed_context ~accepts_image_input ~on_session_settled ~on_results_ready ~retained_results ~rollover_anchor ~commit_evicted_prefix ~minimal_anchor_only_latched ~rollover_eviction_active ~capacity_bytes ~observed_next_shrink_capacity_bytes ~observed_floor_capacity_bytes ~official_client_continuation
            ~required_native_posture
            ~runtime_id
            ~host
            ~configured_reasoning_effort
            ~turn_timeout_s
            ~keeper_name
            ~keeper_turn_id
            ~on_model_input_window_observation
            ~carried_front_seed
            ~librarian_front
            ~on_carried_front
            ~turn_start
            ~pre_tool_rejects
            ~base_path
            ~goal
            ~goal_blocks
            ~system_prompt
            ~tools
            ~loading_plan
            ~initial_messages
            ~model_input_projection
            ~on_transmitted_model_input
            ~hooks
            ~context_injector
            ~context
            ~terminal_effect_state
            ~on_official_client_tool_boundary ~on_official_client_result_handoff ~on_native_action ~on_native_tool_completion
            ~on_usage_report
            ~on_tool_execution
            ~event_bus
            ~raw_trace
            ~on_event
            ~effect_cell ~context_overflow_retry_safe
            ~config)
        ())
;;

module For_testing = struct
  let runtime_error_to_core_error = runtime_error_to_core_error
  let recovery_failure_of_runtime_error = recovery_failure_of_runtime_error
  let recovery_failure_of_attempt = recovery_failure_of_attempt
  let unbounded_capacity_bytes = unbounded_model_input_capacity_bytes

  let start_seed_projection ~input_source ~capacity_bytes ?carried_front_seed ?librarian_front
        ?on_carried_front ~turn_start ?on_model_input_window_observation ~keeper_name
        ~runtime_id messages
    =
    model_input_projection_for_capacity
      ~input_source
      ~conversation_mode:Runtime_antigravity.Start
      ~capacity_bytes
      ~observed_next_shrink_capacity_bytes:(ref None)
      ~observed_floor_capacity_bytes:(ref None)
      ?on_model_input_window_observation
      ?carried_front_seed
      ?librarian_front
      ?on_carried_front
      ~turn_start
      ~base_path:Keeper_registry.For_testing.unregistered_base_path
      ~keeper_name
      ~runtime_id
      None
      messages
  ;;

  let observe_resume_shrink_capacity ~input_source ~capacity_bytes ~turn_start
        ~keeper_name ~runtime_id messages
    =
    let observed_next_shrink_capacity_bytes = ref None in
    let observed_floor_capacity_bytes = ref None in
    let* _ =
      model_input_projection_for_capacity
        ~input_source
        ~conversation_mode:(Runtime_antigravity.Resume { conversation_id = "test-conv" })
        ~capacity_bytes
        ~observed_next_shrink_capacity_bytes
        ~observed_floor_capacity_bytes
        ~turn_start
        ~base_path:Keeper_registry.For_testing.unregistered_base_path
        ~keeper_name
        ~runtime_id
        None
        messages
    in
    Ok (!observed_next_shrink_capacity_bytes, !observed_floor_capacity_bytes)
  ;;

  let held_context_for_resume_turn = held_context_for_resume_turn

  let report_stream_usage ~turn_count ~position ~report event =
    (stream_projection
       ~keeper_name:"test"
       ~raw_trace_run:None
       ~turn_count
       ~on_native_action:None
       ~on_usage_report:(Some report)
       ~observe_effect_unavailable:ignore
       ~position
       ~receipts:None
       None).on_runtime_event
      event
  ;;

  let project_stream ?on_event ?on_native_tool_completion events =
    let emitted = ref [] in
    let projection =
      stream_projection ?on_native_tool_completion
        ~keeper_name:"test"
        ~raw_trace_run:None
        ~turn_count:1
        ~on_native_action:None
        ~on_usage_report:None
        ~observe_effect_unavailable:ignore
        ~position:Keeper_usage_resolution.Fresh
        ~receipts:None
        (Some (fun event -> emitted := event :: !emitted; Option.iter (fun observe -> observe event) on_event))
    in
    List.iter projection.on_runtime_event events;
    List.rev !emitted
  ;;

  type stream_input =
    | Cli_event of Runtime_antigravity.stream_event
    | Mcp_tool_started of
        { call_id : string
        ; tool_name : string
        ; arguments : Yojson.Safe.t
        }
    | Mcp_tool_finished of { call_id : string }

  let project_stream_inputs ~during inputs =
    let emitted = ref [] in
    let feed = ref (fun (_ : stream_input) -> ()) in
    let projection =
      stream_projection
        ~keeper_name:"test"
        ~raw_trace_run:None
        ~turn_count:1
        ~on_native_action:None
        ~on_usage_report:None
        ~observe_effect_unavailable:ignore
        ~position:Keeper_usage_resolution.Fresh
        ~receipts:None
        (Some
           (fun event ->
              emitted := event :: !emitted;
              List.iter !feed (during event)))
    in
    (feed
     := function
     | Cli_event event -> projection.on_runtime_event event
     | Mcp_tool_started { call_id; tool_name; arguments } ->
       projection.on_tool_started ~call_id ~tool_name ~arguments
     | Mcp_tool_finished { call_id } -> projection.on_tool_finished ~call_id);
    List.iter !feed inputs;
    List.rev !emitted
  ;;

end
