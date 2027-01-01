(** Keeper_turn -- keeper lifecycle and message-turn handlers.

    A chat request's turn runs in four steps: {!Keeper_direct_turn_start} reads
    what it starts from, {!Keeper_direct_turn_prompt} what its model reads
    beside the message, {!Keeper_agent_run.run_turn} asks the runtimes, and
    {!Keeper_direct_turn_end} settles what they left behind. *)

open Keeper_meta_contract
module Start = Keeper_direct_turn_start
module Outcome = Keeper_request_outcome
module Gate = Keeper_direct_gate_continuation

type tool_result = Keeper_types_profile.tool_result

let handle_keeper_up = Keeper_turn_up.handle_keeper_up
let handle_keeper_down = Keeper_turn_lifecycle.handle_keeper_down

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
  Keeper_meta_contract.runtime_route ~keeper_name:meta.name
  |> Result.map_error (fun missing ->
    Printf.sprintf
      "keeper %s: %s"
      meta.name
      (Keeper_meta_contract.missing_runtime_route_to_string missing))

(* The Owner's acknowledged continuation wins even when a later projection
   fails. Decide once, before leaving the span, and carry that same outcome
   to registry cleanup. *)
let observe_dispatch ~continuation_committed (dispatch : Outcome.t) =
  let fail error_type =
    Otel_spans.mark_error ~error_type;
    Keeper_transition_audit.Turn_failed
  in
  if continuation_committed then Keeper_transition_audit.Turn_deferred
  else
    match dispatch with
    | Turn_answered { turn_outcome; _ } ->
      if Keeper_turn_outcome.answer_comes_later turn_outcome
      then Keeper_transition_audit.Turn_deferred
      else Keeper_transition_audit.Turn_substantive
    | Turn_failed { failure; _ } ->
      fail (Keeper_request_failure.Failure_kind.to_wire
              (Keeper_request_failure.failure_kind failure))
;;

let run_observed_dispatch ~name ~continuation_committed ~finish invoke =
  Keeper_turn_span.finish ~continuation_committed ~record:(Option.iter finish) (fun () ->
    Otel_spans.with_span
      ~name:"keeper_turn"
      ~attrs:[ "keeper.name", `String name; "masc.turn_type", `String "direct" ]
      (* One trace for each turn, as in [Otel_genai.with_keeper_turn_span]. *)
      ~force_new_trace_id:true
      (fun _trace_id ->
         Keeper_turn_span.observe ~continuation_committed
           ~on_return:(fun dispatch ->
             Some (observe_dispatch ~continuation_committed:(continuation_committed ()) dispatch))
           invoke))
;;

module For_testing = struct
  let run_observed_dispatch = run_observed_dispatch
end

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

let preflight_keeper_invocation (ctx : _ Keeper_types_profile.context) request =
  let name = Keeper_invocation_contract.target_name request in
  match Keeper_turn_setup.ensure_keeper_exists ~ctx ~name with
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
    [handle_keeper_msg_admitted].  It only restores FSM observability so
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

