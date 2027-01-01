(* ------------------------------------------------------------------------- *)
(* Lifecycle hook wiring                                                     *)
(* ------------------------------------------------------------------------- *)

(* The Goals [task_id] is linked to, sorted and without repeats. The Task
   record names none; the Goal-Task link registry holds them. The read takes
   no file lock. An unreadable registry is logged and told apart from an
   empty one: the event goes out with no [goal] pointer, and a registry that
   read as "nothing is linked" when it is damaged would let a [goal:<id>]
   cable pass the event over without a trace. *)
let goals_of_task config ~task_id : Patchbay_producer.task_goals =
  match Workspace_goal_index.read_task_goal_map_r config with
  | Ok by_task ->
      Patchbay_producer.Goals_linked
        (Workspace_goal_index.goals_for_task by_task ~task_id
        |> List.sort_uniq String.compare)
  | Error reason ->
      Log.Keeper.warn
        "patchbay_runtime: goal links unreadable, sent with no goal pointer \
         task=%s: %s"
        task_id reason;
      Patchbay_producer.Goals_unread

(* The same Goals for an event whose row is kept until it is routed: from the
   primary registry alone, since the row is closed for good once they are read.
   A recovery copy may be older, and could pass a [goal:<id>] cable over or
   ring one whose Goal was unlinked. *)
let goals_of_kept_task config ~task_id : Patchbay_producer.task_goals =
  match Workspace_goal_index.task_goals_authoritative_r config ~task_id with
  | Ok goal_ids -> Patchbay_producer.Goals_linked goal_ids
  | Error reason ->
      Log.Keeper.warn
        "patchbay_runtime: goal links unreadable, the event is kept for the \
         cables that ask for one task=%s: %s"
        task_id reason;
      Patchbay_producer.Goals_unread

(* [happened_at] is when the event happened: an earlier delivery of it is
   looked for from that day on, whenever the row is routed. Kept rows may be
   replayed inside an unrelated Keeper turn's commit hook, so mask ambient
   turn bindings before routing. *)
let route_kept_row ~config ?now ~happened_at ?goal_links ?outcome ?rejection
    ~subject_owner ~on_refusal envelope =
  Dispatch_caller.without_turn @@ fun () ->
  Patchbay_routing.kept_pass ~on_refusal (fun () ->
      Patchbay_routing.plan ~config ?now ~happened_at ?goal_links ?outcome
        ?rejection ~subject_owner envelope)

(* A group check run's end. Its record keeps the run owing this signal until
   the pass answers [Ok]. The reason the end has goes beside the event, to the
   Keepers a cable tells of it. *)
let publish_check_end ~config ~happened_at
    (finish : Patchbay_producer.check_finish) =
  let fact =
    Patchbay_producer.Check_finished
      { finish; goals = goals_of_kept_task config ~task_id:finish.task_id }
  in
  route_kept_row ~config ~happened_at
    ~goal_links:(Patchbay_producer.goal_links fact)
    ?outcome:
      (Option.map
         (fun words -> Keeper_event_queue.Outcome_text words)
         (Keeper_check_ending.words finish.ending))
    ~subject_owner:Patchbay_routing.Owner_in_backlog ~on_refusal:Patchbay_routing.Keep_retryable
    (Patchbay_producer.envelope fact)

(* The same for a producer that keeps a cursor of its own and notes a pass
   that raised itself. *)
let emit_kept ~config ?now ~happened_at envelope =
  if Shutdown.is_shutting_down_global () then Error `Server_stopping
  else
    let pass =
      Patchbay_routing.plan ~config ?now ~happened_at ~subject_owner:Patchbay_routing.Owner_in_backlog envelope
    in
    match pass.Patchbay_routing.unread with
    | _ :: _ as unread -> Error (`Patches_unread (Patchbay_routing.patches_unread_detail unread))
    | [] -> (
        let routed = pass.Patchbay_routing.run pass.Patchbay_routing.effects in
        match Patchbay_routing.after_pass ~on_refusal:Patchbay_routing.Keep_retryable routed with
        | Patchbay_routing.Row_done -> Ok (List.map fst routed)
        | Patchbay_routing.Row_kept (Patchbay_routing.Kept_server_stopping (_ : string)) -> Error `Server_stopping
        | Patchbay_routing.Row_kept (Patchbay_routing.Kept_receiver_refused detail) ->
            Error (`Receiver_refused detail))

