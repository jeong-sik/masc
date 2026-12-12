module Producer = Keeper_input_checkpoint_producer

type source =
  | Native_continuation
  | Keeper_checkpoint of Agent_core.Checkpoint.t option

type input_owner =
  | Native_owner
  | Keeper_owner of (Producer.t, Producer.error) result

(* A tail save returns just the tail in [stored]. Its content digest
   covers the whole history and its head digest identifies the layout. *)
type persisted =
  { stage : Agent_core.Agent.checkpoint_stage
  ; stored : Agent_core.Checkpoint.t
  ; content_digest : Agent_core.Checkpoint_objects.digest
  ; head_digest : Agent_core.Checkpoint_objects.digest
  }

type t =
  { keeper_name : string
  ; session_dir : string
  ; trace_id : Keeper_id.Trace_id.t
  ; turn_id : int
  ; turn_log : Keeper_turn_log_turn.t
  ; history : Keeper_turn_history.t
  ; cadence : Keeper_checkpoint_cadence.state
  ; clock : Mtime_clock.counter
  ; progress : Keeper_checkpoint_progress.t
  ; mutable last_persisted : persisted option
  ; mutable input_owner : input_owner
  ; working_context : Yojson.Safe.t option
  ; on_stage : (Agent_core.Agent.checkpoint_stage -> unit) option
  }

let create ~base_path ~keeper_name ~session_dir ~trace_id ~turn_id ~turn_log
    ~source ~history ~working_context ?on_stage () =
  let clock = Mtime_clock.counter () in
  let input_owner = match source with
    | Native_continuation -> Native_owner
    | Keeper_checkpoint source ->
        Keeper_owner
          (Producer.prepare ~base_path ~keeper_name ~session_dir ~trace_id
             ~source:(Option.map (Keeper_turn_history.with_checkpoint history) source))
  in
  { keeper_name; session_dir; trace_id; turn_id; turn_log; history
  ; cadence = Keeper_checkpoint_cadence.create ()
  ; clock
  ; progress = Keeper_checkpoint_progress.create ()
  ; last_persisted = None
  ; input_owner; working_context; on_stage
  }

let progress t = t.progress
let last_persisted t = Option.map (fun persisted -> persisted.stored) t.last_persisted

let saved_tool_boundary_is_current t ~turn =
  match t.last_persisted with
  | Some { stage = After_tool_results_appended | After_context_injection; stored; content_digest; head_digest }
    when stored.turn_count = turn ->
    (match
       Keeper_checkpoint_store.load_agent_core_content_digest ~session_dir:t.session_dir
         ~saved_head_digest:head_digest
         ~session_id:(Keeper_id.Trace_id.to_string t.trace_id)
     with
     | Error _ -> false
     | Ok current -> String.equal (current :> string) (content_digest :> string))
  | Some
      { stage =
          ( After_assistant_collected | After_input_wait_changed
          | After_rejected_response_dropped | After_tool_results_appended
          | After_context_injection )
      ; _
      }
  | None -> false
let elapsed_s t = Mtime.Span.to_float_ns (Mtime_clock.count t.clock) /. 1e9

let observe_stop_reason t hooks =
  let after_turn = function
    | Agent_core.Hooks.AfterTurn { response; _ } ->
        Keeper_checkpoint_cadence.observe_assistant_stop_reason t.cadence
          ~stop_reason:response.stop_reason;
        Agent_core.Hooks.Continue
    | AfterRestoredTurn _ | BeforeTurn _ | BeforeTurnParams _ | PreToolUse _
    | PostToolUse _ | PostToolUseFailure _ | OnStop _ | OnError _ | OnToolError _ ->
        Agent_core.Hooks.Continue
  in
  Agent_core.Hooks.compose
    ~outer:{ Agent_core.Hooks.empty with after_turn = Some after_turn } ~inner:hooks

let history_of t checkpoint = Keeper_turn_history.with_checkpoint t.history checkpoint
let history_as_saved t stored written = Keeper_turn_history.as_saved t.history stored written

let write t ~boundary ~stage_label checkpoint =
  let started_at = Time_compat.now () in
  let started_mono = Mtime_clock.now () in
  let result =
    Keeper_turn_history.save
      ~keeper_name:t.keeper_name ~session_dir:t.session_dir
      ~history_retained:(Runtime_params.get Runtime_settings.keeper_checkpoint_history_retained)
      ~boundary (Keeper_turn_history.with_checkpoint t.history checkpoint)
  in
  let finished_mono = Mtime_clock.now () in
  let finished_at = Time_compat.now () in
  let duration_ms =
    Mtime.Span.to_float_ns (Mtime.span started_mono finished_mono) /. 1_000_000.
  in
  Log.Keeper.info ~keeper_name:t.keeper_name ~turn_id:t.turn_id
    "checkpoint_save trace_id=%s stage=%s turn_count=%d start_s=%.6f end_s=%.6f duration_ms=%.3f %s"
    checkpoint.session_id stage_label checkpoint.turn_count
    started_at finished_at duration_ms (Keeper_checkpoint_store.save_result_log_fields result);
  result

type closing =
  | Closes_the_turn
  | Leaves_the_last_round_open

let closing_of_stop_reason : Runtime_agent.stop_reason -> closing = function
  | Rolled_over _ -> Leaves_the_last_round_open
  | Completed _ | Yielded_to_durable_stimulus _ | InputRequired _ -> Closes_the_turn

(* The last assistant message opens the round the model has not read: its
   tool calls, then their results. With none, there is no such round and
   every message closes. *)
