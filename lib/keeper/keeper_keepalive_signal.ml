(* keeper_keepalive_signal — FSM guard identity helpers,
   interruptible sleep, wakeup dispatch, board-reactive wakeup filtering,
   stage_timing type, event dispatch helpers.

   Extracted from keeper_keepalive.ml. *)

open Keeper_meta_contract
open Keeper_meta_store

module Board_wake = Keeper_world_observation_board_signal

let record_tool_skipped_callback
    : (base_path:string -> keeper_name:string option -> tool_name:string -> reason_code:string -> unit) Atomic.t
  =
  Atomic.make (fun ~base_path:_ ~keeper_name:_ ~tool_name:_ ~reason_code:_ -> ())

let record_tool_skipped ~base_path ~keeper_name ~tool_name ~reason_code =
  (Atomic.get record_tool_skipped_callback) ~base_path ~keeper_name ~tool_name ~reason_code
;;

let register_record_tool_skipped f = Atomic.set record_tool_skipped_callback f

let record_execute_output_callback
    : (keeper_name:string ->
       task_id:string option ->
       stdout:string ->
       stderr:string ->
       status:Yojson.Safe.t ->
       streamed:bool ->
       unit)
      Atomic.t
  =
  Atomic.make
    (fun ~keeper_name:_ ~task_id:_ ~stdout:_ ~stderr:_ ~status:_ ~streamed:_ -> ())

let record_execute_output ~keeper_name ~task_id ~stdout ~stderr ~status ~streamed =
  (Atomic.get record_execute_output_callback)
    ~keeper_name
    ~task_id
    ~stdout
    ~stderr
    ~status
    ~streamed
;;

let register_record_execute_output f = Atomic.set record_execute_output_callback f

let record_execute_stream_chunk_callback
    : (keeper_name:string -> stream_id:int -> stream:[ `Stdout | `Stderr ] -> string -> unit) Atomic.t
  =
  Atomic.make (fun ~keeper_name:_ ~stream_id:_ ~stream:_ _chunk -> ())

let record_execute_stream_chunk ~keeper_name ~stream_id ~stream chunk =
  (Atomic.get record_execute_stream_chunk_callback) ~keeper_name ~stream_id ~stream chunk
;;

let register_record_execute_stream_chunk f =
  Atomic.set record_execute_stream_chunk_callback f

let execute_stream_start_callback
    : (?cwd:string ->
       ?sandbox_profile:string ->
       keeper_name:string ->
       stream_id:int ->
       task_id:string option ->
       command:string ->
       unit ->
       unit)
      Atomic.t
  =
  Atomic.make
    (fun ?cwd:_ ?sandbox_profile:_ ~keeper_name:_ ~stream_id:_ ~task_id:_ ~command:_ () -> ())

let register_start_execute_stream f =
  Atomic.set execute_stream_start_callback f

let record_execute_stream_start ~keeper_name ~stream_id ~task_id ~command =
  (Atomic.get execute_stream_start_callback)
    ~keeper_name
    ~stream_id
    ~task_id
    ~command
    ()
;;

let register_record_execute_stream_start f =
  Atomic.set execute_stream_start_callback
    (fun ?cwd:_ ?sandbox_profile:_ ~keeper_name ~stream_id ~task_id ~command () ->
       f ~keeper_name ~stream_id ~task_id ~command)

let record_execute_stream_end_callback
    : (keeper_name:string -> stream_id:int -> task_id:string option -> status:Yojson.Safe.t -> unit) Atomic.t
  =
  Atomic.make (fun ~keeper_name:_ ~stream_id:_ ~task_id:_ ~status:_ -> ())

let record_execute_stream_end ~keeper_name ~stream_id ~task_id ~status =
  (Atomic.get record_execute_stream_end_callback) ~keeper_name ~stream_id ~task_id ~status
;;

let register_record_execute_stream_end f = Atomic.set record_execute_stream_end_callback f

let format_since_last_scheduled_autonomous = function
  | Some s when s = max_int -> "never"
  | Some s -> string_of_int s
  | None -> "-"

(* ── KeeperHeartbeatLaws.v runtime guards (Cycle 43) ──────────────────

   Runtime guard helpers that mirror the honest actions of
   [proofs/keeper_heartbeat/KeeperHeartbeatLaws.v] ([hb_step]).
   Each helper routes its assertion through
   [Keeper_fsm_guard_runtime.wrap_unit ~stage:"guard"], so an [Assert_failure]
   increments the [Otel_metric_store] violation counter and re-raises. The
   bug-action [bug_missed_wakeup_step] is intentionally NOT instrumented — it
   is the failure mode these guards are designed to detect, not to enforce. *)

(* Heartbeat turn lifecycle flag, mirroring [KeeperHeartbeatLaws.v]'s
   [hb_turn_state] ([Hb_idle | Hb_running]). Read inside guard helpers;
   written by the caller around [run_heartbeat_loop] and the dispatch sites.
   Single-fiber by construction — only the keeper's own heartbeat loop touches
   its [turn_running] ref. *)
let pre_turn_complete_heartbeat ~(turn_running : bool ref) =
  Keeper_fsm_guard_runtime.wrap_unit
    ~action:"pre_turn_complete_heartbeat"
    ~stage:"guard"
    (fun () -> assert (!turn_running = true))

let post_turn_complete_heartbeat ~(turn_running : bool ref) =
  Keeper_fsm_guard_runtime.wrap_unit
    ~action:"post_turn_complete_heartbeat"
    ~stage:"guard"
    (fun () -> assert (!turn_running = false))

(* WakeupSignal: external code raises the wakeup flag. The formal
   contract says the post-condition is [hb_wakeup = true]. The OCaml
   [Keeper_wake_flag.set] is idempotent so the assert is trivially true on
   the honest path; the guard catches a regression where someone replaces
   [Keeper_wake_flag.set ... true] with [... false] or forgets the set
   entirely. The set calls its subscribers before this read; they must not
   yield, so on one domain no other writer runs in between. *)
let post_wakeup_signal ~(wakeup : Keeper_wake_flag.t) =
  Keeper_fsm_guard_runtime.wrap_unit
    ~action:"post_wakeup_signal"
    ~stage:"guard"
    (fun () -> assert (Keeper_wake_flag.get wakeup))