(* What becomes of a due occurrence of a schedule. The scheduler keeps the
   occurrence until it is accepted and hands it over again otherwise. *)
type schedule_tick =
  | Scheduler_wakes of {
      wake_at : float;
      settle : Patchbay_passage.outcome -> unit;
    }
      (* A cable that wakes joins the schedule to the inbox of an operator's
         Keeper. The scheduler queues the occurrence itself, as it does for a
         schedule no patch routes: the row keeps the schedule's reply
         destination, and the next occurrence waits while the Keeper still
         holds this one. [wake_at] is when the cable lets the turn open: the
         time the occurrence was due, or the Keeper's first tick boundary
         after it. [settle] writes what the scheduler's queueing came to on
         the lines of the cables. *)
  | Tick_only of { deliver : unit -> (bool, string) result }
      (* No cable wakes the Keeper, or the Keeper belongs to a person.
         [deliver] routes the tick as any other event: the cable adds a row
         with its own wake and the verdict on its patch, for which alone a
         person's Keeper opens a turn. It answers whether the Keeper has the
         row. A row the Keeper's queue refused answers [Error], and the
         occurrence is for one Keeper, so it stays with the scheduler. *)

type schedule_tick_refusal =
  | Tick_not_decided of string
  | Reply_needs_a_waking_cable
  | Reply_has_no_row

let schedule_tick_refusal_to_string = function
  | Tick_not_decided detail -> detail
  | Reply_needs_a_waking_cable ->
      "Connect the schedule to its Keeper inbox with wake = now or at_tick to \
       retain the reply destination"
  | Reply_has_no_row ->
      "The schedule answers in the conversation it was made in. Its Keeper \
       belongs to a person and takes a schedule only as the row of a cable, \
       which does not keep that place. Make the schedule outside a \
       conversation, for example on the dashboard"

(* Reads the patches and decides, and delivers nothing: the scheduler asks
   before it claims an occurrence and again when it does. The tick's id
   comes from the occurrence, and a Keeper takes an event id once, looked
   for from the day the occurrence was due. [needs_reply] says the schedule
   names where its result goes. Who queues the row is the law's answer
   ({!Patchbay_loop_laws.Tick.writer_of}). *)
