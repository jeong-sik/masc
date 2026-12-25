(** Keeper_turn -- keeper lifecycle and message-turn handlers.

    Orchestrates keeper turns by building domain-specific system prompt
    configuration and delegating to {!Keeper_agent_run.run_turn} which
    owns the full AGENT_CORE-backed context lifecycle (checkpoint, prompt state,
    Agent.run).

    Sub-modules:
    - Keeper_turn_up: start/reconfigure
    - Keeper_turn_setup: ensure_keeper_exists
    - Keeper_turn_lifecycle: shutdown *)

open Tool_args
open Keeper_types
open Keeper_meta_contract
open Keeper_meta_store
open Keeper_types_profile
open Keeper_memory_recall
open Keeper_keepalive
open Keeper_turn_setup
open Otel_spans

type tool_result = Keeper_types_profile.tool_result

type dispatch =
  | Turn_settled of
      { result : tool_result
      ; reply_capture : Keeper_reply_capture.t option
      }
  | Turn_failed of
      { result : tool_result
      ; failure : Keeper_request_failure.t
      ; turn_ref : Ids.Turn_ref.t option
      }

(* The turn answers with a tool result the caller already knows how to carry,
   and — when it failed — with the typed cause beside it. Two constructors
   rather than an optional field: a failed turn always has a cause, and the
   server should not have to invent one for a case the types allow but no
   producer builds. Encoding the cause into [Tool_result.data] and decoding it
   in the server would be a JSON round trip inside one process, and [`Ran]
   drops [data] anyway (RFC-0454 §2.2, last bullet). *)
let dispatch_ok ?reply_capture result = Turn_settled { result; reply_capture }

let dispatch_failed ~class_ ?tool_name ?(turn_ref = None) cause =
  let failure = { Keeper_request_failure.cause } in
  Turn_failed
    { result =
        tool_result_error ?tool_name ~class_ (Keeper_request_failure.summary failure)
    ; failure
    ; turn_ref
    }
;;

(* The request ends here and the Keeper's next turn answers it. The person does
   not have to act on that and is told nothing. The operator reads the reason
   in the log: a warning when something could not be read or saved. *)
let dispatch_handed_over ~keeper_name ~turn_ref
    (left : Keeper_direct_gate_continuation.left_to_next_turn) =
  (match left with
   | Keeper_direct_gate_continuation.Conversation_elsewhere why ->
     Log.Keeper.info ~keeper_name "request left to the Keeper's next turn: %s" why
   | Keeper_direct_gate_continuation.Could_not_go_on why ->
     Log.Keeper.warn ~keeper_name
       "request could not go on and is left to the Keeper's next turn: %s" why);
  dispatch_ok
    (Tool_result.make_deferred ~tool_name:"masc_keeper_msg"
       ~start_time:(Tool_timing.start ())
       ~data:
         (`Assoc
            [ "reply", `String ""
            ; ( Keeper_turn_outcome.wire_key
              , `String (Keeper_turn_outcome.to_label Keeper_turn_outcome.Handed_to_next_turn) )
            ; Keeper_turn_outcome.turn_ref_wire_key, Ids.Turn_ref.to_yojson turn_ref
            ; "tool_call_evidence", `List []
            ])
       ())
;;

let handle_keeper_up = Keeper_turn_up.handle_keeper_up
let handle_keeper_down = Keeper_turn_lifecycle.handle_keeper_down

let restart_keepalive_after_message_turn ctx meta =
  match start_keepalive ctx meta with
  | Keepalive_started _ | Keepalive_already_registered _ -> ()
  | (Keepalive_lane_ownership_lost | Keepalive_lifecycle_denied _ | Keepalive_registration_rejected _ | Keepalive_fiber_start_rejected _ | Keepalive_launch_callback_failed _ | Keepalive_fork_rejected _ | Keepalive_account_refused _) as outcome -> Log.Keeper.error
      "keeper message turn did not restore keepalive name=%s outcome=%s"
      meta.name
      (start_keepalive_outcome_to_string outcome)
;;

let direct_turn_observation ~(config : Workspace.config) ~active_goals (meta : keeper_meta) :
    Keeper_world_observation.world_observation =
  Keeper_world_observation.observe_direct_keeper_msg
    ~config
    ~meta
    ~active_goals

let direct_owner_conversation
      ~(config : Workspace.config)
      ~(meta : keeper_meta)
      ~direct_message
      ~(operation_start : Keeper_lane_walk.operation_start)
  : Keeper_world_observation_message_scope.recent_direct_line list
  =
  let direct_reply = Keeper_invocation_contract.direct_message_direct_reply direct_message in
  let channel = Keeper_invocation_contract.direct_message_channel direct_message in
  if (not direct_reply) || String.trim channel <> ""
  then []
  else
    let current_input =
      match operation_start with
      | From_admitted_input _ -> Some direct_message
      | From_runtime_retry | From_other_continuation -> None
    in
    Keeper_world_observation_message_scope.collect_recent_direct_conversation
      ?current_input ~config ~meta ()

(* Flatten newlines/tabs to spaces and trim, so a co-view value never breaks
   the line-oriented instruction block. *)
let normalized_surface_context_value value =
  value
  |> String.to_seq
  |> Seq.map (function '\n' | '\r' | '\t' -> ' ' | ch -> ch)
  |> String.of_seq
  |> String.trim

let surface_context_field_value = function
  | `String s -> normalized_surface_context_value s
  | json -> Yojson.Safe.to_string json

(* Accept fields as BOTH the dashboard wire shape [`List of {k,v} objects] and a
   plain [`Assoc] map. The earlier keeper_turn copy matched only `Assoc and
   silently dropped the dashboard's list shape on the MCP tool path. *)
let surface_context_fields fields_json =
  let lines =
    match fields_json with
    | `List items ->
        List.filter_map
          (function
            | `Assoc fields -> (
                match
                  (List.assoc_opt "k" fields, List.assoc_opt "v" fields)
                with
                | Some (`String k), Some v ->
                    let k = normalized_surface_context_value k in
                    if k = "" then None
                    else
                      Some
                        (Printf.sprintf "  - %s: %s" k
                           (surface_context_field_value v))
                | _ -> None)
            | _ -> None)
          items
    | `Assoc pairs ->
        List.filter_map
          (fun (k, v) ->
            let k = normalized_surface_context_value k in
            if k = "" then None
            else
              Some
                (Printf.sprintf "  - %s: %s" k (surface_context_field_value v)))
          pairs
    | _ -> []
  in
  if lines = [] then None else Some (String.concat "\n" lines)

(* Single SSOT formatter for dashboard co-view context
   ({label,route,scene,fields}). Shared by the HTTP copilot route
   ([Server_routes_http_keeper_stream]) and the masc_keeper_msg MCP tool path,
   so the two surfaces cannot drift. *)
let surface_context_to_instructions (ctx : Yojson.Safe.t) : string option =
  match ctx with
  | `Assoc fields ->
      let get_string key =
        match List.assoc_opt key fields with
        | Some (`String s) ->
            let s = normalized_surface_context_value s in
            if s = "" then None else Some s
        | _ -> None
      in
      let fields_block =
        match List.assoc_opt "fields" fields with
        | Some fields_json -> surface_context_fields fields_json
        | None -> None
      in
      let lines =
        List.filter_map
          (fun (name, value_opt) ->
            Option.map (fun v -> Printf.sprintf "%s: %s" name v) value_opt)
          [
            ("Surface label", get_string "label");
            ("Route", get_string "route");
            ("Scene", get_string "scene");
          ]
      in
      let lines =
        match fields_block with
        | Some block -> lines @ [ "Fields:"; block ]
        | None -> lines
      in
      if lines = [] then None
      else Some (String.concat "\n" ("[Co-view context]" :: lines))
  | json ->
      Some
        (Printf.sprintf "[Co-view context]\n%s"
           (Yojson.Safe.to_string json))

let resolve_turn_runtime_id (meta : keeper_meta) =
  let runtime_id = String.trim (Keeper_meta_contract.runtime_id_of_meta meta) in
  if runtime_id = "" then
    Error (Printf.sprintf "invalid runtime_id for keeper %s: empty" meta.name)
  else
    Ok runtime_id

let resolve_direct_turn_runtime_id ~meta ~resume_lane ~gate_resume =
  match Option.bind gate_resume Keeper_direct_gate_continuation.official_client with
  | Some checkpoint -> Ok checkpoint.runtime_id
  | None -> match resume_lane with
    | None -> resolve_turn_runtime_id meta
    | Some lane -> Ok (Keeper_walk_order.resumed_head lane)

(* A failed official-client Gate continuation cannot be suspended again: its
   lane returns no checkpoint and its session is no longer settled. Nor can a
   run that left the decision to the Keeper's next turn. It ends
   the operation with the cause the Gate layer names, or with the detail of
   the record the Gate layer could not read. Both endings carry the
   run's own error: the run failed either way, so its turn failure is
   recorded either way. A client that refused to go on did no work that could
   fail: the request ends with nothing but the reason. *)
type gate_ending =
  | Gate_continues
  | Gate_handed_over of string
  | Gate_ended of
      { run_error : Agent_core.Error.t
      ; ending : (Keeper_request_failure.cause, string) result
      }

let gate_ending ~failed_run_end ~gate_resume ~run_result =
  match gate_resume, run_result with
  | Some admission, Error run_error ->
    (match failed_run_end ~run_error admission with
     | Ok Keeper_direct_gate_continuation.Stays_open -> Gate_continues
     | Ok (Keeper_direct_gate_continuation.Goes_to_next_turn why) -> Gate_handed_over why
     | Ok (Keeper_direct_gate_continuation.Ends_with cause) ->
       Gate_ended { run_error; ending = Ok cause }
     | Error detail -> Gate_ended { run_error; ending = Error detail })
  | Some _, Ok _ | None, (Ok _ | Error _) -> Gate_continues

(* The Owner's acknowledged continuation wins even when a later projection
   fails. Decide once, before leaving the span, and carry that same outcome
   to registry cleanup. *)
let observe_dispatch ~continuation_committed dispatch =
  let fail error_type =
    Otel_spans.mark_error ~error_type;
    Keeper_transition_audit.Turn_failed
  in
  if continuation_committed then Keeper_transition_audit.Turn_deferred
  else
    match dispatch with
    | Turn_settled { result = Tool_result.Completed _; _ } -> Keeper_transition_audit.Turn_substantive
    | Turn_settled { result = Tool_result.Deferred _; _ } -> Keeper_transition_audit.Turn_deferred
    | Turn_settled { result = Tool_result.Failed error; _ } ->
      fail (Tool_result.tool_failure_class_to_string error.class_)
    | Turn_failed { failure; _ } ->
      fail (Keeper_request_failure.Failure_kind.to_wire
              (Keeper_request_failure.failure_kind failure))
;;

let run_observed_dispatch ~name ~continuation_committed ~finish invoke =
  Keeper_turn_span.finish ~continuation_committed ~record:(Option.iter finish) (fun () ->
    with_span
      ~name:"keeper_turn"
      ~attrs:[ "keeper.name", `String name; "masc.turn_type", `String "direct" ]
      (fun _trace_id ->
         Keeper_turn_span.observe ~continuation_committed
           ~on_return:(fun dispatch ->
             Some (observe_dispatch ~continuation_committed:(continuation_committed ()) dispatch))
           invoke))
;;

module For_testing = struct
  let run_observed_dispatch = run_observed_dispatch
  let gate_ending = gate_ending
  let resolve_direct_turn_runtime_id = resolve_direct_turn_runtime_id
  let direct_owner_conversation = direct_owner_conversation
  let surface_context_to_instructions = surface_context_to_instructions
end

let turn_resources_error failure =
  let detail =
    Keeper_publication_recovery_scope.failure_to_string failure
  in
  (* The payload said "runtime_failure" while the call beside it set
     Dependency_unavailable, so anything reading the payload got the opposite
     answer from anything reading the result. One value now feeds both. *)
  let class_ = Tool_result.Dependency_unavailable in
  let resource =
    match failure with
    | Keeper_publication_recovery_scope.Registry_entry_not_found _ ->
      Keeper_request_failure.Registry_entry_missing
    | Keeper_publication_recovery_scope.Registry_entry_unhealthy _ ->
      Keeper_request_failure.Registry_entry_unhealthy
  in
  Turn_failed
    { result =
        tool_result_error_data
          ~class_
          ~tool_name:Keeper_tool_name.(to_string Keeper_msg)
          (`Assoc
             [ "error", `String "keeper_turn_resources_unavailable"
             ; ( "failure_class"
               , `String (Tool_result.tool_failure_class_to_string class_) )
             ; "detail", `String detail
             ])
    ; failure =
        { Keeper_request_failure.cause =
            Keeper_request_failure.Turn_resources_unavailable { resource; detail }
        }
    ; turn_ref = None
    }
;;

let require_registered_keeper ~base_path ~name ~action =
  if Keeper_registry.is_registered ~base_path name
  then Ok ()
  else
    Error
      (Printf.sprintf
         "keeper %s is not registered in this server process; retry shortly or start it before %s"
         name
         action)
;;

let preflight_keeper_invocation ctx request =
  let name = Keeper_invocation_contract.target_name request in
  match ensure_keeper_exists ~ctx ~name with
  | Error e -> Error e
  | Ok meta ->
    Result.bind
      (require_registered_keeper
         ~base_path:ctx.config.base_path
         ~name
         ~action:"delegating work")
      (fun () ->
         resolve_turn_runtime_id meta
         |> Result.map (fun _ -> request))
;;

(* The message path resolves the keeper one call earlier and carries the
   effective meta here, so this preflight validates without a second disk
   read. The delegate path below still reads: it has no
   resolution step of its own. *)
let preflight_keeper_msg_resolved ~base_path ~(meta : keeper_meta) message =
  Result.bind
    (require_registered_keeper
       ~base_path
       ~name:meta.name
       ~action:"sending a message")
    (fun () -> resolve_turn_runtime_id meta |> Result.map (fun _ -> message))
;;

let preflight_keeper_delegate ctx request =
  preflight_keeper_invocation ctx request
;;

(* -- Direct-message turn FSM wrapper ---------------------------------------- *)

(** Run a direct [masc_keeper_msg] turn with the same typed FSM transitions
    emitted by the autonomous [Keeper_unified_turn.run_keeper_cycle] path.

    [Keeper_agent_run.run_turn] alone does not report to [Keeper_turn_fsm]
    telemetry. This wrapper emits the canonical start sequence
    [Idle -> Phase_gating -> Runtime_routing -> Awaiting_provider -> Streaming]
    before invoking [f], then records [Failed] or [Cancelled] from the error
    boundary. Successful terminal transitions are owned by the shared
    [Keeper_unified_turn_success] pipeline.

    The wrapper is intentionally thin: it does not duplicate metrics,
    receipt, or meta writes — those remain in
    [run_keeper_invocation_turn_admitted].  It only restores FSM observability so
    direct and autonomous turns share the same state-machine read model. *)
let run_direct_turn_with_fsm ~base_path ~(keeper_name : string) ~(turn_id : int) f =
  Keeper_turn_fsm.emit_transition
    ~keeper_name
    ~turn_id
    ~prev:Keeper_turn_fsm.Idle
    Keeper_turn_fsm.Phase_gating;
  Keeper_turn_fsm.emit_transition
    ~keeper_name
    ~turn_id
    ~prev:Keeper_turn_fsm.Phase_gating
    Keeper_turn_fsm.Runtime_routing;
  Keeper_turn_fsm.emit_transition
    ~keeper_name
    ~turn_id
    ~prev:Keeper_turn_fsm.Runtime_routing
    Keeper_turn_fsm.Awaiting_provider;
  Keeper_turn_fsm.emit_transition
    ~keeper_name
    ~turn_id
    ~prev:Keeper_turn_fsm.Awaiting_provider
    Keeper_turn_fsm.Streaming;
  let entry = Keeper_registry.get ~base_path keeper_name in
  let stopped () =
    match entry with Some entry -> Atomic.get entry.fiber_stop | None -> false
  in
  try
    let settlement : Keeper_agent_run.turn_settlement = f () in
    (match settlement.result with
     | Ok _ -> ()
     | Error err when Keeper_error_classify.is_input_required_error err ->
       Keeper_turn_fsm.emit_stop ~keeper_name ~turn_id ~pending:0 Input_request
     | Error err ->
       let reason =
         Keeper_turn_fsm.Failure_provider_error
           { kind = Agent_core.Error.(category err |> category_label)
           ; detail = Agent_core.Error.to_string err
           }
       in
       Keeper_turn_fsm.emit_transition
         ~keeper_name
         ~turn_id
         ~prev:Keeper_turn_fsm.Streaming
         (Keeper_turn_fsm.Failed reason));
    settlement
  with exn ->
    let bt = Printexc.get_raw_backtrace () in
    Eio.Cancel.protect (fun () ->
      match Keeper_turn_fsm.interruption exn with
      | Some cause ->
        Keeper_turn_fsm.emit_stop ~keeper_name ~turn_id ~pending:0
          (Keeper_turn_fsm.stop_of_interruption ~stopped cause)
      | None ->
        Keeper_turn_fsm.emit_transition
          ~keeper_name ~turn_id ~prev:Keeper_turn_fsm.Streaming
          (Keeper_turn_fsm.Failed
             (Keeper_turn_fsm.Failure_unexpected_exception
                { exn = Printexc.to_string exn; backtrace = None })));
    Printexc.raise_with_backtrace exn bt

(* -- handle_keeper_msg: orchestrator ---------------------------------------- *)

(* Body of [handle_keeper_msg], runnable only while holding the keeper's
   Keeper Owner child. Covers [Keeper_agent_run.run_turn]
   AND the post-turn meta/lifecycle writes — both must stay inside the child
   or a concurrent turn can clobber the checkpoint and regress
   [total_turns] (2026-06-10 RCA).

   Precondition: the caller runs in the Keeper Owner child. The public
   direct-message entrypoint constructs a valid invocation request before
   reaching this function. *)
let run_keeper_invocation_turn_admitted_inner
      ~on_continuation_committed
      ~on_first_request_built
      ~observation_token
      ~keeper_turn_id
      ~operation_id
      ~(input_speaker : Keeper_input_speaker.t)
      ~(input_writers : Outside_text_writer.identity list)
      ~(input_marker : Keeper_input_marker.t)
      ?on_text_delta
      ?on_event
      ?on_tool_stream_observation
      ?on_tool_result_ready
      ?approval_gate
      ?event_bus
      ?continuation_channel
      ~chat_writer
      ~direct_message
      ctx
  : dispatch
  =
  let request = Keeper_invocation_contract.direct_message_request direct_message in
  let on_event =
    match on_event with
    | Some cb -> Some cb
    | None ->
        (match on_text_delta with
         | None -> None
         | Some cb -> Some (fun (evt : Agent_core.Types.sse_event) ->
             match evt with
             | Agent_core.Types.ContentBlockDelta { delta = TextDelta text; _ } -> cb text
             | Agent_core.Types.ContentBlockDelta { delta = (Agent_core.Types.TextSnapshot _ | ((Agent_core.Types.ThinkingDelta _ | Agent_core.Types.ThinkingSnapshot _) | (Agent_core.Types.ThinkingSignatureDelta _ | (Agent_core.Types.RedactedThinkingSnapshot _ | (Agent_core.Types.ReasoningDetailsDelta _ | (Agent_core.Types.InputJsonDelta _ | (Agent_core.Types.InputJsonSnapshot _ | Agent_core.Types.MediaDelta _)))))));_}
             | Agent_core.Types.MessageStop | Agent_core.Types.InlineContentReplay _ | Agent_core.Types.ResponsesOutputItems _ | Agent_core.Types.PromptProgress _ | Agent_core.Types.Ping | Agent_core.Types.Connected
             | Agent_core.Types.MessageStart _ | Agent_core.Types.ContentBlockStart _
             | Agent_core.Types.ContentBlockStop _ | Agent_core.Types.MessageDelta _
             | Agent_core.Types.SSEError _ | Agent_core.Types.NDJSONError _
             | Agent_core.Types.SSEParseFailed _ | Agent_core.Types.SSEUndeclaredReasoningMember _ | Agent_core.Types.NDJSONParseFailed _
             | Agent_core.Types.SSEUnknownEventType _ | Agent_core.Types.SSEUnsupportedPart _
             | Agent_core.Types.SSEUnsupportedResponse _ | Agent_core.Types.Timeout _
             | Agent_core.Types.StreamIncomplete _ -> ()))
  in
  let name = Keeper_invocation_contract.target_name request in
  let message = Keeper_invocation_contract.prompt request in
  (* One admitted operation owns the observation state across all provider
     attempts, including official clients that return no AGENT_CORE checkpoint. *)
  let repetition_execution =
    Keeper_repetition_scope.Execution.direct_operation operation_id
  in
  let turn_instructions =
    match
      Keeper_invocation_contract.direct_message_turn_instructions direct_message
    with
    | Some _ as instructions -> instructions
    | None ->
      Option.bind
        (Keeper_invocation_contract.direct_message_surface_context direct_message)
        surface_context_to_instructions
  in
  let user_blocks =
    Keeper_invocation_contract.direct_message_user_agent_core_blocks direct_message
  in
    match ensure_keeper_exists
      ~ctx ~name
    with
    (* The named keeper does not exist. That is the caller naming something
       absent, not this turn falling over. *)
    | Error detail ->
      dispatch_failed
        ~class_:Tool_result.Workflow_rejection
        (Keeper_request_failure.Keeper_meta_unresolved { keeper = name; detail })
    | Ok meta0 ->
      (match
         Keeper_publication_recovery_scope.resolve_turn_resources
           ~provider:ctx.publication_recovery_provider
           ~base_path:ctx.config.base_path
           ~keeper_name:meta0.name
       with
       | Error failure -> turn_resources_error failure
       | Ok { entry; publication_recovery } ->
      (match
         Keeper_unified_turn_pre_dispatch.turn_profile_and_meta
           ~base_path:ctx.config.base_path
           ~entry_meta:entry.meta
       with
       | Error err ->
         let { Keeper_request_failure.cause } =
           Keeper_request_failure.of_core_error err
         in
         dispatch_failed ~class_:Tool_result.Runtime_failure cause
       | Ok (profile_defaults, meta) ->
            (* RFC-0233 §7: mint the turn's join key ONCE — the admitted trace and
               the number the Owner allocated before this body ran, the same pair
               the Turn_record writer stamps ([Keeper_agent_run.run_turn] receives
               this very number below). Minting before [native_admission] ensures
               pre-dispatch admission failures retain [turn_ref] too. *)
            let turn_ref =
              Ids.Turn_ref.make
                ~trace_id:(Keeper_id.Trace_id.to_string meta.runtime.trace_id)
                ~absolute_turn:keeper_turn_id
            in
            Keeper_turn_preview_owner.note_turn_ref turn_ref;
            let dispatch_snapshot = Runtime.keeper_dispatch_snapshot ~keeper_name:meta.name in
            let base_dir = session_base_dir ctx.config in
      let session_id = Keeper_id.Trace_id.to_string meta.runtime.trace_id in
      let session_dir = Filename.concat base_dir session_id in
      let native_admission =
        let open Result.Syntax in
        let unloadable result =
          Result.map_error (fun detail -> Keeper_turn_resume.Unloadable detail) result in
        let* operation = Keeper_owner_registry.exact_operation
            ~base_path:ctx.config.base_path ~keeper_name:meta.name operation_id
          |> Result.map_error Keeper_owner_registry.command_error_to_string
          |> unloadable in
        let* operation = match operation with
          | Some operation -> Ok operation
          | None ->
            Error (Keeper_turn_resume.Unloadable "direct native admission has no owning operation") in
        let* source =
          Keeper_chat_operation_payload.source_of_json operation.source |> unloadable in
        let binding : Keeper_direct_native_continuation.binding =
          { base_path = ctx.config.base_path
          ; keeper_name = meta.name
          ; operation_id
          ; execution_digest = operation.execution_digest
          ; session_dir
          ; session_id
          } in
        let+ resume, gate_resume = Keeper_turn_resume.load ~config:ctx.config ~meta ~binding in
        binding, resume, gate_resume, source, operation
      in
      (match native_admission with
       | Error (Keeper_turn_resume.Handed_to_next_turn left) ->
         dispatch_handed_over ~keeper_name:meta.name ~turn_ref left
       | Error (Keeper_turn_resume.Unloadable detail) ->
         dispatch_failed
           ~class_:Tool_result.Runtime_failure
           ~turn_ref:(Some turn_ref)
           (Keeper_request_failure.Turn_continuation_unpersisted
              { stage = Keeper_request_failure.Continuation_load; detail })
       | Ok (native_binding, resume, gate_resume, source, operation) ->
      (* An operation that stalled with nothing saved waits in the queue as an
         input restart. Claiming it takes the restart up, and this turn then
         starts from the admitted input like any other. An operation that
         resumes a checkpoint or a native call owns its own state, so it never
         carries one. *)
      let input_restarts_used = match (resume : Keeper_turn_resume.t) with
        | Admitted_input ->
          Keeper_direct_input_restart.begin_ ~base_path:ctx.config.base_path
            ~keeper_name:meta.name ~operation_id
        | Native_call _ | Checkpoint _ | Runtime_retry _ | Gate_decision _ -> Ok 0 in
      match input_restarts_used with
       | Error detail ->
         dispatch_failed
           ~class_:Tool_result.Runtime_failure
           ~turn_ref:(Some turn_ref)
           (Keeper_request_failure.Turn_continuation_unpersisted
              { stage = Keeper_request_failure.Continuation_load; detail })
       | Ok input_restarts_used ->
      let input_restart_requested = ref false in
      (* Where this turn starts, which says what the operation goes back to
         when the turn fails before it saves anything. A runtime retry's
         checkpoint was checked and saved by its [load] above; a native,
         Gate or official checkpoint continuation has no way back. *)
      let operation_start : Keeper_lane_walk.operation_start =
        match resume with
        | Admitted_input ->
          Keeper_lane_walk.From_admitted_input
            { on_input_restart =
                (fun () ->
                  let admitted =
                    Keeper_direct_input_restart.admits ~restarts_so_far:input_restarts_used in
                  if admitted then input_restart_requested := true;
                  admitted)
            }
        | Runtime_retry _ -> Keeper_lane_walk.From_runtime_retry
        | Native_call _ | Checkpoint _ | Gate_decision _ ->
          Keeper_lane_walk.From_other_continuation in
      let person_caller = source.person_caller in
      (* A continuation's history already holds what was recalled for it. *)
      let recall_route = match resume with
        | Admitted_input -> continuation_channel
        | Native_call _ | Checkpoint _ | Runtime_retry _ | Gate_decision _ -> None in
      let connector_recall () =
        match recall_route,
              operation.batch_membership, source.external_message_id, operation.input with
        | Some route, None, Some _, Some input ->
          Domain_pool_ref.submit_io_or_inline ~name:"direct_connector_memory_recall" (fun () ->
            Cancel_safe.protect
              ~on_exn:(fun _ -> Error "recent connector evidence unavailable")
              (fun () ->
                let open Result.Syntax in
                let* input = Keeper_chat_operation_payload.input_of_json input in
                let* scoped = Keeper_connector_memory_recall.select_direct_operation
                    ~base_path:ctx.config.base_path ~keeper_id:meta.name
                    ~route ~source ~message:input.message in
                match scoped with
                | None -> Ok None
                | Some request ->
                  Keeper_connector_memory_recall.render_for_workspace
                    ~base_path:ctx.config.base_path ~keeper_id:meta.name request))
        | _ -> Ok None
      in
      let deferred_lane = ref None in
      let failure_release_at = ref None in
      let produced_checkpoint = ref None in
      let gate_ids = ref [] in
      let resume_lane = match resume with
        | Runtime_retry admission -> Some (Keeper_direct_runtime_continuation.lane admission)
        | Admitted_input | Native_call _ | Checkpoint _ | Gate_decision _ ->
          Option.bind gate_resume Keeper_direct_gate_continuation.runtime_lane in
      (* RFC vision-delegation §2.3 site 1 (fresh input). For a keeper whose
         runtime cannot take an image on its own,
         evict each image to the artifact store + an eager analyze_image reading
         BEFORE it enters the turn, so inline pixels never reach the main
         history and RFC-0265 never recomputes required=['image'] from them.
         A Url/File_id reference passes through (#33682): the degrade floor
         strips it from a text-only runtime's dispatch view while the
         reference itself stays requestable. A runtime that
         takes the image itself keeps it — seeing the pixels beats a reading. *)
      let official_checkpoint_resume = match resume with
        | Checkpoint admission -> Keeper_direct_checkpoint_continuation.official_client admission
        | Admitted_input | Native_call _ | Runtime_retry _ | Gate_decision _ -> None in
      (* The source belongs to the admitted operation, before an official
         continuation replaces its User input with a host-authored resume cue. *)
      let direct_input_source =
        Some
          (Keeper_direct_input_source.of_admitted_input ~operation_id ~speaker:input_speaker
             ~input_marker)
      in
      let official_original_turn = match resume with
        | Checkpoint admission ->
          Keeper_direct_checkpoint_continuation.official_client_original_turn admission
        | Gate_decision admission -> Keeper_direct_gate_continuation.official_client admission
        | Admitted_input | Native_call _ | Runtime_retry _ -> None in
      let official_task_reference =
        Option.map (fun original_turn ->
            Keeper_official_task_reference.create ~operation_id ~message ~original_turn)
          official_original_turn in
      let user_blocks =
        if Option.is_some official_checkpoint_resume then None
        else user_blocks
      in
      let turn_task_id = Printf.sprintf "keeper_turn_%s_%d"
        name (int_of_float (Time_compat.now () *. 1000.0)) in
      let turn_tracker =
        Progress.start_tracking ~task_id:turn_task_id
          ~about:(Keeper_event_topic.of_keeper_name name) ~total_steps:5 ()
      in
      Progress.Tracker.step turn_tracker ~message:"Preparing keeper turn configuration" ();
      let selected_runtime = match resume, official_checkpoint_resume with
        | Native_call resumed, _ -> Ok (Keeper_direct_native_continuation.runtime_id resumed)
        | (Admitted_input | Checkpoint _ | Runtime_retry _ | Gate_decision _), Some checkpoint ->
          Ok checkpoint.Keeper_semantic_execution.runtime_id
        | (Admitted_input | Checkpoint _ | Runtime_retry _ | Gate_decision _), None ->
          resolve_direct_turn_runtime_id ~meta ~resume_lane ~gate_resume in
      match selected_runtime with
      | Error detail ->
        Progress.stop_tracking turn_task_id;
        dispatch_failed
          ~class_:Tool_result.Runtime_failure
          ~turn_ref:(Some turn_ref)
          (Keeper_request_failure.Runtime_selection_failed { detail })
      | Ok turn_runtime_id ->
      (* The preference is scoped to this original direct input. A saved
         operation's continuation always owns the path it resumes on. *)
      let model_choice = match resume with
        | Admitted_input -> Option.bind source.model_choice (fun choice -> choice.preferred)
        | Native_call _ | Checkpoint _ | Runtime_retry _ | Gate_decision _ -> None
      in
      (* The recent conversation is read once here, so the lines the prompt
         shows are the lines whose writers go on the record. *)
      let recent_direct_lines =
        direct_owner_conversation ~config:ctx.config ~meta ~direct_message ~operation_start
      in
      (* The writers of the rendered input and of the recent conversation go
         on the session record before any runtime reads them (RFC
         a-turn-that-read-others-text-asks-before-acting-outward §3.5). *)
      let record_writers =
        match operation_start with
        | Keeper_lane_walk.From_admitted_input _ ->
          Keeper_tool_entry.record_turn_writers ~keeper_turn_id
        | From_runtime_retry | From_other_continuation ->
          Keeper_tool_entry.record_continuation_writers
      in
      match
        (* A clear is refused while a chat request waits for its approval or
           its receipt. One that has not started waits through it, and what the
           Keeper sent to itself was written in the conversation that ended. *)
        record_writers ~config:ctx.config ~meta
          ~made_in:(Keeper_earlier_turns.of_speaker ~keeper_name:meta.name input_speaker)
          (input_writers @ Keeper_world_observation_message_scope.writers recent_direct_lines)
      with
      | Error error ->
        Progress.stop_tracking turn_task_id;
        let { Keeper_request_failure.cause } = Keeper_request_failure.of_core_error error in
        dispatch_failed ~class_:Tool_result.Runtime_failure ~turn_ref:(Some turn_ref) cause
      | Ok () ->
      (* start_keepalive is deferred AFTER run_turn completes.
         Starting it here causes the heartbeat fiber to immediately grab LLM
         slots, starving the synchronous run_turn call (Issue #2610). *)
      (* === Harness: trajectory accumulator + eval gate config === *)
      let trajectory_acc = Keeper_turn_helpers.create_trajectory_acc ~config:ctx.config ~meta in
      Progress.Tracker.step turn_tracker ~message:"Building turn prompt" ();
      (match
         Keeper_unified_turn_pre_dispatch.build_direct_runtime_execution
           ~model_choice
           ~meta
           ~runtime_id:turn_runtime_id
           ~deferred_runtime_lane:resume_lane
       with
	         | Error error ->
	           Progress.stop_tracking turn_task_id;
	           let { Keeper_request_failure.cause } =
	             Keeper_request_failure.of_core_error error
	           in
	           dispatch_failed
	             ~class_:Tool_result.Runtime_failure
	             ~turn_ref:(Some turn_ref)
	             cause
	         | Ok initial_execution ->
            let live_worktree_change = None in
            (* The direct-message lane used to construct its prompt before it
               read the held task. It still observed the task state later for
               receipt classification, but the model that answered the owner
               could not see its own in-progress work or handoff. Keep this
               as fresh per-turn context, exactly like the unified wake lane;
               it is deliberately not written to conversation history. *)
            let preview = Keeper_turn_preview.reset ~base_path:ctx.config.base_path ~keeper_name:meta.name
              ~execution_scope:(Some (Keeper_repetition_scope.Execution.scope repetition_execution))
              ~turn_ref:(Some turn_ref)
              ~now:(Time_compat.now ())
              ~redaction:(Keeper_secret_redaction.snapshot ~base_path:ctx.config.base_path
                ~keeper_name:meta.name) in
            Keeper_turn_preview.note_work_context ~writer:preview
              { task_id = Keeper_runtime_contract.current_task_id_opt meta; start_reasons = [] };
            Keeper_preparation_runtime_observation.with_turn ~config:ctx.config
              ~keeper_name:meta.name ~preview @@ fun () ->
            let current_task,skill_snapshot =
              Keeper_turn_preview.with_preparation ~writer:(Some preview) ~turn_ref:(Some turn_ref)
                ~phase:Keeper_turn_preview.Task_preparation (fun () ->
            let current_task =
              Keeper_world_observation_inputs.read_current_task
                ~config:ctx.config
                ~meta
            in
            let skill_snapshot =
              Keeper_agent_run.capture_skill_snapshot
                ~base_path:ctx.config.base_path
            in
            current_task,skill_snapshot)
            in
            let tool_authority =
              Keeper_skill_preparation_runtime_observation.with_turn
                ~preview
                ~config:ctx.config ~keeper_name:meta.name ~turn_ref
                ~phase:Keeper_skill_preparation_runtime_observation.Direct_turn_capture @@ fun () ->
              Keeper_turn_tool_authority.capture
                ~config:ctx.config ~keeper_name:meta.name ~snapshot:skill_snapshot
            in
            (* Direct owner turns need the same fresh Gate authority as
               autonomous turns. Build it before the prompt callback so the
               model-facing projection and the receipt classifier share one
               observation snapshot. *)
            let active_goal_summaries =
              Keeper_unified_prompt.active_goal_summaries
                ~config:ctx.config ~keeper_name:meta.name
            in
            let active_goals =
              Result.map Keeper_unified_prompt.active_work_goal_ids active_goal_summaries
            in
            let world_observation =
              direct_turn_observation ~config:ctx.config ~active_goals meta
            in
            let {Keeper_turn_shared_inputs.lane_updates;workspace_memory;wiki_contents;shared_storage} =
              Keeper_turn_shared_inputs.observe ~preview ~config:ctx.config
                ~keeper_name:meta.name ?keeper_uid:meta.keeper_id () in
            let build_turn_prompt ~base_system_prompt:_ ~messages:_
                : Keeper_agent_run.turn_prompt =
              (* === SOFT CONTEXT (injected via extra_system_context) === *)
              (* Durable memory arrives from Memory OS facts recall
                 (keeper_run_tools_hooks.render_if_enabled, default-ON); the
                 legacy memory-bank "Long-term memory:" block is gone. *)
              let recent_direct_conversation_text =
                Keeper_world_observation_message_scope.render_recent_direct_conversation_context
                  recent_direct_lines
              in
              (* 2. Worktree changes *)
              let worktree_text =
                match live_worktree_change with
                | Some summary when String.trim summary <> "" -> summary
                | _ -> ""
              in
              (* 3. Turn instructions *)
              let turn_instructions_text =
                match turn_instructions with
                | None -> ""
                | Some ti ->
                  "--- Turn-specific instructions ---\n" ^ ti
              in
              let telemetry_feedback_text =
                match meta.telemetry_feedback_enabled with
                | Some true ->
                  let window_hours =
                    match meta.telemetry_feedback_window_hours with
                    | Some n when n > 0 ->
                      min n Keeper_types_profile.max_telemetry_feedback_window_hours
                    | Some _ | None ->
                      Keeper_types_profile.default_telemetry_feedback_window_hours
                  in
                  let window_minutes = window_hours * 60 in
                  (* compute reads JSONL via Eio (Fs_compat.fold_jsonl_lines),
                     a cancellation point, so a bare catch-all here would
                     swallow [Eio.Cancel.Cancelled] and let a cancelled turn
                     keep building its prompt. Route through the RFC-0106 SSOT
                     combinator, which re-raises Cancelled and recovers others
                     (matches the trajectory-finalize handlers below). *)
                  Cancel_safe.protect
                    ~on_exn:(fun exn ->
                      Log.Keeper.warn
                        "%s: telemetry feedback render failed: %s"
                        meta.name (Printexc.to_string exn);
                      "")
                    (fun () ->
                      Model_inference_metrics.compute
                        ~base_path:ctx.config.base_path
                        ~window_minutes
                      |> Result.fold
                        ~ok:Model_inference_metrics.render_keeper_prompt_feedback
                        ~error:(fun error ->
                          Log.Keeper.warn "%s: telemetry feedback unavailable: %s"
                            meta.name (Model_inference_metrics.read_error_to_string error);
                          ""))
                | Some false | None -> ""
              in
              on_first_request_built turn_ref;
              let prepared_context =
                Keeper_direct_turn_context.prepare
                  ~direct_input_source
                  ~active_goal_summaries
                  ~current_task
                  ~workspace_memory
                  ~wiki_contents
                  ~shared_storage
                  ~lane_updates
                  ~approval_authority_text:
                    (Keeper_unified_prompt.format_approval_authority_observation
                       world_observation.approval_authority)
                  ~recent_direct_conversation_text
                  ~worktree_text
                  ~telemetry_feedback_text
                  ~turn_instructions_text
                  ()
              in
              (* The system prompt is the base prompt [Keeper_run_context]
                 built, shared with autonomous turns. Channel-specific input
                 stays in [dynamic_context] and the persisted user message. *)
              { dynamic_context = Keeper_direct_turn_context.project prepared_context
                    ~workspace_memory_access:None;
                dynamic_context_for_tools = Some (fun access ->
                  let context = Keeper_direct_turn_context.project_partition prepared_context
                      ~workspace_memory_access:(Some access) in
                  if Keeper_request_tool_access.supports_request_only_context access
                     && Env_config_keeper.KeeperMemoryOs.recall_enabled ()
                  then
                    match connector_recall () with
                    | Ok (Some text) ->
                      Keeper_context_layers.append_unattributed context Connector_personal_memory text
                    | Ok None -> context
                    | Error _ ->
                      Log.Keeper.warn ~keeper_name:meta.name "Scoped connector memory read was unavailable";
                      context
                  else context) }
            in
            Progress.Tracker.step turn_tracker
              ~message:(Printf.sprintf "Executing Agent.run for %s" name) ();
            (* per-run carrier for the chat lane. *)
	            let turn_ctx_cell = Keeper_tool_call_log.create_turn_ctx_cell () in
	            let settlement, latency_ms =
	              Keeper_direct_native_continuation.reconcile_after_dispatch native_binding @@ fun () ->
	              Inference_utils.timed (fun () ->
                      let dispatch_input =
                        let open Result.Syntax in
                        (* Official consume retains a not-entered preparation
                           checkpoint. A Core checkpoint stays suspended until the
                           runtime has prepared guidance and is ready to enter. *)
                        let* () =
                          (match resume with
                           | Admitted_input | Native_call _ | Gate_decision _ -> Ok ()
                           | Checkpoint admission ->
                             (match Keeper_direct_checkpoint_continuation.official_client admission with
                              | Some _ -> Keeper_direct_checkpoint_continuation.consume
                                  ~base_path:ctx.config.base_path ~keeper_name:meta.name ~operation_id admission
                              | None -> Ok ())
                           | Runtime_retry admission ->
                             Keeper_direct_runtime_continuation.consume
                               ~base_path:ctx.config.base_path ~keeper_name:meta.name ~operation_id admission)
                          |> Result.map_error (fun detail -> Agent_core.Error.Internal detail)
                        in
                        let* user_message =
                          (match official_checkpoint_resume with
                           | Some _ ->
                             Keeper_direct_checkpoint_continuation.official_resume_message ~operation_id
                           | None -> Ok message)
                          |> Result.map_error
                               (Keeper_internal_error.guidance_preparation_unavailable
                                  ~field:Prompt_names.keeper_official_client_resume)
                        in
                        Ok user_message
                      in
                      match dispatch_input with
                      | Error error -> Keeper_agent_run.not_dispatched error
                      | Ok user_message ->
                  run_direct_turn_with_fsm
                    ~base_path:ctx.config.base_path
                    ~keeper_name:meta.name
                    ~turn_id:keeper_turn_id
                    (fun () ->
                      Keeper_agent_run.run_turn
                                      ~on_runtime_lane_terminal_error:(fun terminal ->
                                        failure_release_at := terminal.failure_release_at)
                                      ~keeper_turn_id
                                      ~approval_admission:(Keeper_approval_origin.Direct_request operation_id)
                                      ~preview
                                      ~observation_token
                                      ~resume
                                      ~native_binding
                                      ?official_task_reference
                                      ?hitl_resolutions:(Option.map
                                        (fun admission -> Keeper_hitl_resolution_batch.singleton
                                          (Keeper_direct_gate_continuation.resolution admission))
                                        gate_resume)
                                      ~on_gate_deferred:(fun approval_id -> gate_ids := approval_id :: !gate_ids)
                                      ?on_gate_evidence_admitted:(Option.map (fun admission checkpoint ->
                                        Keeper_direct_gate_continuation.discharge ~config:ctx.config
                                          ~keeper_name:meta.name ~operation_id ~user_message:message
                                          ~checkpoint admission)
                                        (Option.bind gate_resume (fun admission ->
                                          Option.map (fun _ -> admission) (Keeper_direct_gate_continuation.checkpoint admission))))
                                      ?model_choice
                                      ?deferred_runtime_lane:resume_lane
                                      ~runtime_retry_deferral:
                                        { Keeper_lane_walk.continuation =
                                            Keeper_lane_walk.Resume_operation_checkpoint
                                              { operation_id
                                              ; start = operation_start
                                              }
                                        ; on_deferred = (fun lane -> deferred_lane := Some lane)
                                        }
                                      ~on_produced_checkpoint:(fun ~runtime_id ~attempt history ->
                                        let captured =
                                          Keeper_turn_history.exact_snapshot
                                            ~expected_session_id:meta.runtime.trace_id history
                                          |> Result.map_error (fun _ -> "producer checkpoint capture failed") in
                                        produced_checkpoint := Some (runtime_id,attempt,captured))
			                                ~config:ctx.config
			                                ~meta
			                                ~publication_recovery
			                                ~profile_defaults
			                                ~turn_ctx_cell
		                                ~base_dir
		                                ~max_context:initial_execution.max_context
		                                ~build_turn_prompt
		                                ~user_message
                                      ~speaker:
                                        (match official_checkpoint_resume with
                                         | Some _ -> Keeper_turn_principal.Resumes input_speaker
                                         | None -> Keeper_turn_principal.Spoke input_speaker)
                                      ~opening:
                                        (Keeper_turn_opening.Message
                                           { person_caller
                                           ; dashboard_sender = source.dashboard_sender
                                           })
                                ~repetition_execution
		                                ~skill_snapshot
			                                ~tool_authority
			                                ?user_blocks
			                                ~runtime_id:initial_execution.runtime_id
			                                ~world_observation
		                                ?on_event
		                                ?on_tool_stream_observation
		                                ?on_tool_result_ready
		                                ?approval_gate
		                                ~trajectory_acc
                                ?event_bus
                                ?continuation_channel
                                ~chat_writer:(Lazy.from_val chat_writer)
                                ~release_post:
                                  (Keeper_connector_answer.release_post
                                     ~ground:(fun () ->
                                       Patchbay_walk_host.live_ground ~config:ctx.config)
                                     ~config:ctx.config
                                     ~keeper_name:meta.name
                                     ~operation_id:
                                       (Keeper_chat_operation.Operation_id.to_string operation_id)
                                     ~message)
                                ()))
		            in
                let run_result = settlement.Keeper_agent_run.result in
                let run_result, decided = match gate_resume with
                  | None -> run_result, None
                  | Some admission ->
                    (* Each answered request of an Agent Core run leaves one
                       reading, so an answer counts even when a later request
                       of the same run failed. *)
                    let model_answered =
                      List.exists
                        (fun (attempt : Keeper_turn_spend.attempt) -> attempt.readings <> [])
                        settlement.Keeper_agent_run.spend
                      || (match run_result with
                          | Ok _ -> true
                          | Error error ->
                            Keeper_runtime_failure_route.response_observed
                              (Keeper_unified_turn_failure.failure_route error)) in
                    (* The exits below that keep the request: on another
                       runtime, from a preparation that has to be repaired, and
                       from the checkpoint of a turn that stopped for newer
                       work. A new approval holds the request instead, and so
                       does a person's input. *)
                    let goes_on =
                      List.is_empty !gate_ids
                      && (match run_result with
                          | Error error ->
                            Option.is_some !deferred_lane
                            || (match resume with
                                | Checkpoint _ ->
                                  Option.is_some (Keeper_internal_error.guidance_preparation_failure error)
                                | Admitted_input | Native_call _ | Runtime_retry _ | Gate_decision _ -> false)
                          | Ok {Keeper_agent_run.stop_reason=Runtime_agent.InputRequired _; _} -> false
                          | Ok {Keeper_agent_run.stop_reason=(Runtime_agent.Completed _
                                | Runtime_agent.Yielded_to_durable_stimulus _ | Runtime_agent.Rolled_over _);
                                turn_outcome; _} ->
                            Keeper_turn_outcome.equal turn_outcome
                              Keeper_turn_outcome.Continuation_checkpoint) in
                    let run_result, run_end =
                      Keeper_direct_gate_continuation.finish_run ~config:ctx.config
                        ~keeper_name:meta.name ~operation_id ~model_answered ~goes_on
                        admission run_result in
                    run_result, Some (admission, run_end) in
                (* Every exit below except the success path ran under
                   [keeper_turn_id] and spent what its attempts read. It
                   counts the turn and commits that spend before the
                   keepalive can start another turn. A failed commit is
                   logged and the exit keeps its own outcome: the next turn
                   then resolves from the same cursor and reuses the id, as
                   before this commit existed. *)
                let commit_ended_turn () =
                  match
                    Keeper_turn_spend_commit.commit
                      ~config:ctx.config
                      ~keeper_turn_id
                      ~before:meta
                      ~attempt_spend:settlement.Keeper_agent_run.spend
                      ~settled_start:settlement.Keeper_agent_run.settled_start
                      (Keeper_turn_spend_commit.count_turn meta)
                  with
                  | Ok (_ : Keeper_meta_contract.keeper_meta) -> ()
                  | Error error ->
                    Log.Keeper.warn ~keeper_name:meta.name
                      "direct turn %d ended without committing its spend: %s"
                      keeper_turn_id
                      (Keeper_turn_spend_commit.error_to_string error)
                in
                (* The cause a failed run names when nothing else ends it. *)
                let run_failure_cause err =
                  (Keeper_request_failure.of_core_error
                     (Keeper_internal_error.without_guidance_preparation_authority err)).cause in
                (* A failed chat turn is a turn failure like an autonomous one:
                   it advances the same streak and replaces the same typed
                   cause, so health reads one record whichever lane ran. A
                   provider rest is neither failure nor success in either
                   lane. Called after the turn's own commit, as the autonomous
                   lane does. *)
                let record_turn_failure err =
                  Keeper_unified_turn_failure.record_chat_turn_failure
                    ?failure_release_at:!failure_release_at
                    ~config:ctx.config ~meta ~deferred_runtime_lane:!deferred_lane err in
                (* An ended Gate continuation records its run's failure once,
                   after the turn's own commit, whichever way it ends. The
                   session record lets the next ordinary turn start fresh. *)
                let gate_ending =
                  gate_ending
                    ~failed_run_end:(Keeper_direct_gate_continuation.failed_run_end
                      ~config:ctx.config ~keeper_name:meta.name)
                    ~gate_resume:decided ~run_result in
                match gate_ending with
                | Gate_handed_over why ->
                  Keeper_turn_helpers.finalize_trajectory_acc
                    ~config:ctx.config ~keeper_name:meta.name trajectory_acc
                    (Trajectory.Gated why);
                  commit_ended_turn ();
                  restart_keepalive_after_message_turn ctx meta;
                  Progress.stop_tracking turn_task_id;
                  dispatch_handed_over ~keeper_name:meta.name ~turn_ref
                    (Keeper_direct_gate_continuation.Conversation_elsewhere why)
                | Gate_ended { run_error; ending } ->
                  (match ending with
                   | Ok cause ->
                     let summary = Keeper_request_failure.summary { Keeper_request_failure.cause } in
                     Log.Keeper.warn "direct Gate continuation ended: %s" summary;
                     Keeper_turn_helpers.finalize_trajectory_acc
                       ~config:ctx.config ~keeper_name:meta.name trajectory_acc
                       (Trajectory.Failed summary)
                   | Error (_ : string) -> ());
                  commit_ended_turn ();
                  record_turn_failure run_error;
                  (match ending with
                   | Ok cause ->
                     restart_keepalive_after_message_turn ctx meta;
                     Progress.stop_tracking turn_task_id;
                     dispatch_failed
                       ~class_:Tool_result.Runtime_failure
                       ~turn_ref:(Some turn_ref)
                       cause
                   | Error detail ->
                     Progress.stop_tracking turn_task_id;
                     dispatch_failed
                       ~class_:Tool_result.Runtime_failure
                       ~turn_ref:(Some turn_ref)
                       (Keeper_request_failure.Turn_continuation_unpersisted
                          { stage = Keeper_request_failure.Gate_suspend; detail }))
                | Gate_continues ->
                let source = match run_result with
                  | Ok {Keeper_agent_run.history=Some history; _} ->
                    Ok (Keeper_direct_gate_continuation.Returned_agent_core history)
                  | Ok {Keeper_agent_run.history=None; official_client_settlement=Some settled_session; _} ->
                    (match Keeper_repetition_scope.Execution.snapshot repetition_execution with
                     | Ok frame -> Ok (Keeper_direct_gate_continuation.Returned_official_client {settled_session;frame})
                     | Error error -> Error (Keeper_repetition_snapshot.error_to_string error))
                  | Ok {Keeper_agent_run.history=None; official_client_settlement=None; _} ->
                    Error "official-client producer omitted its settled continuation receipt"
                  | Error run_error ->
                    (match !produced_checkpoint with
                     | Some (_runtime_id,_attempt,Ok snapshot) -> Ok (Keeper_direct_gate_continuation.Captured_agent_core snapshot)
                     | Some (_runtime_id,_attempt,Error detail) -> Error detail
                     | None ->
                       Error ("the run failed before it kept a checkpoint to wait at: "
                         ^ Keeper_request_failure.summary
                             { Keeper_request_failure.cause = run_failure_cause run_error })) in
                let gate_wait = match decided with
                  | Some (_, Keeper_direct_gate_continuation.Taken_along) ->
                    (* The approval that goes along is decided already. A wait
                       for it would be over at once. *)
                    Ok false
                  | Some (_, Keeper_direct_gate_continuation.(Received | Left)) | None ->
                    Keeper_direct_gate_continuation.suspend
                      ~source
                      ?runtime_lane:!deferred_lane
                      ~config:ctx.config ~keeper_name:meta.name ~operation_id
                      ~session_dir ~session_id ~approval_ids:!gate_ids () in
                match gate_wait with
                | Error detail ->
                  commit_ended_turn ();
                  dispatch_failed
                    ~class_:Tool_result.Runtime_failure
                    ~turn_ref:(Some turn_ref)
                    (Keeper_request_failure.Turn_continuation_unpersisted
                       { stage = Keeper_request_failure.Gate_suspend; detail })
                | Ok true ->
                  (* The run stops here for an approval. What the Keeper wrote
                     to the person before it stopped is theirs to read now;
                     the run that resumes writes its own answer. A run that
                     delivered through a tool has no words of its own left. *)
                  let words_before_waiting =
                    match run_result with
                    | Ok { Keeper_agent_run.response_text
                         ; turn_outcome = Keeper_turn_outcome.Visible_reply; _ } -> response_text
                    | Ok { Keeper_agent_run.turn_outcome =
                             ( Keeper_turn_outcome.Continuation_checkpoint
                             | Keeper_turn_outcome.Input_restart
                             | Keeper_turn_outcome.Terminal_effect_settled
                             | Keeper_turn_outcome.Awaiting_gate_approval
                             | Keeper_turn_outcome.Handed_to_next_turn
                             | Keeper_turn_outcome.No_visible_reply ); _ }
                    | Error (_ : Agent_core.Error.t) -> "" in
                  on_continuation_committed ();
                  let () = match Keeper_direct_gate_continuation.reconcile ~config:ctx.config ~meta with
                    | Ok () -> ()
                    | Error detail -> Log.Keeper.warn "direct Gate reconciliation: %s" detail in
                  commit_ended_turn ();
                  restart_keepalive_after_message_turn ctx meta;
                  Progress.stop_tracking turn_task_id;
                  dispatch_ok
                  @@ Tool_result.make_deferred ~tool_name:"masc_keeper_msg"
                    ~start_time:(Tool_timing.start ())
                    ~data:(`Assoc ["reply", `String words_before_waiting;
                      Keeper_turn_outcome.wire_key, `String (Keeper_turn_outcome.to_label Keeper_turn_outcome.Awaiting_gate_approval);
                      Keeper_turn_outcome.turn_ref_wire_key, Ids.Turn_ref.to_yojson turn_ref;
                      "tool_call_evidence", `List []]) ()
                | Ok false ->
		            match run_result with
            | Error _ when Option.is_some !deferred_lane ->
              let deferred = match !deferred_lane with
                | None -> Error "direct runtime continuation was not captured"
                | Some lane -> Keeper_direct_runtime_continuation.defer
                    ~base_path:ctx.config.base_path ~keeper_name:meta.name ~operation_id
                    ~session_dir ~session_id ~dispatch_snapshot lane
                    |> Result.map on_continuation_committed in
              commit_ended_turn ();
              Progress.stop_tracking turn_task_id;
              (match deferred with
               | Error detail ->
                 dispatch_failed
                   ~class_:Tool_result.Runtime_failure
                   ~turn_ref:(Some turn_ref)
                   (Keeper_request_failure.Turn_continuation_unpersisted
                      { stage = Keeper_request_failure.Runtime_continuation_defer; detail })
               | Ok () ->
                 dispatch_ok
                 @@ Tool_result.make_deferred ~tool_name:"masc_keeper_msg"
                   ~start_time:(Tool_timing.start ())
                   ~data:(`Assoc [
                     "reply", `String "";
                     Keeper_turn_outcome.wire_key,
                       `String (Keeper_turn_outcome.to_label Keeper_turn_outcome.Continuation_checkpoint);
                     Keeper_turn_outcome.turn_ref_wire_key, Ids.Turn_ref.to_yojson turn_ref;
                     "tool_call_evidence", `List []]) ())
            | Error _
              when !input_restart_requested ->
              let deferred =
                Keeper_direct_input_restart.defer
                  ~base_path:ctx.config.base_path ~keeper_name:meta.name ~operation_id
                  ~restarts_so_far:input_restarts_used ~now:(Time_compat.now ())
                |> Result.map on_continuation_committed in
              commit_ended_turn ();
              Progress.stop_tracking turn_task_id;
              (match deferred with
               | Error detail ->
                 dispatch_failed
                   ~class_:Tool_result.Runtime_failure
                   ~turn_ref:(Some turn_ref)
                   (Keeper_request_failure.Turn_continuation_unpersisted
                      { stage = Keeper_request_failure.Runtime_continuation_defer; detail })
               | Ok () ->
                 dispatch_ok
                 @@ Tool_result.make_deferred ~tool_name:"masc_keeper_msg"
                   ~start_time:(Tool_timing.start ())
                   ~data:(`Assoc [
                     "reply", `String "";
                     Keeper_turn_outcome.wire_key,
                       `String (Keeper_turn_outcome.to_label Keeper_turn_outcome.Input_restart);
                     Keeper_turn_outcome.turn_ref_wire_key, Ids.Turn_ref.to_yojson turn_ref;
                     "tool_call_evidence", `List []]) ())
            | Error err ->
              let preparation_retained =
                match Keeper_internal_error.guidance_preparation_failure err, resume with
                | Some _, Checkpoint admission ->
                  Keeper_direct_checkpoint_continuation.wait_preparation
                    ~base_path:ctx.config.base_path ~keeper_name:meta.name ~operation_id
                    ~execution_digest:native_binding.execution_digest ~failure:err admission
                  |> Result.map on_continuation_committed
                | Some _, (Admitted_input | Native_call _ | Runtime_retry _ | Gate_decision _)
                | None, _ -> Ok () in
              let e_str = Agent_core.Error.to_string err in
              let cause = match preparation_retained with
                | Ok () -> run_failure_cause err
                | Error detail -> Keeper_request_failure.Turn_continuation_unpersisted
                    {stage=Keeper_request_failure.Checkpoint_retain;detail} in
              Keeper_turn_helpers.finalize_trajectory_acc
                ~config:ctx.config ~keeper_name:meta.name trajectory_acc
                (Trajectory.Failed e_str);
              commit_ended_turn ();
              record_turn_failure err;
              restart_keepalive_after_message_turn ctx meta;
              Progress.stop_tracking turn_task_id;
              dispatch_failed
                ~class_:Tool_result.Runtime_failure
                ~turn_ref:(Some turn_ref)
                cause
            | Ok result ->
              Keeper_turn_helpers.finalize_trajectory_acc
                ~config:ctx.config ~keeper_name:meta.name trajectory_acc
                Trajectory.Completed;
              let execution_outcome =
                Keeper_execution_outcome.create
                  ~lane:Keeper_execution_outcome.Direct
                  result
              in
              let updated_meta =
                match
                  Keeper_unified_turn_success.handle
                    ~config:ctx.config
                    ~meta
                    ~turn_ctx_cell
                    ~observation:world_observation
                    ~latency_ms
                    (* The turn's own verdict, as the receipt recorded it. This
                       used to be [result.runtime_id <> initial_execution.runtime_id]
                       -- the lane walk moving, which [runtime_fallback_applied]
                       already reports -- and it read true on 16 of 33 measured
                       turns that ran one candidate and failed over to none
                       (#37376). *)
                    ~degraded_retry_applied:settlement.Keeper_agent_run.degraded_retry_applied
                    ~degraded_retry_deferred:settlement.Keeper_agent_run.degraded_retry_deferred
                    ~keeper_turn_id
                    ~spend:settlement.Keeper_agent_run.spend
                    ~settled_start:settlement.Keeper_agent_run.settled_start
                    execution_outcome
                with
                | Keeper_unified_turn_success.Completed updated_meta -> updated_meta
              in
              (* The success handler counted this turn in the pulse; row readers redraw. *)
              Keeper_row_broadcast.changed ~keeper_name:meta.name;
              let checkpoint_yield = Keeper_turn_outcome.equal result.turn_outcome
                  Keeper_turn_outcome.Continuation_checkpoint in
              (* The waits the [keeper_receipt_wait] calls of this turn asked
                 for, one entry per request. They are recorded in the
                 transaction that retains the checkpoint, so a turn that asked
                 for them and does not end on a checkpoint cannot keep them:
                 that is an error, not a dropped wait. *)
              let receipt_waits =
                Keeper_receipt_wait_resolution.obligations_of_terminal_effect
                  result.terminal_effect_receipt in
              let retained = match receipt_waits with
                | Error detail -> Error detail
                | Ok receipt_waits ->
                match result.stop_reason with
                | Runtime_agent.InputRequired {request;_} ->
                  let open Result.Syntax in
                  let owner result = Result.map_error Keeper_owner_registry.command_error_to_string result in
                  let* () = match receipt_waits with
                    | [] -> Ok ()
                    | _ :: _ -> Error "a turn cannot wait for a receipt and for input at once" in
                  let* _ = Keeper_owner_registry.defer_direct_input_wait
                      ~base_path:ctx.config.base_path ~keeper_name:meta.name ~operation_id ~request |> owner in
                  Ok (on_continuation_committed ())
                | Runtime_agent.Completed _ | Yielded_to_durable_stimulus _ | Rolled_over _ ->
                if checkpoint_yield then
                  let continuation = match result.history with
                  | Some history -> Keeper_direct_checkpoint_continuation.defer
                      ~base_path:ctx.config.base_path ~keeper_name:meta.name ~operation_id
                      ~session_dir ~session_id ~history ~receipt_waits
                  | None ->
                    (match result.official_client_settlement with
                     | None -> Error "cooperative turn omitted its producer-owned continuation authority"
                     | Some settled_session ->
                       (match Keeper_repetition_scope.Execution.snapshot repetition_execution with
                        | Error error -> Error (Keeper_repetition_snapshot.error_to_string error)
                        | Ok frame -> Keeper_direct_checkpoint_continuation.defer_official
                            ~base_path:ctx.config.base_path ~keeper_name:meta.name ~operation_id
                            ~settled_session ~frame ~receipt_waits))
                  in
                  Result.map on_continuation_committed continuation
                else (match receipt_waits with
                  | [] -> Ok ()
                  | _ :: _ -> Error "the turn asked to wait for a receipt but did not end on a checkpoint") in
              (match retained with
               | Error detail ->
                 dispatch_failed
                   ~class_:Tool_result.Runtime_failure
                   ~turn_ref:(Some turn_ref)
                   (Keeper_request_failure.Turn_continuation_unpersisted
                      { stage = Keeper_request_failure.Checkpoint_retain; detail })
               | Ok () ->
              (* The receipt may have arrived while the turn was ending. A
                 failure here leaves the wait to the next maintenance pass. *)
              (match receipt_waits with
               | Ok (_ :: _) ->
                 (match Keeper_receipt_wait_sweep.after_wait
                          ~base_path:ctx.config.base_path ~keeper_name:meta.name with
                  | Ok () -> ()
                  | Error detail ->
                    Log.Keeper.warn ~keeper_name:meta.name
                      "receipt wait not resolved after the turn: %s" detail)
               | Ok [] | Error _ -> ());
              restart_keepalive_after_message_turn ctx updated_meta;
              Progress.Tracker.complete turn_tracker
                ~message:(Printf.sprintf "Turn completed: %d tool calls" (Keeper_agent_result.tool_call_count result)) ();
              let reply_json =
                let surface_model_used = Keeper_agent_run.runtime_lane_label in
                let tool_call_evidence =
                  result.tool_calls
                  |> List.filter_map (fun detail ->
                         match detail.Keeper_agent_run.route_evidence with
                         | Some _ ->
                             Some
                               (Keeper_agent_run.tool_call_detail_to_json
                                  detail)
                         | None -> None)
                in
                let terminal_effect_fields =
                  match result.terminal_effect_receipt with
                  | Some (Keeper_tool_execution.Surface_post_completed target) ->
                    [ ( Keeper_surface_post.delivery_target_wire_key
                      , Keeper_surface_post.delivery_target_to_yojson
                          (Keeper_surface_post.delivery_target_of_post_target
                             target) )
                    ]
                  | Some (Keeper_tool_execution.Receipt_wait_requested _) | None -> []
                in
                `Assoc ([
                  ("reply", `String result.response_text);
                  ( Keeper_turn_outcome.wire_key,
                    `String
                      (Keeper_turn_outcome.to_label
                         result.turn_outcome) );
                  ("model", `String surface_model_used);
                  ("turns", `Int result.turn_count);
                  ( "tool_call_evidence",
                    `List tool_call_evidence );
                  ( "usage"
                  , Option.fold
                      ~none:`Null
                      ~some:Keeper_usage_resolution.to_json
                      updated_meta.runtime.last_usage_resolution );
                  (* The turn's join key, minted once from the
                     pre-turn snapshot above. The server persists it on the
                     chat row via append_turn ?turn_ref. *)
                  ( Keeper_turn_outcome.turn_ref_wire_key,
                    Ids.Turn_ref.to_yojson turn_ref );
                ] @ terminal_effect_fields)
              in
              (if checkpoint_yield then
                 dispatch_ok
                   (Tool_result.make_deferred ~tool_name:"masc_keeper_msg"
                     ~start_time:(Tool_timing.start ()) ~data:reply_json ())
               else
                 dispatch_ok ?reply_capture:settlement.reply_capture
                   (tool_result_ok_data reply_json)))

))))