(* HeartbeatTick: the [Keeper_wake_flag.take wakeup] in
   [interruptible_sleep] succeeded — wakeup transitioned TRUE -> FALSE
   and the sleep returned so the loop can dispatch. The formal post-condition
   is [hb_wakeup = false]. False-positive risk: a producer that
   re-sets the atomic to TRUE between the CAS and this read would make
   the guard fire. The [interruptible_sleep] body is single-fiber and
   the only producer is external, so the window is one tick and the
   counter signal is operationally meaningful — a non-zero count means
   producers are racing the consumer, which is itself a bug class. [take]
   calls its subscribers inside this window; they must not yield, so the
   window stays one tick on one domain. *)
let post_heartbeat_tick ~(wakeup : Keeper_wake_flag.t) =
  Keeper_fsm_guard_runtime.wrap_unit
    ~action:"post_heartbeat_tick"
    ~stage:"guard"
    (fun () -> assert (not (Keeper_wake_flag.get wakeup)))

(* Single loop-owned periodic boundary. Attention hints neither consume nor
   reset it. The supplied times are monotonic elapsed seconds in production. *)
type periodic_cadence = Initial_due of float | After_periodic of float

let periodic_due_at ~interval = function
  | Initial_due at -> at
  | After_periodic completed_at -> completed_at +. interval

let periodic_remaining ~now ~interval cadence =
  Float.max 0. (periodic_due_at ~interval cadence -. now)

let periodic_is_due ~now ~interval cadence =
  now >= periodic_due_at ~interval cadence

let consume_periodic ~now = After_periodic now

include Keeper_stimulus_wake_policy

type idle_backoff_stage =
  | Idle_30m
  | Idle_1h
  | Idle_2h

module Heartbeat_laws = Keeper_heartbeat_laws
module Cadence = Keeper_cycle_laws.Cadence

type adaptive_idle_state =
  (periodic_cadence, float, Heartbeat_laws.idle_backoff_stage, Heartbeat_laws.idle_activity)
    Cadence.idle

let idle_policy : (Heartbeat_laws.idle_backoff_stage, Heartbeat_laws.idle_activity) Cadence.policy =
  { initial = Heartbeat_laws.Stage_30m
  ; quiet = Heartbeat_laws.Act_quiet_since_self_wake
  ; reacted = Heartbeat_laws.Act_reacted_since_self_wake
  ; effective = Heartbeat_laws.effective_idle_stage
  ; next_stage = Heartbeat_laws.next_self_wake_stage
  }
;;

let stagger_offset_sec ~keeper_name ~tick_interval_sec =
  if not (Float.is_finite tick_interval_sec) || tick_interval_sec <= 0.0
  then 0.0
  else
    let hash = Hashtbl.seeded_hash 0 keeper_name land 0x3fffffff in
    let bucket_count = max 1 (int_of_float (Float.floor tick_interval_sec)) in
    float_of_int (hash mod bucket_count)
;;

let next_staggered_tick ~now ~keeper_name ~tick_interval_sec =
  if not (Float.is_finite tick_interval_sec) || tick_interval_sec <= 0.0
  then now
  else
    let offset = stagger_offset_sec ~keeper_name ~tick_interval_sec in
    let cycle = Float.floor ((now -. offset) /. tick_interval_sec) in
    let candidate = offset +. ((cycle +. 1.0) *. tick_interval_sec) in
    if candidate <= now then candidate +. tick_interval_sec else candidate
;;

(* An invalid tick is refused at boot and on save. A [Config_error] here
   means the in-memory store was populated some other way. *)
let turn_tick_setting () =
  match Env_config_keeper.KeeperKeepalive.turn_tick_sec () with
  | Error detail -> raise (Env_config_core.Config_error detail)
  | Ok tick -> tick
;;

(* The Keeper wake RFC's [n * T + offset(keeper)] grid. When the tick is
   off there is no boundary to wait for. *)
let boundary ~now ~keeper_name = function
  | Env_config_keeper.KeeperKeepalive.Off -> None
  | Every seconds ->
      Some (next_staggered_tick ~now ~keeper_name ~tick_interval_sec:seconds)
;;

let next_turn_tick_opt ~now ~keeper_name =
  boundary ~now ~keeper_name (turn_tick_setting ())
;;

(* [next_turn_tick_opt] without the option: [now] when the tick is off, so an
   at_tick wake is due at once. *)
let next_turn_tick ~now ~keeper_name =
  Option.value (next_turn_tick_opt ~now ~keeper_name) ~default:now
;;

(* How long a cycle waits when an at_tick input is pending and the cycle did
   not pull its boundary. With a tick it is the earlier of the periodic wait
   and the next tick boundary. With the tick off it is the periodic wait
   alone: the input woke the Keeper when it arrived, and a shorter wait would
   run cycle after cycle for a Keeper that cannot act on what is pending. *)
let wait_with_pending_at_tick ~now ~next_tick ~periodic_wait =
  match next_tick with
  | Some next_tick -> Float.min periodic_wait (Float.max 0.0 (next_tick -. now))
  | None -> periodic_wait
;;

(* In-memory per-Keeper earliest pending [At_tick] deadline (Unix epoch sec).
   Populated by [At_tick] producers so a Keeper sleeping on a 1h–2h adaptive
   idle interval wakes promptly at [next_staggered_tick] via the existing
   chunked [interruptible_sleep] [interrupt_when] hook — zero disk polling in
   the sleep loop, zero immediate wake storm. *)
let pending_at_tick_mu = Stdlib.Mutex.create ()
let pending_at_tick_deadlines : (string * string, float) Hashtbl.t = Hashtbl.create 32

let with_at_tick_lock f =
  Stdlib.Mutex.lock pending_at_tick_mu;
  Fun.protect ~finally:(fun () -> Stdlib.Mutex.unlock pending_at_tick_mu) f
;;

let keep_earlier_locked key deadline =
  let merged =
    match Hashtbl.find_opt pending_at_tick_deadlines key with
    | Some existing -> Float.min existing deadline
    | None -> deadline
  in
  Hashtbl.replace pending_at_tick_deadlines key merged;
  merged