(* -- A chat request's turn --------------------------------------------------- *)

(* Runs [body] as the Keeper's live turn: under its span, observed in the
   registry from here to its end, and closed for Patchbay. Without
   [mark_turn_started] a Keeper that answers a chat message reads as idle. *)
let as_live_turn ~(config : Workspace.config) ~name ~keeper_turn_id body =
  let base_path = config.base_path in
  let observation_token = Keeper_turn_observation_token.fresh () in
  Keeper_registry.mark_turn_started ~observation_token ~base_path
    ~wake:Keeper_registry.Chat_request ~turn_id:keeper_turn_id name;
  (* Set once the Owner saved the request to go on later. A projection or a
     cleanup that raises after that does not take it back. *)
  let continuation_committed = ref false in
  (* The turn's ref once its first request was built: the id its [Turn_closed]
     patchbay event takes. *)
  let first_request_turn = ref None in
  (* [mark_turn_finished] writes a file, and an Eio call under a cancelled
     context raises before it writes: the Keeper would read as mid-turn after
     its turn ended. The write raises [Flock_timeout] instead of waiting
     forever, so [protect] cannot park the caller. A failure is logged, also a
     cancellation (#30590), and does not replace the turn's outcome. *)
  let finish outcome =
    (try
       Eio.Cancel.protect (fun () ->
         Keeper_registry.mark_turn_finished ~outcome ~observation_token ~base_path name)
     with
     | exn -> (* cancel-guard-ok: the body is Eio.Cancel.protect, so the ambient cancellation cannot fire inside it. *)
       Keeper_context_core.log_keeper_exn ~label:"mark_turn_finished in chat turn cleanup" exn);
    Patchbay_runtime.on_keeper_turn_finished ~config ~keeper_name:name ~turn:!first_request_turn
  in
  run_observed_dispatch ~name
    ~continuation_committed:(fun () -> !continuation_committed)
    ~finish
    (fun () ->
       body ~observation_token
         ~on_continuation_committed:(fun () -> continuation_committed := true)
         ~on_first_request_built:(fun turn_ref -> first_request_turn := Some turn_ref))
;;

(* A turn that can ask its runtimes. *)
type ready =
  { start : Start.t
  ; model_choice : Keeper_model_choice.t option
  ; execution : Keeper_turn_runtime_budget.runtime_execution
  ; recent_conversation : Keeper_world_observation_message_scope.recent_direct_line list
  ; progress : Progress.Tracker.t
  }

let progress_of_turn name =
  Progress.Tracker.create
    ~task_id:(Printf.sprintf "keeper_turn_%s_%d" name (int_of_float (Time_compat.now () *. 1000.0)))
    ~about:(Keeper_event_topic.of_keeper_name name) ~total_steps:5
;;

let make_ready
      ~(ctx : _ Keeper_types_profile.context)
      ~keeper_turn_id
      ~operation_id
      ~input_speaker
      ~input_writers
      direct_message
  =
  let open Result.Syntax in
  let config = ctx.config in
  let name = Keeper_invocation_contract.direct_message_target_name direct_message in
  let* start = Start.admit ~ctx ~keeper_turn_id ~operation_id name in
  let { Start.meta; turn_ref; source; resume; _ } = start in
  let goes_on = Keeper_turn_resume.goes_on resume in
  let failed error = Outcome.of_core_error ~turn_ref error in
  let progress = progress_of_turn name in
  Progress.Tracker.step progress ~message:"Preparing keeper turn configuration" ();
  let* runtime_id =
    (match Keeper_turn_resume.runtime_id resume with
     | Some runtime_id -> Ok runtime_id
     | None -> resolve_turn_runtime_id meta)
    |> Result.map_error (fun detail ->
      Outcome.failed ~turn_ref (Keeper_request_failure.Runtime_selection_failed { detail }))
  in
  let recent_conversation =
    Keeper_direct_turn_prompt.recent_conversation ~config ~meta ~goes_on direct_message
  in
  (* The writers of the rendered input and of the recent conversation go on the
     session record before any runtime reads them (RFC
     a-turn-that-read-others-text-asks-before-acting-outward §3.5). *)
  let record_writers =
    if goes_on
    then Keeper_tool_entry.record_continuation_writers
    else Keeper_tool_entry.record_turn_writers ~keeper_turn_id
  in
  let* () =
    (* A clear is refused while a chat request waits for its approval or its
       receipt. One that has not started waits through it, and what the Keeper
       sent to itself was written in the conversation that ended. *)
    record_writers ~config ~meta
      ~made_in:(Keeper_earlier_turns.of_speaker ~keeper_name:meta.name input_speaker)
      (input_writers @ Keeper_world_observation_message_scope.writers recent_conversation)
    |> Result.map_error failed
  in
  Progress.Tracker.step progress ~message:"Building turn prompt" ();
  (* The sender's preference holds for the first run of their input. A request
     that goes on keeps the path it was on. *)
  let model_choice =
    if goes_on then None else Option.bind source.model_choice (fun (choice : Keeper_chat_operation_payload.discord_selection) ->
        choice.preferred)
  in
  let+ execution =
    Keeper_unified_turn_pre_dispatch.build_direct_runtime_execution ~model_choice ~meta ~runtime_id
      ~deferred_runtime_lane:(Keeper_turn_resume.runtime_lane resume)
    |> Result.map_error failed
  in
  { start; model_choice; execution; recent_conversation; progress }
;;

let turn_instructions direct_message =
  match Keeper_invocation_contract.direct_message_turn_instructions direct_message with
  | Some _ as instructions -> instructions
  | None ->
    Option.bind
      (Keeper_invocation_contract.direct_message_surface_context direct_message)
      surface_context_to_instructions
;;

(* What the runtime gets as the person's words. A client that goes on in its
   own session has them there and gets a cue instead. *)
let user_message (start : Start.t) ~message =
  let open Result.Syntax in
  let* () =
    Keeper_turn_resume.consume start.resume start.binding
    |> Result.map_error (fun detail -> Agent_core.Error.Internal detail)
  in
  if Keeper_turn_resume.goes_on_in_client start.resume
  then
    Keeper_direct_checkpoint_continuation.official_resume_message
      ~operation_id:start.binding.operation_id
    |> Result.map_error
         (Keeper_internal_error.guidance_preparation_unavailable
            ~field:Prompt_names.keeper_official_client_resume)
  else Ok message
;;

(* Runs only in the Keeper Owner's child, after it claimed the operation: the
   run and the writes after it both stay inside the child, or a concurrent turn
   could overwrite the checkpoint and take [total_turns] back. *)
let handle_keeper_msg_admitted
      ~operation_id
      ~admission_token:_
      ~input_speaker
      ~input_writers
      ~input_marker
      ?on_event
      ?on_tool_stream_observation
      ?on_tool_result_ready
      ?approval_gate
      ?event_bus
      ?continuation_channel
      ~chat_writer
      (ctx : _ Keeper_types_profile.context)
      direct_message
  =
  let config = ctx.config in
  let name = Keeper_invocation_contract.direct_message_target_name direct_message in
  (* The turn's number is spent with the Owner before the observation names it
     and before the turn writes under it (#52839). *)
  match Keeper_turn_allocation.allocate ~config ~keeper_name:name with
  | Error (Keeper_turn_allocation.Keeper_absent _) ->
    Outcome.unknown_keeper ~keeper_name:name (Keeper_turn_setup.keeper_absent_detail ~config name)
  | Error (Keeper_turn_allocation.Owner_refused _ as error) ->
    Outcome.of_core_error (Keeper_turn_allocation.to_core_error ~config ~keeper_name:name error)
  | Ok keeper_turn_id ->
    as_live_turn ~config ~name ~keeper_turn_id
    @@ fun ~observation_token ~on_continuation_committed ~on_first_request_built ->
    (match
       make_ready ~ctx ~keeper_turn_id ~operation_id ~input_speaker ~input_writers direct_message
     with
     | Error outcome -> outcome
     | Ok { start; model_choice; execution; recent_conversation; progress } ->
       let { Start.meta; turn_ref; binding; source; resume; approval; _ } = start in
       let message =
         Keeper_invocation_contract.prompt
           (Keeper_invocation_contract.direct_message_request direct_message)
       in
       (* One operation owns the repetition state across all provider attempts,
          including official clients that return no Agent Core checkpoint. *)
       let repetition = Keeper_repetition_scope.Execution.direct_operation operation_id in
       let preview =
         Keeper_turn_preview.reset ~base_path:config.base_path ~keeper_name:meta.name
           ~execution_scope:(Some (Keeper_repetition_scope.Execution.scope repetition))
           ~turn_ref:(Some turn_ref) ~now:(Time_compat.now ())
           ~redaction:
             (Keeper_secret_redaction.snapshot_waiting ~base_path:config.base_path
                ~keeper_name:meta.name)
       in
       Keeper_turn_preview.note_work_context ~writer:preview
         { task_id = Keeper_runtime_contract.current_task_id_opt meta; start_reasons = [] };
       Keeper_preparation_runtime_observation.with_turn ~config ~keeper_name:meta.name ~preview
       @@ fun () ->
       let prompt =
         Keeper_direct_turn_prompt.observe ~config ~preview
           ~input_source:
             (Keeper_direct_input_source.of_admitted_input ~operation_id ~speaker:input_speaker
                ~input_marker)
           ~turn_instructions:(turn_instructions direct_message) ~recent_conversation
           ~reply_route:continuation_channel start
       in
       Progress.Tracker.step progress
         ~message:(Printf.sprintf "Executing Agent.run for %s" name) ();
       let in_client = Keeper_turn_resume.goes_on_in_client resume in
       let asked_approvals = ref [] in
       let deferred_lane = ref None in
       let lane_terminal_error = ref None in
       let runtime_attempt_errors = ref [] in
       let last_checkpoint = ref None in
       let asked_to_start_over = ref false in
       let operation_start : Keeper_walk_deferral.operation_start =
         match resume with
         | Admitted_input ->
           From_admitted_input
             { on_input_restart =
                 (fun () ->
                   (* The store takes no restart from a request that still
                      owes an approval. *)
                   let admitted =
                     Option.is_none approval
                     && Keeper_direct_input_restart.admits
                          ~restarts_so_far:start.input_restarts_used
                   in
                   if admitted then asked_to_start_over := true;
                   admitted)
             }
         | Runtime_retry _ -> From_runtime_retry
         | Native_call _ | Checkpoint _ | Gate_decision _ -> From_other_continuation
       in
       let turn_ctx_cell = Keeper_tool_call_log.create_turn_ctx_cell () in
       let settlement, latency_ms =
         Keeper_direct_native_continuation.reconcile_after_dispatch binding @@ fun () ->
         Inference_utils.timed @@ fun () ->
         match user_message start ~message with
         | Error error -> Keeper_agent_run.not_dispatched error
         | Ok user_message ->
           run_direct_turn_with_fsm ~base_path:config.base_path ~keeper_name:meta.name
             ~turn_id:keeper_turn_id
           @@ fun () ->
           Keeper_agent_run.run_turn
             ~config
             ~meta
             ~profile_defaults:start.profile_defaults
             ~turn_group:prompt.turn_group
             ~publication_recovery:start.publication_recovery
             ~base_dir:start.base_dir
             ~keeper_turn_id
             ~turn_ctx_cell
             ~preview
             ~observation_token
             ~repetition_execution:repetition
             ~resume
             ~native_binding:binding
             ?official_task_reference:
               (Option.map
                  (fun original_turn ->
                     Keeper_official_task_reference.create ~operation_id ~message ~original_turn)
                  (Keeper_turn_resume.official_original_turn resume))
             ~opening:
               (Keeper_turn_opening.Message
                  { person_caller = source.person_caller
                  ; dashboard_sender = source.dashboard_sender
                  })
             ?origin_turn_ref:source.origin_turn_ref
             ~speaker:
               (if in_client
                then Keeper_turn_principal.Resumes input_speaker
                else Keeper_turn_principal.Spoke input_speaker)
             ~user_message
             ?user_blocks:
               (if in_client
                then None
                else Keeper_invocation_contract.direct_message_user_agent_core_blocks direct_message)
             ~build_turn_prompt:(fun ~base_system_prompt:_ ~messages:_ ->
               let written = prompt.write () in
               on_first_request_built turn_ref;
               written)
             ~skill_snapshot:prompt.skill_snapshot
             ~tool_authority:prompt.tool_authority
             ~world_observation:prompt.world_observation
             ~approval_admission:(Keeper_approval_origin.Direct_request operation_id)
             ?approval_gate
             ?hitl_resolutions:
               (Option.map
                  (fun admission ->
                     Keeper_hitl_resolution_batch.singleton (Gate.resolution admission))
                  approval)
             ~on_gate_deferred:(fun approval_id ->
               asked_approvals := approval_id :: !asked_approvals)
             ?on_gate_evidence_admitted:
               (Option.bind approval (fun admission ->
                  Option.map
                    (fun (_ : Keeper_turn_history.installed) checkpoint ->
                       Gate.discharge ~config ~keeper_name:meta.name ~operation_id
                         ~user_message:message ~checkpoint admission)
                    (Gate.installed admission)))
             ~runtime_id:execution.runtime_id
             ~max_context:execution.max_context
             ?model_choice
             ?deferred_runtime_lane:(Keeper_turn_resume.runtime_lane resume)
             ~runtime_retry_deferral:
               { Keeper_walk_deferral.continuation =
                   Keeper_walk_deferral.Resume_operation_checkpoint
                     { operation_id; start = operation_start }
               ; on_deferred = (fun lane -> deferred_lane := Some lane)
               }
             ~on_runtime_attempt_failed:(fun ~runtime_id ~dispatch ~error ->
               runtime_attempt_errors
               := ({ runtime_id; dispatch; error }
                   : Keeper_unified_turn_types.runtime_attempt_error)
                  :: !runtime_attempt_errors)
             ~on_runtime_lane_terminal_error:(fun terminal ->
               lane_terminal_error := Some terminal)
             ~on_produced_checkpoint:(fun ~runtime_id:_ ~attempt:_ history ->
               last_checkpoint
               := Some
                    (Keeper_turn_history.exact_snapshot ~expected_session_id:meta.runtime.trace_id
                       history
                     |> Result.map_error (fun _ -> "producer checkpoint capture failed")))
             ?on_event
             ?on_tool_stream_observation
             ?on_tool_result_ready
             ?event_bus
             ?continuation_channel
             ~chat_writer:(Lazy.from_val chat_writer)
             ~release_post:
               (Keeper_connector_answer.release_post
                  ~ground:(fun () -> Patchbay_walk_host.live_ground ~config)
                  ~config ~keeper_name:meta.name
                  ~operation_id:(Keeper_chat_operation.Operation_id.to_string operation_id)
                  ~message)
             ()
       in
       Keeper_direct_turn_end.settle ~ctx ~on_continuation_committed ~progress start
         { settlement
         ; latency_ms
         ; turn_ctx_cell
         ; world_observation = prompt.world_observation
         ; repetition
         ; asked_approvals = !asked_approvals
         ; deferred_lane = !deferred_lane
         ; lane_terminal_error = !lane_terminal_error
         ; runtime_attempt_errors = List.rev !runtime_attempt_errors
         ; last_checkpoint = !last_checkpoint
         ; asked_to_start_over = !asked_to_start_over
         })
;;