let last_round_start (messages : Agent_core.Types.message list) =
  let count, last_assistant =
    List.fold_left
      (fun (index, last) (message : Agent_core.Types.message) ->
         match message.role with
         | Agent_core.Types.Assistant -> index + 1, Some index
         | Agent_core.Types.System | Agent_core.Types.User | Agent_core.Types.Tool ->
           index + 1, last)
      (0, None) messages
  in
  Option.value last_assistant ~default:count

let save_closing t closing (checkpoint : Agent_core.Checkpoint.t) =
  let boundary : Agent_core.Checkpoint_objects.boundary =
    match closing with
    | Closes_the_turn -> Turn_closes
    | Leaves_the_last_round_open ->
      Turn_closes_before { open_from = last_round_start checkpoint.messages }
  in
  write t ~boundary ~stage_label:"finalize" checkpoint

let persist t ~stage ~stage_label checkpoint =
  match write t ~boundary:Agent_core.Checkpoint_objects.Turn_continues ~stage_label checkpoint with
  | Ok (Keeper_checkpoint_store.Saved { checkpoint = stored; content_digest; head_digest; _ }) ->
      Keeper_turn_log_turn.note_open_save t.turn_log;
      Keeper_checkpoint_cadence.record_persisted t.cadence ~stage ~checkpoint ~now_s:(elapsed_s t);
      t.last_persisted <- Some { stage; stored; content_digest; head_digest };
      Keeper_checkpoint_progress.record_saved t.progress stage;
      Ok ()
  | Ok (Keeper_checkpoint_store.Stale_noop _) ->
      (match stage with
       | Agent_core.Agent.After_input_wait_changed ->
           Error "input-wait checkpoint did not replace the current owner"
       | After_assistant_collected | After_tool_results_appended
       | After_context_injection | After_rejected_response_dropped -> Ok ())
  | Error _ as error -> error

let save_stage t ~stage checkpoint =
  let min_interval_sec = Runtime_params.get Runtime_settings.keeper_checkpoint_save_min_interval_sec in
  let stage_label = Agent_core.Agent.checkpoint_stage_to_string stage in
  match Keeper_checkpoint_cadence.decide t.cadence ~stage ~checkpoint
          ~now_s:(elapsed_s t) ~min_interval_sec with
  | Keeper_checkpoint_cadence.Skip reason ->
      Log.Keeper.info ~keeper_name:t.keeper_name ~turn_id:t.turn_id
        "checkpoint_save trace_id=%s stage=%s turn_count=%d duration_ms=0.000 outcome=skipped reason=%s"
        (Keeper_id.Trace_id.to_string t.trace_id) stage_label checkpoint.turn_count
        (Keeper_checkpoint_cadence.skip_reason_to_string reason);
      Ok ()
  | Keeper_checkpoint_cadence.Persist -> persist t ~stage ~stage_label checkpoint

let publish_input t stage checkpoint =
  match stage with
  | Agent_core.Agent.After_input_wait_changed ->
      (match t.input_owner with
       | Native_owner -> Ok ()
       | Keeper_owner (Error error) -> Error (Producer.error_to_string error)
       | Keeper_owner (Ok producer) ->
           let result =
             Producer.publish_autonomous producer (Keeper_turn_history.with_checkpoint t.history checkpoint)
           in
           t.input_owner <- Keeper_owner result;
           (match result with
            | Ok _ -> Ok ()
            | Error error -> Error (Producer.error_to_string error)))
  | After_assistant_collected | After_tool_results_appended | After_context_injection
  | After_rejected_response_dropped -> Ok ()

let sink t (snapshot : Agent_core.Agent.checkpoint_snapshot) =
  Option.iter (fun observe -> observe snapshot.stage) t.on_stage;
  (* Agent Core has no Keeper session identity. Stamp it and the working
     context carried by this turn before either owner sees the checkpoint. *)
  let checkpoint =
    { snapshot.checkpoint with
      session_id = Keeper_id.Trace_id.to_string t.trace_id
    ; working_context = (match t.working_context with
        | Some _ as context -> context
        | None -> snapshot.checkpoint.working_context)
    }
  in
  Result.bind (publish_input t snapshot.stage checkpoint)
    (fun () -> save_stage t ~stage:snapshot.stage checkpoint)

let flush_deferred t =
  match Keeper_checkpoint_cadence.take_deferred t.cadence with
  | None -> ()
  | Some (stage, checkpoint) ->
      let stage_label = "flush_deferred:" ^ Agent_core.Agent.checkpoint_stage_to_string stage in
      (try
         match persist t ~stage ~stage_label checkpoint with
         | Ok () -> ()
         | Error detail ->
             Log.Keeper.warn ~keeper_name:t.keeper_name ~turn_id:t.turn_id
               "failed to flush deferred mid-turn checkpoint (%s): %s" stage_label detail
       with
       | exn ->
           Llm_provider.Reserved_exn.reraise_if_reserved exn;
           Log.Keeper.warn ~keeper_name:t.keeper_name ~turn_id:t.turn_id
             "deferred mid-turn checkpoint flush raised (%s): %s"
             stage_label (Printexc.to_string exn))

let with_dispatch t dispatch =
  Eio.Switch.run (fun sw ->
    Eio.Switch.on_release sw (fun () -> flush_deferred t);
    match t.input_owner with
    | Keeper_owner (Error error) -> Error (Agent_core.Error.Internal (Producer.error_to_string error))
    | Native_owner | Keeper_owner (Ok _) -> dispatch ())
