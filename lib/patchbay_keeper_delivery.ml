module Declaration = Patchbay_loop_laws.Declaration

let cable_event_id : Keeper_event_queue.stimulus_payload -> string option = function
  | Patchbay_event event -> Some event.pe_event_id
  | Connector_attention { event_id; _ } -> Some event_id
  | Schedule_due wake ->
      Some (Patchbay_producer.schedule_tick_event_id ~occurrence_id:wake.occurrence_id)
  | Board_signal _ | Board_routing_pending _ | Board_attention _ | Bootstrap
  | Hitl_resolved _ | Ask_answered _ | Completion_authority_rejected _
  | Task_outcome _ | Task_cancelled _ | Workspace_message _ | Delegate_completed _
  | Tool_result_ready _ | Check_run_finished _ | Fork_completed _ -> None

type cable_turn = { turn_started_at : float; event_ids : string list }

let cable_turn (entry : Keeper_registry.registry_entry) =
  match entry.current_turn_observation with
  | None -> None
  | Some turn -> (
      match turn.wake with
      | Keeper_registry.Proactive_tick | Keeper_registry.Chat_request -> None
      | Keeper_registry.Woken payloads -> (
          match List.filter_map cable_event_id payloads with
          | [] -> None
          | _ :: _ as event_ids ->
              Some { turn_started_at = turn.started_at; event_ids }))

let cable_turns ~base_path =
  Keeper_registry.all ~base_path ()
  |> List.filter_map (fun (entry : Keeper_registry.registry_entry) ->
         Option.map (fun turn -> (entry.name, turn)) (cable_turn entry))
  |> List.sort (fun (a, (_ : cable_turn)) (b, (_ : cable_turn)) ->
         String.compare a b)

(* ------------------------------------------------------------------------- *)
(* Keeper delivery (stages RFC §7.7)                                         *)
(* ------------------------------------------------------------------------- *)