(* Turn-observation boundary for the chat lane.

   [mark_turn_started] is the only installer of [current_turn_observation],
   and the composite observer's live-turn projection reads [None] without it.
   Before this wrapper a keeper answering an operator message therefore
   reported no live turn for its whole duration, and the operator queue panel
   rendered "live turn 상세 투영은 아직 없습니다" while the turn was running
   tools. The autonomous lane has carried the same pair since #7122
   ([Keeper_unified_turn.run_keeper_cycle]); this gives the chat lane that
   lifecycle instead of adding a second projection beside it.

   Placed on the admitted body, which is reached only by the Owner operation
   child after its durable Queued-to-Running claim.

   [mark_turn_finished] is idempotent and runs on both the normal and the
   exceptional exit. Its own failure must not replace the turn's result or
   mask an in-flight cancellation, so it is swallowed and logged the way the
   autonomous lane's turn cleanup does. *)
let run_keeper_invocation_turn_admitted
      ~operation_id
      ~input_speaker
      ~input_writers
      ~input_marker
      ?on_text_delta
      ?on_event
      ?on_tool_stream_observation
      ?on_tool_result_ready
      ?approval_gate
      ?event_bus
      ?continuation_channel
      ~chat_writer
      ~direct_message
      ctx
  : dispatch
  =
  let base_path = ctx.config.base_path in
  let name = Keeper_invocation_contract.direct_message_target_name direct_message in
  (* The turn's number is spent with the Owner before the observation names
     it and before the body writes under it (#52839). *)
  match Keeper_turn_allocation.allocate ~config:ctx.config ~keeper_name:name with
  (* A name with no Keeper behind it is refused the way [ensure_keeper_exists]
     refuses it in the body: the caller named something absent. *)
  | Error (Keeper_turn_allocation.Keeper_absent _) ->
    dispatch_failed
      ~class_:Tool_result.Workflow_rejection
      (Keeper_request_failure.Keeper_meta_unresolved
         { keeper = name; detail = keeper_absent_detail ~config:ctx.config name })
  | Error (Keeper_turn_allocation.Owner_refused _ as error) ->
    let { Keeper_request_failure.cause } =
      Keeper_request_failure.of_core_error
        (Keeper_turn_allocation.to_core_error ~config:ctx.config ~keeper_name:name error)
    in
    dispatch_failed ~class_:Tool_result.Runtime_failure cause
  | Ok keeper_turn_id ->
  let observation_token = Keeper_turn_observation_token.fresh () in
  Keeper_registry.mark_turn_started
    ~observation_token
    ~base_path
    ~wake:Keeper_registry.Chat_request
    ~turn_id:keeper_turn_id
    name;
  (* [mark_turn_started] above has no counterpart unless this runs. Since
     #15932 put the turn body inside [turn_sw], a cancelled turn cancels this
     too, and [mark_turn_finished] is a registry file write: an Eio call made
     under a cancelled context raises before writing. Skipping it leaves
     [current_turn_observation] set, so the keeper reads as mid-turn after its
     turn ended, and [last_completed_turn] never freezes.

     The write takes the keeper key lock, which raises [Flock_timeout] rather
     than waiting forever, so [protect] cannot park the caller.

     [Cancelled] is logged like any other failure. Swallowing it silently is
     what let the same shape lose sandbox containers unnoticed (#30590). *)
  (* Keep the acknowledged Owner write even if later projection or cleanup
     raises. The tool result may carry a visible question for the same wait. *)
  let continuation_committed = ref false in
  let on_continuation_committed () = continuation_committed := true in
  (* The turn's ref once its first request was built: the id its [Turn_closed]
     patchbay event takes. The prompt builder sets it. *)
  let first_request_turn = ref None in
  let on_first_request_built turn_ref = first_request_turn := Some turn_ref in
  let finish outcome =
    (try
       Eio.Cancel.protect (fun () ->
         Keeper_registry.mark_turn_finished ~outcome ~observation_token ~base_path name)
     with
     | exn -> (* cancel-guard-ok: the body is Eio.Cancel.protect, so the ambient cancellation cannot fire inside it. *)
       Keeper_context_core.log_keeper_exn ~label:"mark_turn_finished in chat turn cleanup" exn);
    Patchbay_runtime.on_keeper_turn_finished ~config:ctx.config ~keeper_name:name
      ~turn:!first_request_turn
  in
  let invoke () =
    run_keeper_invocation_turn_admitted_inner
      ~on_continuation_committed
      ~on_first_request_built
      ~observation_token
      ~keeper_turn_id
      ~operation_id
      ~input_speaker
      ~input_writers
      ~input_marker
      ?on_text_delta
      ?on_event
      ?on_tool_stream_observation
      ?on_tool_result_ready
      ?approval_gate
      ?event_bus
      ?continuation_channel
      ~chat_writer
      ~direct_message
      ctx
  in
  run_observed_dispatch ~name
    ~continuation_committed:(fun () -> !continuation_committed) ~finish invoke
;;

let handle_keeper_msg_admitted
      ~operation_id
      ~admission_token:_
      ~input_speaker
      ~input_writers
      ~input_marker
      ?on_text_delta
      ?on_event
      ?on_tool_stream_observation
      ?on_tool_result_ready
      ?approval_gate
      ?event_bus
      ?continuation_channel
      ~chat_writer
      ctx
      direct_message
  =
  run_keeper_invocation_turn_admitted
    ~operation_id
    ~input_speaker
    ~input_writers
    ~input_marker
    ?on_text_delta
    ?on_event
    ?on_tool_stream_observation
    ?on_tool_result_ready
    ?approval_gate
    ?event_bus
    ?continuation_channel
    ~chat_writer
    ~direct_message
    ctx
;;