let schedule_tick ~(config : Workspace.config) ~now ~due_at ~schedule_id
    ~occurrence_id ~keeper_name ~message ~needs_reply =
  let module Tick = Patchbay_loop_laws.Tick in
  if Shutdown.is_shutting_down_global () then
    Error (Tick_not_decided Patchbay_routing.server_stopping)
  else
    match
      Patchbay_routing.plan ~config ~now ~happened_at:due_at ~subject_owner:Patchbay_routing.Owner_in_backlog
        (Patchbay_producer.envelope
           (Schedule_due { schedule_id; occurrence_id; keeper_name; message }))
    with
    | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
    | exception exn -> Error (Tick_not_decided (Printexc.to_string exn))
    | { Patchbay_routing.unread = _ :: _ as unread; _ } ->
        Error (Tick_not_decided (Patchbay_routing.patches_unread_detail unread))
    | pass -> (
        (* The engine merges the cables that carry one event to one Keeper
           into one wake, so at most one effect wakes for the tick. *)
        let waking = function
          | Patchbay_engine.Wake_keeper
              { keeper_name = name
              ; wake
              ; envelope
              ; patch_id
              ; cable_id
              ; ends
              ; also_via
              ; operator_authority = (_ : bool)
              }
            when String.equal name keeper_name -> (
              let record =
                Patchbay_keeper_delivery.record_wake ~config ~now:pass.Patchbay_routing.passed_at ~keeper_name ~wake
                  ~patch_id ~cable_id ~ends ~also_via ~revision_for:pass.revision_for ~envelope
              in
              match wake with
              | Patchbay_first_class.Wake_steer | Patchbay_first_class.Wake_now
                ->
                  Some (due_at, record)
              | Patchbay_first_class.Wake_at_tick ->
                  Some
                    ( Keeper_keepalive_signal.next_turn_tick ~now:due_at
                        ~keeper_name,
                      record )
              | Patchbay_first_class.Wake_carry -> None)
          | Patchbay_engine.Wake_keeper _
          | Patchbay_engine.Withheld_from_keeper _
          | Patchbay_engine.Withheld_goal_links_unread _
          | Patchbay_engine.Withheld_delivery_unread _
          | Patchbay_engine.Withheld_no_member _
          | Patchbay_engine.Withheld_loop _
          | Patchbay_engine.Withheld_quorum_short _
          | Patchbay_engine.Withheld_gate_unread _
          | Patchbay_engine.Withheld_gate_shut _
          | Patchbay_engine.Passed_on _
          | Patchbay_engine.Trigger_addon_refresh _
          | Patchbay_engine.Trigger_addon_act _
          | Patchbay_engine.Trigger_panel_deliberate _
          | Patchbay_engine.Trigger_patch_walk _ ->
              None
        in
        match
          Tick.writer_of
            (List.find_map waking pass.Patchbay_routing.effects)
            needs_reply
            (pass.Patchbay_routing.receiver keeper_name)
        with
        | Tick.Scheduler_writes (wake_at, record) ->
            let others =
              List.filter
                (fun effect_ -> Option.is_none (waking effect_))
                pass.Patchbay_routing.effects
            in
            Ok
              (Scheduler_wakes
                 {
                   wake_at;
                   settle =
                     (fun outcome ->
                       record outcome;
                       (* Running the other effects tells the screens. With
                          none, the line just written is told here. *)
                       match others with
                       | [] -> Patchbay_routing.broadcast_patchbay_updated ()
                       | _ :: _ ->
                           let (_ :
                                 (Patchbay_engine.dispatched_effect
                                 * Patchbay_keeper_delivery.delivery_outcome)
                                 list) =
                             pass.Patchbay_routing.run others
                           in
                           ());
                 })
        | Tick.Cable_writes ->
            Ok
              (Tick_only
                 {
                   deliver =
                     (fun () ->
                       (* The pass was read when the tick was decided, with
                          every patch read. A schedule's cable ends at a
                          Keeper's inbox, and the engine hands a tick to its
                          own Keeper alone, so any row is that Keeper's. *)
                       Patchbay_routing.kept_pass_outcomes ~on_refusal:Patchbay_routing.Keep_every_refusal
                         (fun () -> pass)
                       |> Result.map (List.exists Patchbay_routing.left_a_row));
                 })
        | Tick.Owner_not_read ->
            Error (Tick_not_decided (Patchbay_keeper_delivery.refusal_detail Patchbay_keeper_delivery.Await_owner))
        | Tick.Reply_needs_a_waking_cable -> Error Reply_needs_a_waking_cable
        | Tick.Reply_has_no_row -> Error Reply_has_no_row)

(* A Task row's flaw progress as the Patchbay hears it: its kind, without the
   baseline's flaws. *)
let flaw_progress_tag :
    Masc_domain.Flaw_rejection.progress -> Patchbay_task_input.Flaw_progress.t =
  function
  | Masc_domain.Flaw_rejection.First -> Patchbay_task_input.Flaw_progress.First
  | Masc_domain.Flaw_rejection.Shrunk -> Patchbay_task_input.Flaw_progress.Shrunk
  | Masc_domain.Flaw_rejection.Not_shrinking { previous = _ } ->
      Patchbay_task_input.Flaw_progress.Not_shrinking

(* What a Task fact leaves in the backlog's outbox, written by the commit
   that makes it true: a move, a creation, or a verdict. The row holds the
   event's id, its revision, and the performer and the Goal links as the
   commit leaves them. A server that stops after the commit routes the row
   when it starts again. With no patch directory nothing listens, and no row
   is written.

   The outbox reads [canonical_details] again when the backlog is loaded and
   refuses a row whose fields do not match it
   ({!Patchbay_task_input.evidence}), so each kind writes the fields its
   check names. *)
let prepare_patchbay_task_source config
    (observation : Workspace_hooks.patchbay_task_observation) =
  if
    not
      (Sys.file_exists
         (Patchbay_toml.patches_dir ~config_root:(Patchbay_routing.config_root_of config)))
  then None
  else
    let named = function
      | Some name when not (String.equal (String.trim name) "") -> Some name
      | Some _ | None -> None
    in
    (* The row is part of the backlog, which refuses to load a row whose
       links are blank or repeated, so the links come from the read the
       backlog's own writes use: it answers only exact identities. A
       registry it cannot answer from is written as "not read yet": the
       commit that next changes the Task's links stores them on the row
       ([Workspace_patchbay_task_outbox.freeze_links]), and a row routed
       before that reads them then. *)
    let links_now ~task_id =
      match Workspace_goal_index.task_goals_authoritative_r config ~task_id with
      | Ok linked -> Patchbay_task_input.Known linked
      | Error reason ->
          Log.Keeper.warn
            "patchbay_runtime: goal links not read, left to the routing pass \
             task=%s: %s"
            task_id reason;
          Patchbay_task_input.Awaiting_index
    in
    let row ~event_id ~task_id ~work ~actor ~owner ~goal_ids ~revision_digest
        ~submission_verification_id ~details =
      let input : Patchbay_task_input.intent =
        {
          event_id;
          observed_at = Time_compat.now ();
          task_id;
          work;
          actor;
          owner;
          goal_ids;
          revision_digest;
          submission_verification_id;
          verification_history = None;
          canonical_details = Some (Yojson.Safe.to_string details);
          causes = [];
          turn_ref = None;
        }
      in
      Some (input, fun (_ : Patchbay_task_input.committed) -> ())
    in
    match observation with
    | Workspace_hooks.Transition (Workspace_hooks.Task_moved m as move) ->
        (* The revision digest is taken over this JSON. *)
        let details = Workspace_task_observation.details_json move in
        let submission_verification_id =
          match m.action, m.to_status with
          | Submit_for_verification, AwaitingVerification { verification_id; _ } ->
              Some verification_id
          | Submit_for_verification, (Todo | Claimed _ | InProgress _ | Done _ | Cancelled _)
          | (Claim | Start | Done_action | Cancel | Release), _ -> None
        in
        row
          ~event_id:(Patchbay_routing.next_event_id ~prefix:"task")
          ~task_id:m.task_id
          ~work:(Patchbay_task_input.move m.action)
          ~submission_verification_id
          ~actor:(named (Some m.agent_name))
            (* The owner is the one this move committed. A later move of the
               Task may have changed the backlog before this one is routed. *)
          ~owner:(Masc_domain.task_performer_of_status m.to_status)
          ~goal_ids:(links_now ~task_id:m.task_id)
          ~revision_digest:
            (Patchbay_revision.task_transition_revision_digest
               ~task_id:m.task_id
               ~action_tag:(Masc_domain.task_action_to_string m.action)
               ~details)
          ~details:(Patchbay_revision.canonicalize_json_for_digest details)
    | Workspace_hooks.Creation { task; goal_id } ->
        row
          ~event_id:(Patchbay_routing.next_event_id ~prefix:"task")
          ~task_id:task.id ~work:Patchbay_task_input.Created
          ~submission_verification_id:None
          ~actor:(named task.created_by) ~owner:None
            (* The creation names the Goal it linked, so the registry is not
               read. *)
          ~goal_ids:(Patchbay_task_input.Known (Option.to_list goal_id))
          ~revision_digest:
            (Patchbay_revision.task_created_revision_digest ~task_id:task.id)
          ~details:
            (`Assoc
               [
                 ("task_id", `String task.id);
                 ("title", `String task.title);
                 ("priority", `Int task.priority);
                 ("created_by", Json_encode.string_opt task.created_by);
                 ("goal_id", Json_encode.string_opt goal_id);
                 ( "predecessor_task_id",
                   Json_encode.string_opt task.predecessor_task_id );
               ])
    | Workspace_hooks.Decision
        { task_id; producer; verification_id; authority; outcome; details } ->
        (* A rejection that named flaws writes their progress into the row's
           source too, so the outbox's own check reads it there. *)
        let work, details =
          match outcome with
          | Workspace_hooks.Decided_approval ->
              (Patchbay_task_input.Approved producer, details)
          | Workspace_hooks.Decided_rejection ->
              (Patchbay_task_input.Rejected producer, details)
          | Workspace_hooks.Decided_flaw_rejection progress ->
              let progress = flaw_progress_tag progress in
              ( Patchbay_task_input.Rejected_with_flaws { producer; progress },
                details
                @ [
                    ( Patchbay_task_input.flaw_progress_key,
                      `String (Patchbay_task_input.Flaw_progress.to_string progress)
                    );
                  ] )
        in
        (* A verification is answered at most once: a verdict is admitted
           only while the Task awaits that verification, and a resubmission
           opens a new one. So its id names this event and its revision. *)
        row ~event_id:verification_id ~task_id ~work
          ~submission_verification_id:None
          ~actor:(Some (Masc_domain.completion_authority_actor authority))
          ~owner:(Some producer)
          ~goal_ids:(links_now ~task_id)
          ~revision_digest:verification_id ~details:(`Assoc details)

(* A row written while the link registry could not be read is read again
   here. When it still cannot be read the event carries no Goal pointer, and
   a cable that asks for one says so in its passage record. *)
let route_task_row ~config (row : Patchbay_task_input.committed) =
  let open Result.Syntax in
  let* rejection = Patchbay_task_input.rejection row in
  let input = row.input in
  let goals =
    match input.goal_ids with
    | Patchbay_task_input.Known linked -> Patchbay_producer.Goals_linked linked
    | Patchbay_task_input.Awaiting_index ->
        (* The same primary-only read as admission. *)
        goals_of_kept_task config ~task_id:input.task_id
  in
  let fact =
    Patchbay_producer.of_task_work ~event_id:input.event_id
      ~task_id:input.task_id ~work:input.work ~goals
      ~submission_verification_id:input.submission_verification_id
      ~revision_digest:input.revision_digest ~actor:input.actor
  in
  route_kept_row ~config ~happened_at:input.observed_at ?rejection
    ~goal_links:(Patchbay_producer.goal_links fact)
    ~subject_owner:(Patchbay_routing.Owner_at_event input.owner) ~on_refusal:Patchbay_routing.Keep_retryable
    (Patchbay_producer.envelope fact)

(* A webhook delivery the ingress store holds, routed as the event its row
   is. *)
let route_webhook_row ~config (row : Lane_webhook_ingress_store.row) =
  Result.bind (Lane_webhook_ingress_store.envelope row)
    (route_kept_row ~config
       ~happened_at:row.Lane_webhook_ingress_store.observed_at
       ~subject_owner:Patchbay_routing.Owner_in_backlog ~on_refusal:Patchbay_routing.Keep_retryable)

(* One pass over a store at a time. A call that arrives during a pass asks
   for one more after it, so a row committed while the pass was reading its
   last one is not left until the next commit. *)
type drain_state = Drain_idle | Draining | Draining_asked_again

let coalesced_drain ~label drain =
  let state = Atomic.make Drain_idle in
  let rec pass ~config =
    (match drain ~config with
     | Ok () -> ()
     | Error detail ->
         Log.Keeper.warn
           "patchbay_runtime: %s not routed, the rows stay in their store: %s"
           label detail
     | exception (Eio.Cancel.Cancelled _ as exn) ->
         Atomic.set state Drain_idle;
         raise exn
     | exception exn ->
         Log.Keeper.warn "patchbay_runtime: %s raised: %s" label
           (Printexc.to_string exn));
    if not (Atomic.compare_and_set state Draining Drain_idle) then begin
      Atomic.set state Draining;
      pass ~config
    end
  in
  let rec ask ~config =
    if Atomic.compare_and_set state Drain_idle Draining then pass ~config
    else if Atomic.compare_and_set state Draining Draining_asked_again then ()
    else
      match Atomic.get state with
      | Draining_asked_again -> ()
      | Drain_idle | Draining -> ask ~config
  in
  ask

let drain_task_rows =
  coalesced_drain ~label:"Task moves" (fun ~config ->
      let prepare (row : Patchbay_task_input.committed) =
        match row.input.verification_history with
        | None -> Ok ()
        | Some history ->
          Workspace_utils_ops.log_verification_event config history
          |> Result.map_error (Printf.sprintf "Task %s history: %s" row.input.task_id)
      in
      Workspace_patchbay_task_outbox.drain config
        ~prepare
        ~accept:(route_task_row ~config))

let drain_webhook_rows =
  coalesced_drain ~label:"webhook deliveries" (fun ~config ->
      Lane_webhook_ingress_store.drain ~config
        ~accept:(route_webhook_row ~config))

(* Runs [work] on a fiber of the server, after the caller's next pause: a
   Task write and a webhook request do not wait for routing. With no server
   switch (a standalone run, a unit test) it runs here. While the server
   shuts down it does not run: the row stays in its store, and the next start
   routes it. *)
let on_server_fiber ~label work =
  let guarded () =
    try work () with
    | Eio.Cancel.Cancelled _ as exn -> raise exn
    | exn ->
        Log.Keeper.warn "patchbay_runtime: %s raised: %s" label
          (Printexc.to_string exn)
  in
  match Eio_context.get_owner_root_switch_opt () with
  | Some sw -> (
      match Eio.Switch.check sw with
      | exception Eio.Cancel.Cancelled _ -> ()
      | exception Invalid_argument _ -> ()
      | () -> (
          try
            Eio.Fiber.fork ~sw (fun () ->
                Eio.Fiber.yield ();
                guarded ())
          with Eio.Cancel.Cancelled _ -> ()))
  | None -> (
      match Eio_context.owner_post () with
      | Some post -> (
          (* Another domain owns the server's switch. *)
          match Eio_context.get_root_switch_opt () with
          | None -> ()
          | Some (_ : Eio.Switch.t) -> (
              try post guarded with
              | Eio.Cancel.Cancelled _ -> ()
              | exn ->
                  Log.Keeper.warn
                    "patchbay_runtime: %s was not handed over: %s" label
                    (Printexc.to_string exn)))
      | None ->
          (* This domain owns the switch, and it is stopping; or there is no
             server. *)
          if Eio_context.root_switch_on_current_domain () then ()
          else guarded ())

let offer_task_sources ~config =
  on_server_fiber ~label:"Task moves" (fun () -> drain_task_rows ~config)

let offer_webhook_sources ~config =
  on_server_fiber ~label:"webhook deliveries" (fun () ->
      drain_webhook_rows ~config)

(* A host lists the signals it still owes, so with none listed this reads
   no receipt and no patch. Each host publishes on a fiber of its own, one
   pass at a time: an add-on act's dispatch holds that host's ledger while
   the worker answers, and a deliberation's end waits behind it only when a
   cable carries the end into an add-on act. *)
let drain_addon_signals =
  coalesced_drain ~label:"add-on completed signals" (fun ~config ->
      Patchbay_addon_host.publish_owed ~config
        ~emit:(Patchbay_routing.emit_for_addon ~config);
      Ok ())

let drain_panel_signals =
  coalesced_drain ~label:"deliberation end signals" (fun ~config ->
      Patchbay_panel_host.publish_owed ~config
        ~emit:(Patchbay_routing.emit_for_panel ~config);
      Ok ())

let drain_walk_signals =
  coalesced_drain ~label:"walk end signals" (fun ~config ->
      Patchbay_walk_host.publish_owed
        ~ground:(fun () -> Patchbay_walk_host.live_ground ~config)
        ~config ~exits:(Patchbay_routing.walk_exits ~config);
      Ok ())

let offer_host_signals ~config =
  on_server_fiber ~label:"add-on completed signals" (fun () ->
      drain_addon_signals ~config);
  on_server_fiber ~label:"deliberation end signals" (fun () ->
      drain_panel_signals ~config);
  on_server_fiber ~label:"walk end signals" (fun () ->
      drain_walk_signals ~config)

let recover_sources ~config =
  offer_task_sources ~config;
  offer_webhook_sources ~config;
  offer_host_signals ~config

let current_keeper_safe () =
  try Dispatch_caller.current_keeper () with Effect.Unhandled _ -> None

let current_turn_ref_safe () =
  try Dispatch_caller.current_turn_ref () with Effect.Unhandled _ -> None