;;

(* Read the in-memory setting under the deadline lock. A save that races
   admission either sees this entry or supplies the tick it is given. *)
let notify_at_tick_pending ~base_path ~keeper_name ~now () =
  with_at_tick_lock (fun () ->
    let deadline = next_turn_tick ~now ~keeper_name in
    ignore (keep_earlier_locked (base_path, keeper_name) deadline : float))
;;

let prepare_pending_tick_wait ~base_path ~keeper_name ~now ~periodic_wait =
  let next_tick =
    with_at_tick_lock (fun () ->
      next_turn_tick_opt ~now ~keeper_name
      |> Option.map (keep_earlier_locked (base_path, keeper_name)))
  in
  wait_with_pending_at_tick ~now ~next_tick ~periodic_wait
;;

let advance_pending_ticks ~base_path ~now =
  with_at_tick_lock (fun () ->
    let tick = turn_tick_setting () in
    Hashtbl.filter_map_inplace
      (fun (root, keeper_name) deadline ->
        if String.equal root base_path && deadline > now then
          let next = boundary ~now ~keeper_name tick |> Option.value ~default:now in
          Some (Float.min deadline next)
        else Some deadline)
      pending_at_tick_deadlines)
;;

let at_tick_deadline_opt ~base_path ~keeper_name =
  let key = base_path, keeper_name in
  with_at_tick_lock (fun () -> Hashtbl.find_opt pending_at_tick_deadlines key)
;;

let at_tick_due ~base_path ~keeper_name ~now =
  match at_tick_deadline_opt ~base_path ~keeper_name with
  | Some deadline -> now >= deadline
  | None -> false
;;

let clear_at_tick_pending ~base_path ~keeper_name =
  let key = base_path, keeper_name in
  with_at_tick_lock (fun () -> Hashtbl.remove pending_at_tick_deadlines key)
;;

let adaptive_idle_interval ~base_interval_sec stage =
  let base = Float.max 1.0 base_interval_sec in
  match stage with
  | Idle_30m -> base
  | Idle_1h -> base *. 2.0
  | Idle_2h -> base *. 4.0
;;

let next_self_wake_tick ~now ~keeper_name ~base_interval_sec =
  match next_turn_tick_opt ~now ~keeper_name with
  | Some tick -> tick
  | None -> next_staggered_tick ~now ~keeper_name ~tick_interval_sec:base_interval_sec
;;

let lane_start ~keeper_name (reason : Keeper_lane_start.reason) =
  match reason with
  | Individual_start -> Keeper_lane_start.At_launch
  | Server_start ->
    let base_interval_sec = float_of_int (Env_config_keeper.KeeperKeepalive.interval_sec ()) in
    Keeper_lane_start.at_next_tick ~now:(Time_compat.now ())
      ~tick_after:(fun now -> next_self_wake_tick ~now ~keeper_name ~base_interval_sec)
;;

let adaptive_idle_init ~first_due : adaptive_idle_state =
  Cadence.reset (Initial_due first_due) idle_policy.initial idle_policy.quiet
;;

let idle_stage_of_laws = function
  | Heartbeat_laws.Stage_30m -> Idle_30m
  | Heartbeat_laws.Stage_1h -> Idle_1h
  | Heartbeat_laws.Stage_2h -> Idle_2h
;;

let adaptive_idle_stage (state : adaptive_idle_state) =
  Cadence.stage idle_policy state |> idle_stage_of_laws
;;

let adaptive_idle_apply ~now action (state : adaptive_idle_state) =
  Cadence.advance idle_policy now (consume_periodic ~now) action state
;;

let adaptive_idle_after_self_wake ~now state = adaptive_idle_apply ~now Self_wake state

let adaptive_idle_pull_in_on_reactive ~now state = adaptive_idle_apply ~now Pull_in state

(* Both deadlines are relative to completed work. Re-reading the setting can
   change which one is earlier. Later reactions cannot postpone either one. *)
let adaptive_idle_due_at ~base_interval_sec (state : adaptive_idle_state) =
  let interval = adaptive_idle_interval ~base_interval_sec (idle_stage_of_laws state.boundary_stage) in
  let periodic_at = periodic_due_at ~interval state.boundary in
  match state.boundary, state.first_reaction_at with
  | Initial_due _, _ | After_periodic _, None -> periodic_at
  | After_periodic _, Some at ->
    Float.min periodic_at (at +. adaptive_idle_interval ~base_interval_sec Idle_30m)
;;

let adaptive_idle_remaining ~now ~base_interval_sec state =
  Float.max 0.0 (adaptive_idle_due_at ~base_interval_sec state -. now)
;;

let adaptive_idle_is_due ~now ~base_interval_sec state =
  now >= adaptive_idle_due_at ~base_interval_sec state
;;

type sleep_outcome =
  | Stopped
  | Woken
  | Timeout