(* The cable's wake in the Keeper side's words. The cable chose it, so the
   table that picks a wake from an input's kind and sender is not asked. *)
let keeper_wake_policy = function
  | Patchbay_first_class.Wake_steer | Patchbay_first_class.Wake_now ->
      Keeper_keepalive_signal.Now
  | Patchbay_first_class.Wake_at_tick -> Keeper_keepalive_signal.At_tick
  | Patchbay_first_class.Wake_carry -> Keeper_keepalive_signal.Carry

(* Use the host's terminal fact even when no text accompanied it. A subject
   is not necessarily a Board post. Preserve the exact key the host supplied. *)
let work_outcome (envelope : Patchbay_signal.trigger_envelope) outcome =
  let module Q = Keeper_event_queue in
  let deliberation status =
    Some
      (Q.Deliberation
         { subject = envelope.subject_key
         ; status
         ; text = Option.bind outcome Q.work_outcome_text
         })
  in
  let open Patchbay_signal in
  match envelope.fact with
  | Panel_settled -> deliberation Q.Settled
  | Panel_degraded -> deliberation Q.Degraded
  | Tool_called _ | Tool_succeeded _ | Tool_failed _ | Turn_closed
  | Approval _ | Task_submitted | Task_created | Task_transitioned _
  | Goal_phase_changed _ | Goal_measured | Goal_criterion_reviewed | Verification_verdict _
  | Addon_output_committed _ | Addon_exact_requested _
  | Addon_action_completed _ | Schedule_tick _
  | Group_all_idle | Board_post_published | Board_comment_published
  | Board_upvoted | Walk_ended _ | Check_ended _ | Connector_message _
  | Connector_answer _ | Owner_mentioned _ | Tool_input _ ->
      outcome

(* One routed event as a row of a Keeper's queue. The row's id comes from the
   event alone, so the same event delivered to that Keeper again, by another
   cable or a later pass, names the row already there. The urgency records
   the wake. The payload is the sentence and no patchbay structure, and
   [outcome] for three kinds of end: what a deliberation concluded, as the
   host that published the end read it ([Patchbay_panel_host.emit]), the
   reason a check run ended with ([publish_check_end]), and what a walk
   answered with whose text it had read. A [steer] cable adds
   the add-on output it carried, which a running turn is shown. *)
let keeper_event_stimulus ~now ~wake ~operator_authority ~outcome
    (envelope : Patchbay_signal.trigger_envelope) : Keeper_event_queue.stimulus
    =
  let event : Keeper_event_queue.patchbay_event =
    {
      pe_event_id = envelope.event_id;
      pe_sentence = Patchbay_event_words.keeper_note_sentence (Patchbay_event_words.envelope_note envelope);
      pe_operator_summary = Some (Patchbay_event_words.operator_note_sentence_ko envelope);
      pe_outcome = work_outcome envelope outcome;
      pe_receiver_admitted = operator_authority;
      pe_cue =
        Option.map
          (fun (cue_installation_id, cue_output_id) ->
            {
              Keeper_event_queue.cue_installation_id;
              cue_output_id;
            })
          (Patchbay_engine.steering_output ~wake envelope);
    }
  in
  {
    post_id = Keeper_event_queue.patchbay_event_post_id event;
    urgency =
      Keeper_keepalive_signal.urgency_of_stimulus_wake_policy
        (keeper_wake_policy wake);
    arrived_at = now;
    payload = Keeper_event_queue.Patchbay_event event;
  }

(* The hint that follows a committed row. The row is durable, so a Keeper
   that is not running loses nothing: it reads the row on its next cycle, and
   an [at_tick] row a restart left wakes it at the next tick boundary. *)
let hint_keeper_wake ~base_path ~now ~keeper_name ~event_id = function
  | Keeper_keepalive_signal.Carry -> ()
  | Keeper_keepalive_signal.At_tick ->
      if Keeper_registry.is_registered ~base_path keeper_name then
        Keeper_keepalive_signal.notify_at_tick_pending ~base_path ~keeper_name
          ~now ()
  | Keeper_keepalive_signal.Now -> (
      match
        Keeper_registry.wakeup_running ~intent:Keeper_registry.Reactive_signal
          ~base_path keeper_name
      with
      | Keeper_registry.Signaled -> ()
      | Keeper_registry.Deferred_unregistered ->
          Log.Keeper.info
            "patchbay_runtime: wake deferred, keeper is not registered \
             keeper=%s event=%s"
            keeper_name event_id
      | Keeper_registry.Deferred_not_running phase ->
          Log.Keeper.info
            "patchbay_runtime: wake deferred keeper=%s phase=%s event=%s"
            keeper_name
            (Keeper_state_machine.phase_to_string phase)
            event_id
      | Keeper_registry.Deferred_lifecycle denial ->
          Log.Keeper.info
            "patchbay_runtime: wake deferred by lifecycle keeper=%s reason=%s \
             event=%s"
            keeper_name
            (Keeper_lifecycle_admission.autonomous_denial_to_wire denial)
            event_id)

(* Whose Keeper a name is, for {!Patchbay_loop_laws.Recipients.admission}. A
   person's Keeper runs on that person's Runtime, so the law admits only a
   patch with authority over it. An access state that cannot be read tells
   no person's Keeper from an operator's, so the name waits until it can. *)
let receiver_of (owner : Runtime_account_access.engine_keeper_admission) =
  match owner with
  | Runtime_account_access.Registered_operator_keeper
  | Runtime_account_access.Unregistered_keeper ->
      Patchbay_loop_laws.Recipients.Open
  | Runtime_account_access.Active_person_keeper { owner; _ } ->
      Patchbay_loop_laws.Recipients.Person (Authz_types.User_id.to_string owner)
  | Runtime_account_access.Owner_disabled _ -> Patchbay_loop_laws.Recipients.Disabled
  | Runtime_account_access.Authz_uncertain -> Patchbay_loop_laws.Recipients.Unread

let keeper_receiver keeper_name =
  receiver_of (Runtime_account_access.engine_keeper_admission keeper_name)

let keeper_receiver_in reading keeper_name =
  receiver_of (Runtime_account_access.engine_keeper_admission_of reading keeper_name)

(* A Keeper is its declaration. A failed lookup for its name settles
   absence only if the parent can still be searched. The declaration
   itself may be unreadable even though this Keeper has a durable queue. *)
let keeper_declaration ~(config : Workspace.config) keeper_name =
  let path =
    Config_dir_resolver.keeper_toml_path_for_base_path
      ~base_path:config.base_path keeper_name
  in
  let detail path code =
    Printf.sprintf "stat %s: %s" path (Unix.error_message code) in
  let parent_error () =
    let dir = Filename.dirname path in
    (* Looking up the directory itself only checks its own parent.
       Resolve an entry inside it to verify search access as well. *)
    match Unix.stat (Filename.concat dir ".") with
    | (_ : Unix.stats) -> None
    | exception Unix.Unix_error (code, _, _) -> Some (detail dir code)
  in
  let file =
    match Unix.stat path with
    | stat ->
        if stat.Unix.st_kind = Unix.S_DIR then Declaration.Missing else Declaration.Found
    | exception Unix.Unix_error ((Unix.ENOENT | Unix.ENOTDIR), _, _) -> Declaration.Missing
    | exception Unix.Unix_error (code, _, _) -> Declaration.Unread (detail path code)
  in
  Declaration.classify file parent_error

let keeper_absent ~config name = Declaration.absent (keeper_declaration ~config name)

(* Why a row the admission law withholds is not delivered: the reason on the
   passage record, and the sentence in the log. *)
let withheld_because = function
  | Patchbay_loop_laws.Recipients.Operator_patch_required ->
      ( Patchbay_passage.Operator_patch_required,
        "the keeper takes rows only from operator patches and its owner's patches" )
  | Patchbay_loop_laws.Recipients.Owner_mismatch ->
      ( Patchbay_passage.Owner_mismatch,
        "the patch belongs to another person than the keeper" )
  | Patchbay_loop_laws.Recipients.Patch_owner_inactive ->
      ( Patchbay_passage.Patch_owner_inactive,
        "the person the patch belongs to is not active" )

type undelivered_cable = {
  cable_id : string;
  to_jack : Patchbay_first_class.in_jack;
  reason : Patchbay_passage.not_delivered;
}

(* What a pass asks of a row for a Keeper's inbox, in the same order: the
   verdict of the engine, then the declaration of the Keeper. *)
let undelivered_cables ~(config : Workspace.config) ~reading
    (patch : Patchbay_toml.patch_doc) =
  let verdict =
    Patchbay_toml.admission
      ~owner_standing:(Patchbay_group_rosters.owner_standing_in reading)
      ~receiver:(keeper_receiver_in reading) patch
  in
  let reason_at name =
    match verdict name with
    | Patchbay_loop_laws.Recipients.Allow (_ : bool) ->
        if keeper_absent ~config name then Some Patchbay_passage.Keeper_absent
        else None
    | Patchbay_loop_laws.Recipients.Await ->
        Some
          (if keeper_absent ~config name then Patchbay_passage.Keeper_absent
           else Patchbay_passage.Keeper_owner_unread)
    | Patchbay_loop_laws.Recipients.Withhold reason ->
        Some (fst (withheld_because reason))
  in
  List.filter_map
    (fun (cable : Patchbay_signal.cable) ->
      let to_jack = cable.to_jack in
      match to_jack.port, to_jack.target with
      | Patchbay_first_class.In_keeper_inbox, Patchbay_first_class.Mod_keeper name ->
          reason_at name
          |> Option.map (fun reason -> { cable_id = cable.id; to_jack; reason })
      | ( Patchbay_first_class.In_keeper_inbox,
          ( Patchbay_first_class.Mod_group _ | Patchbay_first_class.Mod_goal _
          | Patchbay_first_class.Mod_tasks | Patchbay_first_class.Mod_verifier
          | Patchbay_first_class.Mod_panel _ | Patchbay_first_class.Mod_board _
          | Patchbay_first_class.Mod_schedule _ | Patchbay_first_class.Mod_addon _
          | Patchbay_first_class.Mod_tool _ | Patchbay_first_class.Mod_utility _
          | Patchbay_first_class.Mod_walk _ ) )
      | ( ( Patchbay_first_class.In_group_dispatch_one
          | Patchbay_first_class.In_group_route_owner
          | Patchbay_first_class.In_group_broadcast
          | Patchbay_first_class.In_group_quorum _
          | Patchbay_first_class.In_panel_deliberate
          | Patchbay_first_class.In_addon_refresh
          | Patchbay_first_class.In_addon_act _
          | Patchbay_first_class.In_utility_trigger
          | Patchbay_first_class.In_walk_run
          | Patchbay_first_class.In_connector_turn
          | Patchbay_first_class.In_connector_reply
          | Patchbay_first_class.In_tool_run ),
          (_ : Patchbay_first_class.module_addr) ) ->
          None)
    patch.cables

(* Whether a receiver's refusal holds an ordered source row for the next pass,
   or leaves a line on the passage record and lets the store move on so one
   stalled or broken target cannot block unrelated receivers behind it. *)
type refusal =
  | Await_members
  | Await_owner
  | Await_gate
  | Await_goal_links
  | Keeper_retryable of string
      (* A Keeper queue storage or reaction-ledger read failure, unreadable
         Keeper identity check, or webhook body grant write failure. *)
  | Settled of string
      (* A Keeper whose shutdown holds its intake, a Keeper not registered for
         a webhook body grant, or an Add-on refresh, Add-on act, or panel
         deliberation refusal (whose own host receipt owns retries once
         admitted). *)

let refusal_detail = function
  | Await_members -> "group membership is uncertain"
  | Await_owner -> "whose Keeper or patch it is could not be read"
  | Await_gate -> "a gate could not be decided"
  | Await_goal_links -> "the Task Goal links could not be read"
  | Keeper_retryable detail | Settled detail -> detail

(* What executing one effect came to: every refusal explicitly classifies
   whether a kept source holds its row for the next pass. *)
type delivery_outcome =
  | Delivery_delivered of { row_id : string option }
  | Delivery_already_held of { row_id : string }
  | Delivery_not_delivered of Patchbay_passage.not_delivered
  | Delivery_refused of refusal

let passage_outcome_of = function
  | Delivery_delivered { row_id } -> Patchbay_passage.Delivered { row_id }
  | Delivery_already_held { row_id } -> Patchbay_passage.Already_held { row_id }
  | Delivery_not_delivered reason -> Patchbay_passage.Not_delivered reason
  | Delivery_refused Await_members -> Patchbay_passage.Not_delivered Group_members_unread
  | Delivery_refused Await_owner -> Patchbay_passage.Not_delivered Keeper_owner_unread
  | Delivery_refused Await_gate -> Patchbay_passage.Not_delivered Gate_unread
  | Delivery_refused Await_goal_links -> Patchbay_passage.Not_delivered Goal_links_unread
  | Delivery_refused ((Keeper_retryable _ | Settled _) as refusal) ->
      Patchbay_passage.Refused { detail = refusal_detail refusal }

let settled_delivery_of_passage = function
  | Patchbay_passage.Delivered { row_id } -> Delivery_delivered { row_id }
  | Patchbay_passage.Already_held { row_id } ->
      Delivery_already_held { row_id }
  | Patchbay_passage.Not_delivered reason -> Delivery_not_delivered reason
  | Patchbay_passage.Refused { detail } -> Delivery_refused (Settled detail)

(* A webhook's body is read by the Keeper its connection belongs to, by the
   operator, and by a Keeper the delivery was routed to
   ([Lane_webhook_ingress_store.owned_body]). The third is written here,
   before the row, so no row names a body its Keeper holds no grant for. The
   grant names who the Keeper was when chosen, so a Keeper that takes the
   name later does not read with it. A Keeper whose owner is disabled gets
   the grant and the row, and reads the body once the owner is active again:
   its wait does not hold up the rows behind this one. An event that is not
   a webhook delivery needs none. *)
let give_webhook_body ~config ~keeper_name
    (envelope : Patchbay_signal.trigger_envelope) : (unit, refusal) result =
  match Lane_webhook_ingress_store.source_event_ids envelope with
  | [] -> Ok ()
  | (_ : string) :: (_ : string list) -> (
      match Lane_webhook_binding.keeper_recipient_at_selection keeper_name with
      | `Principal principal -> (
          try
            Lane_webhook_ingress_store.grant_keeper ~config ~keeper:keeper_name
              ~principal_at_selection:principal envelope
            |> Result.map_error (fun detail -> Keeper_retryable detail)
          with
          | Eio.Cancel.Cancelled _ as exn -> raise exn
          | exn -> Error (Keeper_retryable (Printexc.to_string exn)))
      | `Unregistered ->
          Error
            (Settled
               "the Keeper is not registered, so nothing names who would read \
                the body")
      | `Uncertain ->
          Error (Keeper_retryable "who the Keeper is could not be read"))

(* A row of a Keeper's queue has the ID of a webhook and one sentence. The turn
   that takes the row reads the webhook by that ID, and the row leaves the
   queue when the turn ends. A radio panel takes its webhook without a row and
   reads it until the panel is settled. *)
let unread_webhooks ~base_path () =
  let open Result.Syntax in
  let module Queue = Keeper_event_queue_persistence in
  let unreadable name detail =
    Log.Keeper.warn ~keeper_name:name
      "webhooks given to this Keeper stay in the inbox, its queue could not be read: %s" detail;
    name
  in
  let found = Queue.discover_keeper_names_with_durable_state ~base_path in
  let* unlisted =
    List.fold_left
      (fun names (issue : Queue.durable_discovery_issue) ->
        let* names = names in
        match issue with
        | Discovery_unavailable { directory_entry = None; detail } ->
            Error ("the Keepers' queues could not be listed: " ^ detail)
        | Discovery_unavailable { directory_entry = Some name; detail }
        | Invalid_keeper_directory { directory_entry = name; detail } ->
            Ok (unreadable name detail :: names))
      (Ok []) found.issues
  in
  let* panels =
    Eio_guard.run_in_systhread ~label:"webhooks-of-open-panels" (fun () ->
        Keeper_fork_workspace.open_panels ~base_path)
    |> Result.map_error (fun detail -> "the radio panels could not be read: " ^ detail)
  in
  let webhook (row : Keeper_event_queue_state.pending_selection) =
    match Keeper_event_queue.patchbay_event row.source with
    | Some { pe_event_id; _ } when Lane_webhook_ingress_store.is_event_id pe_event_id ->
        Some pe_event_id
    | Some _ | None -> None
  in
  let of_queue (unread : Lane_webhook_ingress_store.unread) name
      (queue : Queue.selections_with_errors) =
    match queue.read_errors with
    | [] -> { unread with events = List.filter_map webhook queue.pending @ unread.events }
    | { message; _ } :: _ -> { unread with keepers = unreadable name message :: unread.keepers }
  in
  Ok
    (List.fold_left2 of_queue
       { Lane_webhook_ingress_store.events = panels; keepers = unlisted }
       found.keeper_names
       (Queue.load_selections_for_keepers ~base_path found.keeper_names))

let deliver_to_keeper_classified ~(config : Workspace.config) ~now ?happened_at
    ?outcome ~keeper_name ~wake ~cable_id ~operator_authority
    ?(record = fun (_ : Patchbay_passage.outcome) -> ())
    (envelope : Patchbay_signal.trigger_envelope) : delivery_outcome =
  let base_path = config.base_path in
  let not_before = Option.value happened_at ~default:now in
  let event_id = envelope.event_id in
  let answered outcome =
    record (passage_outcome_of outcome);
    outcome
  in
  let refused refusal =
    Log.Keeper.warn
      "patchbay_runtime: keeper queue refused the event keeper=%s cable=%s \
       event=%s: %s"
      keeper_name cable_id event_id (refusal_detail refusal);
    answered (Delivery_refused refusal)
  in
  match keeper_declaration ~config keeper_name with
  | Declaration.Retry detail -> refused (Keeper_retryable detail)
  | Declaration.Absent ->
      Log.Keeper.warn
        "patchbay_runtime: event not delivered, no keeper has the name \
         keeper=%s cable=%s event=%s"
        keeper_name cable_id event_id;
      answered (Delivery_not_delivered Patchbay_passage.Keeper_absent)
  | Declaration.Enqueue warning ->
    Option.iter
      (fun detail ->
        Log.Keeper.warn
          "patchbay_runtime: keeper declaration not read, the row is queued \
           keeper=%s cable=%s event=%s: %s"
          keeper_name cable_id event_id detail)
      warning;
    match give_webhook_body ~config ~keeper_name envelope with
    | Error refusal ->
        Log.Keeper.warn
          "patchbay_runtime: event not delivered, the webhook's body was not \
           given to the keeper keeper=%s cable=%s event=%s: %s"
          keeper_name cable_id event_id (refusal_detail refusal);
        answered (Delivery_refused refusal)
    | Ok () -> (
        let stimulus =
          keeper_event_stimulus ~now ~wake ~operator_authority ~outcome
            envelope
        in
        let module Intake = Keeper_registry_event_queue in
        let answer =
          try
            (* Preserve carry and tick timing. Only a direct authenticated
               webhook with an immediate wake can ask for a panel fork. *)
            let claim =
              match wake, Lane_webhook_ingress_store.source_event_ids envelope with
              | (Patchbay_first_class.Wake_now | Wake_steer), [event] ->
                Keeper_fork_workspace.offer_panel ~base_path ~keeper:keeper_name ~event
              | (Wake_now | Wake_steer | Wake_at_tick | Wake_carry), _ ->
                (fun () -> Ok None)
            in
            Intake.enqueue_or_claim_once_durable_result
              ~not_before ~base_path keeper_name ~claim stimulus
          with
          | Eio.Cancel.Cancelled _ as exn -> raise exn
          | exn ->
              Intake.Ordinary (Stimulus_storage_error (Printexc.to_string exn))
        in
        match answer with
        | Claimed runner ->
            Keeper_fork_runner.signal runner;
            answered (Delivery_delivered { row_id = Some stimulus.post_id })
        | Ordinary Stimulus_enqueued ->
            Log.Keeper.debug
              "patchbay_runtime: event queued keeper=%s cable=%s event=%s wake=%s"
              keeper_name cable_id event_id
              (Patchbay_first_class.wake_mode_to_string wake);
            (* The row is in the queue, so the answer is recorded before the wake,
               which a cancellation of the routing can still stop. *)
            let delivered =
              answered (Delivery_delivered { row_id = Some stimulus.post_id })
            in
            (try
               hint_keeper_wake ~base_path ~now ~keeper_name ~event_id
                 (keeper_wake_policy wake)
             with
            | Eio.Cancel.Cancelled _ as exn -> raise exn
            | exn ->
                Log.Keeper.warn
                  "patchbay_runtime: wake hint failed after the row was queued \
                   keeper=%s cable=%s event=%s: %s"
                  keeper_name cable_id event_id (Printexc.to_string exn));
            delivered
        | Ordinary Stimulus_already_present ->
            (* The Keeper's queue, a fork, or an earlier turn took the event. The
               row there keeps the wake it came with. *)
            Log.Keeper.debug
              "patchbay_runtime: event already delivered keeper=%s cable=%s \
               event=%s"
              keeper_name cable_id event_id;
            answered (Delivery_already_held { row_id = stimulus.post_id })
        | Ordinary (Stimulus_shutdown_reserved operation_id) ->
            refused
              (Settled
                 (Keeper_registry_event_queue.shutdown_reserved_detail
                    operation_id))
        | Ordinary (Stimulus_storage_error detail) ->
            refused (Keeper_retryable detail))

let deliver_to_keeper ~config ~now ?happened_at ?outcome ~keeper_name ~wake
    ~cable_id ~operator_authority ?record envelope : Patchbay_passage.outcome =
  deliver_to_keeper_classified ~config ~now ?happened_at ?outcome ~keeper_name
    ~wake ~cable_id ~operator_authority ?record envelope
  |> passage_outcome_of

(* Runs [f] where a cancellation of the calling fiber does not stop it. *)
let uncancelled f =
  match Fs_compat.execution_context () with
  | Fs_compat.Eio_fiber -> Eio.Cancel.protect f
  | Fs_compat.Non_eio -> f ()

(* One line of the passage record. The delivery it describes has already
   happened or been withheld, so the line is written even while the routing
   is being cancelled, and a line that cannot be written is logged and
   changes nothing else. *)
let resolve_origin_turn_ref ?origin_turn_ref
    ~(envelope : Patchbay_signal.trigger_envelope) () =
  match origin_turn_ref with
  | Some _ as explicit -> explicit
  | None ->
      (match (envelope.actor, Dispatch_caller.current_keeper ()) with
       | Some actor, Some keeper when String.equal actor keeper ->
           Dispatch_caller.current_turn_ref ()
       | Some _, Some _ | Some _, None | None, Some _ | None, None -> None)

let record_passage ~(config : Workspace.config) ~now ~patch_id ~cable_id ~ends
    ~(envelope : Patchbay_signal.trigger_envelope) ~receiver ?origin_turn_ref
    outcome =
  let origin_turn_ref = resolve_origin_turn_ref ?origin_turn_ref ~envelope () in
  match
    uncancelled (fun () ->
        Patchbay_passage_store.append ~masc_root:(Workspace.masc_dir config)
          {
            Patchbay_passage.at = now;
            patch_id;
            cable_id;
            ends;
            envelope;
            receiver;
            outcome;
            origin_turn_ref;
          })
  with
  | Ok () -> ()
  | Error detail ->
      Log.Keeper.warn
        "patchbay_runtime: passage line not written patch=%s cable=%s \
         event=%s: %s"
        patch_id cable_id envelope.event_id detail

(* The cables that merged into one wake carried the same event to the same
   Keeper, so each gets the line of the one delivery. *)
let record_wake ~config ~now ~keeper_name ~wake ~patch_id ~cable_id ~ends
    ~also_via ~envelope ?origin_turn_ref outcome =
  let receiver = Patchbay_passage.Keeper { name = keeper_name; wake } in
  record_passage ~config ~now ~patch_id ~cable_id ~ends ~envelope ~receiver
    ?origin_turn_ref outcome;
  List.iter
    (fun (via : Patchbay_engine.cable_ref) ->
      record_passage ~config ~now ~patch_id:via.ref_patch_id
        ~cable_id:via.ref_cable_id ~ends:via.ref_ends ~envelope ~receiver
        ?origin_turn_ref outcome)
    also_via
