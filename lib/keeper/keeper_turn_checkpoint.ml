type t =
  { keeper_name : string
  ; session_dir : string
  ; trace_id : Keeper_id.Trace_id.t
  ; turn_id : int
  ; turn_log : Keeper_turn_log_turn.t
  ; cadence : Keeper_checkpoint_cadence.state
  ; clock : Mtime_clock.counter
  ; progress : Keeper_checkpoint_progress.t
  ; mutable last_persisted : Agent_core.Checkpoint.t option
  }

let create ~keeper_name ~session_dir ~trace_id ~turn_id ~turn_log =
  { keeper_name; session_dir; trace_id; turn_id; turn_log
  ; cadence = Keeper_checkpoint_cadence.create ()
  ; clock = Mtime_clock.counter ()
  ; progress = Keeper_checkpoint_progress.create ()
  ; last_persisted = None
  }

let progress t = t.progress
let last_persisted t = t.last_persisted
let elapsed_s t = Mtime.Span.to_float_ns (Mtime_clock.count t.clock) /. 1e9

let observe_assistant_stop_reason t stop_reason =
  Keeper_checkpoint_cadence.observe_assistant_stop_reason t.cadence ~stop_reason

let persist t ~stage ~stage_label checkpoint =
  let started_at = Time_compat.now () in
  let started_mono = Mtime_clock.now () in
  let result =
    Keeper_checkpoint_store.save_agent_core_for_keeper
      ~keeper_name:t.keeper_name ~session_dir:t.session_dir
      ~history_retained:(Runtime_params.get Runtime_settings.keeper_checkpoint_history_retained)
      ~boundary:Agent_core.Checkpoint_objects.Turn_continues checkpoint
  in
  let finished_mono = Mtime_clock.now () in
  let finished_at = Time_compat.now () in
  let duration_ms =
    Mtime.Span.to_float_ns (Mtime.span started_mono finished_mono) /. 1_000_000.
  in
  Log.Keeper.info ~keeper_name:t.keeper_name ~turn_id:t.turn_id
    "checkpoint_save trace_id=%s stage=%s turn_count=%d start_s=%.6f end_s=%.6f duration_ms=%.3f %s"
    (Keeper_id.Trace_id.to_string t.trace_id) stage_label checkpoint.turn_count
    started_at finished_at duration_ms (Keeper_checkpoint_store.save_result_log_fields result);
  match result with
  | Ok (Keeper_checkpoint_store.Saved { checkpoint = stored; _ }) ->
      Keeper_turn_log_turn.note_open_save t.turn_log;
      Keeper_checkpoint_cadence.record_persisted t.cadence ~stage ~checkpoint ~now_s:(elapsed_s t);
      t.last_persisted <- Some stored;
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
       | Eio.Cancel.Cancelled _ as exn -> raise exn
       | exn ->
           Log.Keeper.warn ~keeper_name:t.keeper_name ~turn_id:t.turn_id
             "deferred mid-turn checkpoint flush raised (%s): %s"
             stage_label (Printexc.to_string exn))

let with_dispatch t dispatch =
  Eio.Switch.run (fun sw ->
    Eio.Switch.on_release sw (fun () -> flush_deferred t);
    let result = dispatch () in
    (match result with
     | Ok _ -> ignore (Keeper_checkpoint_cadence.take_deferred t.cadence)
     | Error _ -> ());
    result)