(* Whether a wakeup may end the sleep early. A provider that rate-limited or
   exhausted the lane is not served by waking sooner: every stimulus that cut
   the backoff short re-ran the same failing call (183 failed turns in 41
   minutes across seven keepers, median 30 s apart against a declared 600 s,
   2026-09-09, #34653). Under [Serve_wakeup_after_duration] the sleep runs to
   its end and a wakeup raised meanwhile is consumed then, so the
   [Hb_heartbeat_tick] step of [proofs/keeper_heartbeat/KeeperHeartbeatLaws.v]
   still happens once per signal, only later. [stop] ends either policy at once. *)
type wake_policy =
  | Interrupt_on_wakeup
  | Serve_wakeup_after_duration

(** Sleep in short chunks so [stop_keepalive] or [wakeup_keeper] takes
    effect within ~chunk_sec instead of waiting for the full interval. *)
let interruptible_sleep
      ?cadence_sleeping
      ?(wake_policy = Interrupt_on_wakeup)
      ?(interrupt_when = fun () -> false)
      ~clock
      ~stop
      ~wakeup
      duration
  : sleep_outcome
  =
  let chunk_sec = (Env_config.KeeperKeepalive.sleep_chunk_sec ()) in
  let wakeup_may_interrupt =
    match wake_policy with
    | Interrupt_on_wakeup -> true
    | Serve_wakeup_after_duration -> false
  in
  let set_cadence_sleeping value =
    Option.iter (fun sleeping -> Atomic.set sleeping value) cadence_sleeping
  in
  set_cadence_sleeping true;
  let rec wait remaining =
    if Atomic.get stop
    then Stopped
    else
    let dependency_changed = interrupt_when () in
    if (* Contract: [proofs/keeper_heartbeat/KeeperHeartbeatLaws.v]
          [Hb_heartbeat_tick] — wakeup is consumed (TRUE -> FALSE) and the
          caller's next loop iteration dispatches the exact Keeper lane. Under
          [Serve_wakeup_after_duration] the tick is taken only once the
          duration has elapsed. *)
            (wakeup_may_interrupt || dependency_changed || remaining <= 0.0)
            && Keeper_wake_flag.take wakeup
    then (
      (* Cycle 43: post-action guard mirrors [hb_wakeup = false] via
         [Keeper_fsm_guard_runtime.wrap_unit ~stage:"guard"]. *)
      post_heartbeat_tick ~wakeup;
      Woken)
    else if dependency_changed
    then Woken
    else if
      wakeup_may_interrupt
      && Option.exists (fun sleeping -> not (Atomic.get sleeping)) cadence_sleeping
    then Woken
    else if remaining <= 0.0
    then (
      match cadence_sleeping with
      | Some sleeping ->
        (* The timeout edge races a cadence update. Only the winner of this
           CAS may report [Timeout]; a producer that already consumed the
           sleeper receives [Woken]. *)
        if Atomic.compare_and_set sleeping true false
        then Timeout
        else Woken
      | None -> Timeout)
    else (
      let chunk = Float.min chunk_sec remaining in
      Eio.Time.sleep clock chunk;
      wait (remaining -. chunk))
  in
  Fun.protect
    ~finally:(fun () -> set_cadence_sleeping false)
    (fun () -> wait (duration ()))
;;

(** Wake up a specific keeper immediately, causing it to skip the rest of
    its sleep and run the next heartbeat cycle. Used by broadcast notification
    when a @mention targets a running keeper.

    When [?stimulus] is provided, the stimulus is appended to the keeper's
    Event Layer queue ([Keeper_registry_event_queue.enqueue]) before the wakeup
    flag flips. The enqueue is independent of policy: [fiber_wakeup] remains
    the Running-lane hint signal, the queue is the authoritative payload. *)
let wake_registered_keeper ?stimulus (entry : Keeper_registry.registry_entry) =
  let name = entry.name in
  Option.iter (Keeper_registry_event_queue.enqueue_for_entry entry) stimulus;
  match
    Keeper_registry.wakeup_running_for_base_path
      ~intent:Keeper_registry.Reactive_signal
      ~base_path:(Keeper_registry.Registry_base_path.of_entry entry)
      name
  with
  | Keeper_registry.Signaled -> ()
  | Keeper_registry.Deferred_unregistered ->
    Log.Keeper.info ~keeper_name:name
      "wakeup_keeper: wake deferred after registry removal"
  | Keeper_registry.Deferred_not_running phase ->
    Log.Keeper.info ~keeper_name:name
      "wakeup_keeper: wake deferred by registry phase contract phase=%s"
      (Keeper_state_machine.phase_to_string phase)
  | Keeper_registry.Deferred_lifecycle denial ->
    Log.Keeper.info ~keeper_name:name
      "wakeup_keeper: wake deferred by lifecycle reason=%s"
      (Keeper_lifecycle_admission.autonomous_denial_to_wire denial)
;;

let wakeup_keeper ?base_path ?stimulus name =
  let entries =
    Keeper_registry.all ?base_path ()
    |> List.filter (fun (entry : Keeper_registry.registry_entry) ->
         String.equal entry.name name)
  in
  (* Payload admission is independent of current lifecycle phase. A completion
     that arrives while the keeper is paused/restarting must remain durable for
     the lane's next admitted turn; the wake hint delegates to the typed
     Running-lane and lifecycle admission contract. *)
  (match entries, stimulus, base_path with
   | [], Some value, Some resolved_base_path ->
     Keeper_registry_event_queue.enqueue
       ~base_path:resolved_base_path
       name
       value;
     Log.Keeper.info ~keeper_name:name
       "wakeup_keeper: stimulus queued without live registry entry stimulus=%s"
       (Keeper_event_queue.payload_kind_label value.Keeper_event_queue.payload)
   | [], Some value, None ->
     Log.Keeper.error ~keeper_name:name
       "wakeup_keeper: cannot persist stimulus without registry entry or base_path \
        stimulus=%s"
       (Keeper_event_queue.payload_kind_label value.Keeper_event_queue.payload)
   | [], None, _ | _ :: _, _, _ -> ());
  List.iter (wake_registered_keeper ?stimulus) entries
;;

(* The board signal is enqueued as a typed [stimulus_payload].
   [reason] is the typed {!Board_wake.wake_reason} that selected this keeper.
   With [sender_kind] it picks the row's urgency through the wake table. It is
   not carried in the payload — the next prompt re-derives board context from
   the typed [Board_signal] payload, not from a wake-reason string. *)
let board_signal_stimulus
      ~sender_kind
      ~reason
      (addressed : Board_dispatch.addressed_board_signal)
  =
  Board_wake.board_signal_stimulus
    ~sender_kind
    ~arrived_at:(Time_compat.now ())
    ~reason
    addressed
;;

let board_signal_entry_accepts_delivery (entry : Keeper_registry.registry_entry) =
  not (Keeper_state_machine.is_terminal entry.phase)
;;

let observe_board_attention_record_failure ~(meta : keeper_meta) ~post_id err =
  Otel_metric_store.inc_counter
    Keeper_metrics.(to_string KeepaliveSignalFailures)
    ~labels:[ ("keeper", meta.name); ("phase", "board_attention_candidate_record") ]
    ();
  Log.Keeper.warn
    "board attention candidate record failed: keeper=%s post=%s error=%s"
    meta.name
    post_id
    err
;;

let record_board_attention_candidate
      ~(config : Workspace.config)
      ~(signal_kind_label : string)
      ~(audience_label : string)
      ~(meta : keeper_meta)
      ~author
      (addressed : Board_dispatch.addressed_board_signal)
  =
  let candidate =
    Keeper_board_attention_candidate.of_board_signal
      ~meta
      ~author
      ~recorded_at:(Time_compat.now ())
      addressed
  in
  match
    Keeper_board_attention_candidate.record_and_wake
      ~base_path:config.base_path
      candidate
  with
  | Ok acceptance ->
    let persistence =
      match acceptance.persistence with
      | Keeper_board_attention_candidate.Candidate_recorded -> "recorded"
      | Keeper_board_attention_candidate.Candidate_already_present -> "duplicate"
    in
    Otel_metric_store.inc_counter
      Keeper_metrics.(to_string BoardSignalAttentionCandidateTotal)
      ~labels:
        [ ("keeper", meta.name)
        ; ("kind", signal_kind_label)
        ; ("audience", audience_label)
        ; ("persistence", persistence)
        ]
      ()
  | Error err ->
    observe_board_attention_record_failure ~meta ~post_id:addressed.signal.post_id err
;;

(* The row is durable. Tell the cursor read, so it does not queue this event
   again once a turn has consumed the row. *)
let note_board_event_queued
      ~(config : Workspace.config)
      ~(meta : keeper_meta)
      ~(signal : Board_dispatch.board_signal)
      stimulus
  =
  Keeper_registry.record_board_event_queued
    ~base_path:config.base_path
    meta.name
    ~cursor_token:(Keeper_board_attention_candidate.signal_cursor_token signal)
    stimulus
;;

let deliver_addressed_board_signal
      ~(config : Workspace.config)
      ~(reason : Board_wake.wake_reason)
      ~sender_kind
      ~(addressed : Board_dispatch.addressed_board_signal)
      (meta : keeper_meta)
  =
  let stimulus = board_signal_stimulus ~sender_kind ~reason addressed in
  match
    Keeper_registry_event_queue.enqueue_stimulus_durable_result
      ~base_path:config.base_path
      meta.name
      stimulus
  with
  | Keeper_registry_event_queue.Stimulus_enqueued
  | Keeper_registry_event_queue.Stimulus_already_present ->
    note_board_event_queued ~config ~meta ~signal:addressed.signal stimulus;
    Ok ()
  | Keeper_registry_event_queue.Stimulus_shutdown_reserved operation_id ->
    Error (Keeper_registry_event_queue.shutdown_reserved_detail operation_id)
  | Keeper_registry_event_queue.Stimulus_storage_error detail -> Error detail
;;

let retain_unavailable_board_routing ~(config : Workspace.config)
      ~(meta : keeper_meta) ~(signal : Board_dispatch.board_signal)
      ~(pending : Keeper_event_queue.stimulus)
      (unavailable : Board_wake.board_unavailable)
  =
  match unavailable.error with
  | Board.Read_invalid_id _ | Board.Read_post_not_found _ | Board.Read_comment_not_found _ -> ()
  | Board.Read_source_unavailable _ ->
    (* No owner signal or model input is authorized by unavailable evidence.
       The existing owner intake retries the exact original audience later. *)
    let retention_failed detail =
      Log.Keeper.warn
        "board routing retention failed: keeper=%s post=%s error=%s"
        meta.name pending.post_id detail
    in
    (match Keeper_registry_event_queue.enqueue_stimulus_durable_result
       ~base_path:config.base_path meta.name pending with
     | Keeper_registry_event_queue.Stimulus_enqueued
     | Keeper_registry_event_queue.Stimulus_already_present ->
       note_board_event_queued ~config ~meta ~signal pending
     | Keeper_registry_event_queue.Stimulus_shutdown_reserved operation_id ->
       retention_failed
         (Keeper_registry_event_queue.shutdown_reserved_detail operation_id)
     | Keeper_registry_event_queue.Stimulus_storage_error detail ->
       retention_failed detail)
;;

(* The Board write is already stored, and nobody sends its signal again: a
   caller cancelled at a wait in [reach], before the first Keeper or between
   two of them, must still reach them all. *)
let to_the_end reach =
  match Eio_guard.execution_context () with
  | Eio_guard.Eio_fiber -> Eio.Cancel.protect reach
  | Eio_guard.Non_eio -> reach ()
;;

(* Each Keeper is a turn of its own, since reading its settings is most of a
   turn. *)
let reach_each_keeper deliver lanes =
  List.iter
    (fun lane ->
       deliver lane;
       Eio_guard.fair_yield ())
    lanes
;;

(* Every route checks current parent readership. A transient source refusal
   retains the exact signal without waking a lane; permanent absence can be
   retired. Intake retries the recorded audience after authority recovers. *)
let wakeup_relevant_keeper_for_board_signal
      ?dispatch_attention
      ?dispatch_discoverable_post
      ~(config : Workspace.config)
      (addressed : Board_dispatch.addressed_board_signal)
  =
  let candidates = ref [] in
  (* Who wrote the signal is read once, and only when a Keeper judges it. *)
  let author =
    lazy
      (Keeper_board_attention_candidate.author_of_signal
         ~base_path:config.base_path
         addressed.signal)
  in
  let record_board_attention_candidate ~config ~signal_kind_label ~audience_label ~meta addressed =
    match Lazy.force author with
    | Error detail ->
      observe_board_attention_record_failure
        ~meta
        ~post_id:addressed.Board_dispatch.signal.post_id
        detail
    | Ok author ->
    match dispatch_attention with
    | None ->
      record_board_attention_candidate
        ~config ~signal_kind_label ~audience_label ~meta ~author addressed
    | Some _ ->
      let observe persistence =
        Otel_metric_store.inc_counter
          Keeper_metrics.(to_string BoardSignalAttentionCandidateTotal)
          ~labels:["keeper", meta.Keeper_meta_contract.name; "kind", signal_kind_label;
                   "audience", audience_label; "persistence", persistence] ()
      in
      let candidate = Keeper_board_attention_candidate.of_board_signal
        ~meta ~author ~recorded_at:(Time_compat.now ()) addressed in
      (match Keeper_board_attention_candidate.record ~base_path:config.Workspace.base_path candidate with
       | Keeper_board_attention_candidate.Recorded persisted ->
         observe "recorded";
         candidates := persisted :: !candidates
       | Keeper_board_attention_candidate.Duplicate _ ->
         observe "duplicate";
         (* Existing candidates already belong to their ordinary worker. *)
         ignore (Keeper_board_attention_worker_wake.request ~base_path:config.base_path ~keeper_name:meta.name)
       | Keeper_board_attention_candidate.Record_error detail ->
         Log.Keeper.warn ~keeper_name:meta.name "board attention event candidate record failed: %s" detail)
  in
  let signal = addressed.signal in
  let signal_kind_label =
    match signal.kind with
    | Board_dispatch.Board_post_created -> "post_created"
    | Board_dispatch.Board_post_updated _ -> "post_updated"
    | Board_dispatch.Board_comment_added _ -> "comment_added"
    | Board_dispatch.Board_reaction_changed _ -> "reaction_changed"
    | Board_dispatch.Board_vote_cast _ -> "vote_cast"
  in
  (match Keeper_board_audience.of_board_audience addressed.audience with
  | Error error ->
    (* Fail closed: a classification error (unsupported [@@] selector,
       mixed direct+broadcast address, or a Direct post without targets)
       drops the ENTIRE signal.  There is no partial routing to the
       otherwise-valid [@keeper] targets of a mixed address — accepting
       them would silently reinterpret an ambiguous address.  The drop is
       observable via the metric and warning below. *)
    Otel_metric_store.inc_counter
      Keeper_metrics.(to_string KeepaliveSignalFailures)
      ~labels:[ ("keeper", "routing"); ("phase", "board_audience_classify") ]
      ();
    Log.Keeper.warn
      "board signal audience rejected: post=%s error=%s"
      signal.post_id
      (Keeper_board_audience.classification_error_to_string error)
  | Ok audience ->
    (match audience with
     | Keeper_board_audience.Discoverable
       when signal.kind = Board_dispatch.Board_post_created ->
       (match dispatch_discoverable_post with
        | Some dispatch -> dispatch signal
        | None ->
       (* An unaddressed post has no immediate wake target. The Keeper owner
          already scans the durable Board with its per-lane cursor and owns
          candidate creation. Repeating that fleet-wide scan in the HTTP
          producer duplicated candidate writes and retained successful Board
          receipts behind every Keeper metadata/evidence lock. *)
       let uninitialized_entries =
         Keeper_registry.all ~base_path:config.base_path ()
         |> List.filter (fun (entry : Keeper_registry.registry_entry) ->
           board_signal_entry_accepts_delivery entry
           && Float.equal entry.board_cursor_ts 0.0)
       in
       Otel_metric_store.inc_counter
         Keeper_metrics.(to_string BoardSignalCursorDeferredTotal)
         ~labels:
           [ ("kind", signal_kind_label)
           ; ("audience", Keeper_board_audience.label audience)
           ; ( "first_cursor_fallback"
             , if uninitialized_entries = [] then "none" else "required" )
           ]
         ();
       Log.Keeper.debug
         "board discoverable signal deferred to owner cursors: post=%s first_cursor_fallback=%b"
         signal.post_id
         (uninitialized_entries <> []);
       (* A first cursor initializes at the current Board head. Preserve posts
          written during startup by recording only those exceptional
          lanes now; established lanes stay on the owner cursor path above. *)
       to_the_end @@ fun () ->
       reach_each_keeper
         (fun (entry : Keeper_registry.registry_entry) ->
            match read_effective_meta config entry.name with
             | Error detail ->
               Otel_metric_store.inc_counter
                 Keeper_metrics.(to_string KeepaliveSignalFailures)
                 ~labels:
                   [ ("keeper", entry.name); ("phase", "board_meta_read") ]
                 ();
               Log.Keeper.warn
                 "board signal Keeper metadata unavailable: keeper=%s error=%s"
                 entry.name
                 detail
             | Ok None ->
               Otel_metric_store.inc_counter
                 Keeper_metrics.(to_string KeepaliveSignalFailures)
                 ~labels:
                   [ ("keeper", entry.name); ("phase", "board_meta_missing") ]
                 ();
               Log.Keeper.warn
                 "board signal Keeper metadata missing: keeper=%s"
                 entry.name
             | Ok (Some meta) ->
               (match Keeper_board_audience.route_for_keeper ~audience ~meta ~signal with
                | Keeper_world_observation_board_signal.Available
                    Keeper_board_audience.Judge_discoverable ->
                  record_board_attention_candidate
                    ~config
                    ~signal_kind_label
                    ~audience_label:(Keeper_board_audience.label audience)
                    ~meta
                    addressed
                | Keeper_world_observation_board_signal.Available
                    Keeper_board_audience.Ignore -> ()
                | Keeper_world_observation_board_signal.Available
                    (Keeper_board_audience.Deliver _) ->
                  Log.Keeper.error
                    "board discoverable fallback returned direct delivery: keeper=%s post=%s"
                    meta.name
                    signal.post_id
                | Keeper_world_observation_board_signal.Unavailable unavailable ->
                  retain_unavailable_board_routing
                    ~config
                    ~meta
                    ~signal
                    ~pending:
                      (Board_wake.board_discoverable_routing_pending_stimulus
                         ~arrived_at:(Time_compat.now ())
                         signal)
                    unavailable;
                  Otel_metric_store.inc_counter
                    Keeper_metrics.(to_string KeepaliveSignalFailures)
                    ~labels:
                      [ ("keeper", meta.name); ("phase", "board_signal_read") ]
                    ();
                  Log.Keeper.warn
                    "board discoverable fallback unavailable: keeper=%s post=%s error=%s"
                    meta.name
                    signal.post_id
                    (Keeper_world_observation_board_signal.unavailable_to_string
                       unavailable)))
         uninitialized_entries)
     | ( Keeper_board_audience.Targets _
       | Keeper_board_audience.Broadcast
       | Keeper_board_audience.Thread_participants
       | Keeper_board_audience.Discoverable ) ->
       Otel_metric_store.inc_counter
         Keeper_metrics.(to_string BoardSignalRoutedTotal)
         ~labels:
           [ ("kind", signal_kind_label)
           ; ("audience", Keeper_board_audience.label audience)
           ]
         ();
       to_the_end @@ fun () ->
       let all_registry_entries =
         Keeper_registry.all ~base_path:config.base_path ()
       in
       let registry_entries =
         List.filter board_signal_entry_accepts_delivery all_registry_entries
       in
       (* On boot or restart, [collect_board_events] initializes a 0.0 cursor at
          the current Board head. Include unregistered persisted Keepers for
          [Targets], [Broadcast], and [Thread_participants] so any direct or
          fleet-wide [Deliver] signal written before registration is durably
          queued once per addressed Keeper and consumed when its owner boots. *)
       let unregistered_persisted_names =
         match audience with
         | Keeper_board_audience.Discoverable -> []
         | Keeper_board_audience.Targets _
         | Keeper_board_audience.Broadcast
         | Keeper_board_audience.Thread_participants ->
           (match Keeper_meta_store.persisted_keeper_names_read_only_result config with
            | Error detail ->
              Otel_metric_store.inc_counter
                Keeper_metrics.(to_string KeepaliveSignalFailures)
                ~labels:[ ("keeper", "routing"); ("phase", "board_persisted_names") ]
                ();
              Log.Keeper.warn
                "board signal persisted keeper names unavailable: post=%s error=%s"
                signal.post_id
                detail;
              []
            | Ok names ->
              List.filter
                (fun name ->
                   not
                     (List.exists
                        (fun (entry : Keeper_registry.registry_entry) ->
                           String.equal entry.name name)
                        all_registry_entries))
                names)
       in
       let target_lanes =
         List.map
           (fun (entry : Keeper_registry.registry_entry) -> entry.name, Some entry)
           registry_entries
         @ List.map (fun name -> name, None) unregistered_persisted_names
       in
       let sender_kind =
         Board_wake.sender_kind_of_author
           ~registered:all_registry_entries
           ~persisted:unregistered_persisted_names
           signal.author
       in
       (* Every addressed lane is independent: persist and signal it without
          a fleet-wide cap, ordering dependency, or content debounce. *)
       reach_each_keeper
      (fun (keeper_name, (entry_opt : Keeper_registry.registry_entry option)) ->
         try
            match read_effective_meta config keeper_name with
        | Error detail ->
          Otel_metric_store.inc_counter
            Keeper_metrics.(to_string KeepaliveSignalFailures)
            ~labels:[ ("keeper", keeper_name); ("phase", "board_meta_read") ]
            ();
          Log.Keeper.warn
            "board signal Keeper metadata unavailable: keeper=%s error=%s"
            keeper_name
            detail
        | Ok None ->
          Otel_metric_store.inc_counter
            Keeper_metrics.(to_string KeepaliveSignalFailures)
            ~labels:[ ("keeper", keeper_name); ("phase", "board_meta_missing") ]
            ();
          Log.Keeper.warn
            "board signal Keeper metadata missing: keeper=%s"
            keeper_name
        | Ok (Some meta) ->
          (match Keeper_board_audience.route_for_keeper ~audience ~meta ~signal with
           | Keeper_world_observation_board_signal.Unavailable unavailable ->
             retain_unavailable_board_routing
               ~config
               ~meta
               ~signal
               ~pending:
                 (Board_wake.board_routing_pending_stimulus
                    ~sender_kind
                    ~arrived_at:(Time_compat.now ())
                    addressed)
               unavailable;
             Otel_metric_store.inc_counter
               Keeper_metrics.(to_string KeepaliveSignalFailures)
               ~labels:[ ("keeper", meta.name); ("phase", "board_signal_read") ]
               ();
             Log.Keeper.warn
               "board signal relevance read unavailable: \
                keeper=%s post=%s error=%s"
               meta.name
               signal.post_id
               (Keeper_world_observation_board_signal.unavailable_to_string
                  unavailable)
           | Keeper_world_observation_board_signal.Available
               Keeper_board_audience.Ignore ->
             if Option.is_some entry_opt
             then
               Otel_metric_store.inc_counter
                 Keeper_metrics.(to_string BoardSignalNoWakeTotal)
                 ~labels:
                   [ ("keeper", meta.name)
                   ; ("kind", signal_kind_label)
                   ; ("audience", Keeper_board_audience.label audience)
                   ]
                 ()
           | Keeper_world_observation_board_signal.Available
               Keeper_board_audience.Judge_discoverable ->
             if Option.is_some entry_opt
             then (
               (* Comments and edits carry their own identity. Persist each
                  live event now; a post cursor is not an edit-event ledger. *)
               match signal.kind with
               | Board_dispatch.Board_comment_added _
               | Board_dispatch.Board_post_updated _ ->
                 record_board_attention_candidate
                   ~config
                   ~signal_kind_label
                   ~audience_label:(Keeper_board_audience.label audience)
                   ~meta
                   addressed
               | Board_dispatch.Board_post_created
               | Board_dispatch.Board_reaction_changed _
               | Board_dispatch.Board_vote_cast _ ->
                 Otel_metric_store.inc_counter
                   Keeper_metrics.(to_string KeepaliveSignalFailures)
                   ~labels:
                     [ ("keeper", meta.name)
                     ; ("phase", "unexpected_discoverable_immediate_route")
                     ]
                   ();
                 Log.Keeper.error
                   "board immediate route returned discoverable judgment: keeper=%s post=%s"
                   meta.name
                   signal.post_id)
           | Keeper_world_observation_board_signal.Available
               (Keeper_board_audience.Deliver reason) ->
             let wake_policy = Board_wake.wake_policy ~sender_kind reason in
             (match
                deliver_addressed_board_signal ~config ~reason ~sender_kind ~addressed meta
              with
              | Error detail ->
                Otel_metric_store.inc_counter
                  Keeper_metrics.(to_string KeepaliveSignalFailures)
                  ~labels:
                    [ ("keeper", meta.name); ("phase", "board_signal_delivery") ]
                  ();
                Log.Keeper.warn
                  "board signal durable delivery failed: keeper=%s reason=%s post=%s error=%s"
                  meta.name
                  (Board_wake.wake_reason_label reason)
                  signal.post_id
                  detail
              | Ok () ->
                Otel_metric_store.inc_counter
                  Keeper_metrics.(to_string BoardSignalDeliveryTotal)
                  ~labels:
                    [ ("keeper", meta.name)
                    ; ("kind", signal_kind_label)
                    ; ("audience", Keeper_board_audience.label audience)
                    ]
                  ();
                (* Read again, whether it is paused included: the Keepers
                   before this one took turns, and this one may have registered
                   or resumed since its settings were read. *)
                (match
                   Keeper_registry.get_with_health ~base_path:config.base_path meta.name
                 with
                 | None ->
                   Log.Keeper.info
                     "board signal durably queued for unregistered Keeper: keeper=%s reason=%s post=%s"
                     meta.name
                     (Board_wake.wake_reason_label reason)
                     signal.post_id
                 | Some (entry, (_ : Keeper_registry.registry_entry_health)) ->
                   if entry.meta.paused || entry.phase = Keeper_state_machine.Paused
                   then
                     Log.Keeper.info
                       "board signal queued for paused Keeper: keeper=%s reason=%s post=%s"
                       meta.name
                       (Board_wake.wake_reason_label reason)
                       signal.post_id
                   else (
                     match wake_policy with
                     | Carry ->
                       Log.Keeper.debug
                         "board signal queued with Carry policy (no immediate wakeup): keeper=%s reason=%s post=%s"
                         meta.name
                         (Board_wake.wake_reason_label reason)
                         signal.post_id
                     | At_tick ->
                       notify_at_tick_pending
                         ~base_path:config.base_path
                         ~keeper_name:meta.name
                         ~now:(Time_compat.now ())
                         ();
                       Log.Keeper.info
                         "board signal queued with At_tick policy for staggered coalescing: keeper=%s reason=%s post=%s"
                         meta.name
                         (Board_wake.wake_reason_label reason)
                         signal.post_id
                     | Now ->
                       let outcome =
                         let intent =
                           match reason with
                           | Board_wake.Broadcast -> Keeper_registry.Broadcast_signal
                           | Board_wake.Explicit_mention
                           | Board_wake.Comment_on_self_post
                           | Board_wake.Reply_to_self_comment
                           | Board_wake.Reaction_after_self_activity
                           | Board_wake.Vote_on_self_post
                           | Board_wake.Vote_on_self_comment ->
                             Keeper_registry.Reactive_signal
                         in
                         Keeper_registry.wakeup_running
                           ~intent
                           ~base_path:config.base_path
                           meta.name
                       in
                       match outcome with
                       | Keeper_registry.Signaled ->
                         Log.Keeper.info
                           "board signal wakeup: keeper=%s reason=%s post=%s"
                           meta.name
                           (Board_wake.wake_reason_label reason)
                           signal.post_id
                       | Keeper_registry.Deferred_unregistered
                       | Keeper_registry.Deferred_not_running _
                       | Keeper_registry.Deferred_lifecycle _ ->
                         Log.Keeper.info
                           "board signal durably queued; live wake deferred: keeper=%s reason=%s post=%s"
                           meta.name
                           (Board_wake.wake_reason_label reason)
                           signal.post_id))))
          with
          | Eio.Cancel.Cancelled _ as exn -> raise exn
          | exn ->
            Otel_metric_store.inc_counter
              Keeper_metrics.(to_string KeepaliveSignalFailures)
              ~labels:[ ("keeper", keeper_name); ("phase", "board_lane_failure") ]
              ();
            Log.Keeper.warn
              "board signal lane failed independently: keeper=%s post=%s error=%s"
              keeper_name
              signal.post_id
              (Printexc.to_string exn))
      target_lanes));
  Option.iter (fun dispatch -> dispatch (List.rev !candidates)) dispatch_attention
;;

(* Per-stage timing for Phase 0 profiling, kept in memory and flushed as an
   aggregate at snapshot cadence inside the existing snapshot JSON. Each stage
   has its own ring because the stages run on different fibers and at
   different rates: presence and snapshot on the chores clock, board and turn
   on the event line requester. One record per cycle would pair a stage with
   another fiber's cycle. *)
type stage_ring =
  { samples : float array
  ; mutable next : int
  ; mutable filled : int
  }

type stage_timing =
  { presence : stage_ring
  ; snapshot : stage_ring
  ; board : stage_ring
  ; turn : stage_ring
  }

let stage_timing_ring_size = Env_config_keeper.KeeperProactive.stage_timing_ring_size

let create_stage_timing () =
  let size = stage_timing_ring_size () in
  let ring () = { samples = Array.make size 0.0; next = 0; filled = 0 } in
  { presence = ring (); snapshot = ring (); board = ring (); turn = ring () }
;;

let record_stage ring ~started ~finished =
  let size = Array.length ring.samples in
  ring.samples.(ring.next) <- (finished -. started) *. 1000.0;
  ring.next <- (ring.next + 1) mod size;
  if ring.filled < size then ring.filled <- ring.filled + 1
;;

let stage_timing_to_json timing =
  let stage ring =
    match ring.filled with
    | 0 -> `Null
    | filled ->
      let recorded = Array.sub ring.samples 0 filled in
      Array.sort Float.compare recorded;
      let last = filled - 1 in
      let at percentile = `Float recorded.(Tool_rank_laws.rounded percentile last) in
      `Assoc
        [ "p50", at P50
        ; "p95", at P95
        ; "max", `Float recorded.(last)
        ; "samples", `Int filled
        ]
  in
  match timing.presence.filled, timing.snapshot.filled, timing.board.filled, timing.turn.filled with
  | 0, 0, 0, 0 -> `Null
  | _, _, _, _ ->
    `Assoc
      [ "presence", stage timing.presence
      ; "snapshot", stage timing.snapshot
      ; "board", stage timing.board
      ; "turn", stage timing.turn
      ]
;;
