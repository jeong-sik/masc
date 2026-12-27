module Chat_operation = Keeper_chat_operation
module Actor = Keeper_owner_actor
module Handle = Keeper_owner_handle
module Runner = Keeper_operation_runner

let close_chat_claim (a : Actor.t) = Atomic.set a.chat_claim_open false

let may_claim (a : Actor.t) caller =
  let module Permit = Keeper_scheduling_laws.Permit in
  let slot =
    match Actor.turn_in_flight a with
    | None -> Permit.Free
    | Some {Keeper_turn_slot.lane = Keeper_turn_slot.Chat_operation; interrupt_token; _} ->
      Permit.during interrupt_token (Atomic.get a.chat_claim_open)
        (Option.is_some a.publishing_chat_operation)
    | Some {Keeper_turn_slot.lane = (Keeper_turn_slot.Autonomous | Keeper_turn_slot.Maintenance); _} -> Permit.Busy in
  Permit.access Keeper_interrupt_token.equal slot caller
;;

(* The Owner keeps its slot until the turn settles. The next turn starts after
   this one ends. [body] publishes its [child_cancel] first, and the child
   reports the completion it returns. *)
let start_child (a : Actor.t) ~lane body =
  let interrupt_token = Keeper_interrupt_token.fresh () in
  let observation = Keeper_turn_preview_owner.create_turn_observation () in
  Handle.publish_turn_in_flight a.owner
    (Some { Keeper_turn_slot.lane; started_at = a.now (); interrupt_token });
  Eio.Fiber.fork ~sw:a.keeper_sw (fun () ->
    Keeper_turn_preview_owner.with_owner ~interrupt_token ~observation (fun () ->
      let completion = body ~interrupt_token ~observation in
      Atomic.set a.child_cancel None;
      Handle.notify a.owner (Keeper_owner_command.Child_finished completion)))
;;

(* The chat line's runner, when that line has a turn to start. No chat
   child starts while one of these holds. The cheap checks come first and
   [||] stops at the first that holds. A free slot is the caller's check. *)
let startable_chat_runner (a : Actor.t) =
  let gates_closed runner =
    Option.is_some (Actor.shutdown_operation_id a)
    || Actor.stopping a
    || not (Actor.turn_admission_open a)
    || Option.is_some a.operation_error
    || Option.is_some a.metadata_error
    || not (runner.Runner.ready ~keeper_name:(Actor.keeper_name a))
  in
  match a.operation_runner with
  | None -> None
  | Some runner when gates_closed runner -> None
  | Some runner ->
    if
      (Actor.inventory a).Keeper_operation_inventory.has_claimable_queued
      && Option.is_none (Actor.running_operation_id a)
    then Some runner
    else None
;;

(* Only the failure returned by this child can supply a turn and effect
   evidence. An explanation of its earlier failure cannot tell Slack that
   no answer was sent when switch teardown itself failed. *)
let failed_on_exit ~returned kind detail =
  let issue, outcome_ref =
    match returned with
    | Some (Runner.Operation_failed { issue; outcome_ref; _ }) ->
      Connector_laws.teardown_issue issue, outcome_ref
    | Some (Runner.Operation_succeeded _ | Runner.Operation_handed_over _ | Runner.Operation_deferred)
    | None -> None, None
  in
  Runner.Operation_failed { kind; detail; issue; outcome_ref }
;;

(* What an exception that ended the chat child means for its operation.
   [returned] is what the runner had returned by then: [Eio.Switch.run] raises
   the stop even when its body has returned a value. *)
let ended_by_exception ~returned = function
  | Keeper_owner_signals.Stop_active_child ->
    (match returned with
     (* The turn ended before the stop reached it: its answer is
        delivered, or its continuation is committed. *)
     | Some ((Runner.Operation_succeeded _ | Runner.Operation_handed_over _ | Runner.Operation_deferred) as ended) ->
       ended, Runner.Child_returned
     | Some (Runner.Operation_failed _) | None ->
       ( failed_on_exit ~returned Chat_operation.Interrupted_by_restart
           "Keeper owner stopped the active turn"
       , Runner.Child_stopped_by_owner ))
  | exn when Keeper_registry_types.is_operator_interrupt exn ->
    (* Typed operator cancellation (#28810): the interrupt route
       fails the turn switch with this exception. The guard
       covers every delivery shape — bare, [Cancelled]-wrapped,
       and [Finally_raised]/[Multiple] combinations
       (#28868 review). None of them is an internal error. *)
    ( failed_on_exit ~returned Chat_operation.Turn_cancelled
        Keeper_registry_types.operator_interrupt_detail
    , Runner.Child_interrupted_by_operator )
  (* An operator's stop is one of the shapes above, so what is left
     came from a switch above the turn, which only the end of the
     server cancels. Nobody called the request off. *)
  | Eio.Cancel.Cancelled cause ->
    ( failed_on_exit ~returned Chat_operation.Interrupted_by_restart (Printexc.to_string cause)
    , Runner.Child_stopped_by_owner )
  | exn ->
    ( failed_on_exit ~returned Chat_operation.Turn_exception (Printexc.to_string exn)
    , Runner.Child_raised )
;;

let with_observed_turn observation execution =
  match execution with
  | Runner.Operation_failed ({ outcome_ref = None; _ } as failed) ->
    (match Keeper_turn_preview_owner.observed_turn_ref observation with
     | None -> execution
     | Some turn_ref ->
       Runner.Operation_failed
         { failed with outcome_ref = Some (Ids.Turn_ref.to_string turn_ref) })
  | Runner.Operation_failed { outcome_ref = Some _; _ }
  | Runner.Operation_deferred | Runner.Operation_succeeded _ | Runner.Operation_handed_over _ -> execution
;;

let run_chat_child (a : Actor.t) runner ~interrupt_token ~observation =
  let claim () =
    Handle.request a.owner (Keeper_owner_command.Claim_next_operation (Some interrupt_token))
  in
  (* Set by the interrupt capability below, before it fails the
     child switch, so the Owner knows an operator asked for this
     end no matter which exception or value the runner returns. *)
  let operator_interrupted = Atomic.make false in
  let returned = Atomic.make None in
  let execution, runner_ended =
    try
      Eio.Switch.run (fun child_sw ->
        Atomic.set a.chat_claim_open true;
        Atomic.set a.child_cancel
          (Some
             { Actor.stop =
                 (fun () ->
                    close_chat_claim a;
                    Eio.Switch.fail child_sw Keeper_owner_signals.Stop_active_child)
             ; interrupt =
                 (fun () ->
                    close_chat_claim a;
                    Atomic.set operator_interrupted true;
                    Eio.Switch.fail child_sw Keeper_registry_types.Operator_interrupt)
             });
        (* Only the server shutdown hook stops an Owner
           ([begin_stopping_all]), so both stop branches name the
           restart. A row whose process died without this commit
           settles as the same kind at the next boot. Both look for
           a stored answer first and succeed with it. *)
        if (Handle.projection a.owner).Keeper_owner_reducer.stopping
        then (
          close_chat_claim a;
          ( failed_on_exit ~returned:None Chat_operation.Interrupted_by_restart "Keeper owner is stopping"
          , Runner.Child_stopped_by_owner ))
        else (
          (* Keep the stop handle through switch teardown, but
             expire the claim before any release callback runs. *)
          let result = Fun.protect ~finally:(fun () -> close_chat_claim a) (fun () ->
            runner.Runner.execute ~sw:child_sw ~keeper_name:(Actor.keeper_name a) ~claim) in
          Atomic.set returned (Some result);
          result, Runner.Child_returned))
    with
    | exn -> ended_by_exception ~returned:(Atomic.get returned) exn (* cancel-guard-ok: the end is settled as a value; raising here would fail the Keeper's switch *)
  in
  Keeper_owner_command.Operation_child_finished
    { execution = with_observed_turn observation execution
    ; ended =
        (if Atomic.get operator_interrupted
         then Runner.Child_interrupted_by_operator
         else runner_ended)
    }
;;

let start_chat_child (a : Actor.t) runner =
  a.last_line <- Some Keeper_scheduling_laws.Sl_chat;
  a.contended_slot <- Keeper_scheduling_laws.Cs_lines_alternate;
  start_child a ~lane:Keeper_turn_slot.Chat_operation (run_chat_child a runner)
;;

(* Start a turn the Owner holds in its own child: an autonomous turn, or a
   maintenance run. [resolve] hears the turn's outcome when it ends. *)
let start_owned_turn (a : Actor.t) ~lane ~run ~resolve =
  start_child a ~lane (fun ~interrupt_token:_ ~observation:_ ->
    let outcome =
      try
        Ok
          (Eio.Switch.run (fun child_sw ->
             Atomic.set a.child_cancel
               (Some
                  { Actor.stop =
                      (fun () -> Eio.Switch.fail child_sw Keeper_owner_signals.Stop_active_child)
                  ; interrupt =
                      (fun () -> Eio.Switch.fail child_sw Keeper_registry_types.Operator_interrupt)
                  });
             run ()))
      with
      (* Two different cancellations land here and both
         belong in [outcome] rather than on the stack.

         An operator interrupt fails [child_sw] from
         above, so it is the child's own result;
         [Keeper_owner.run_autonomous_turn] re-raises it
         with this backtrace, in the
         fiber that asked for the turn.

         An ambient cancellation reaches this fiber
         because the switch above [keeper_sw] is the server root switch
         ([keeper_owner_registry.ml] passes [pool.sw],
         which is the switch [bin/masc_server_process.ml] fails on
         shutdown). Raising here would escape the
         [Fiber.fork] body, and eio hands that to
         [Switch.fail] -- so one cancelled turn would
         turn a clean shutdown into an error exit. It
         would also skip the [child_cancel] reset, the
         [notify] and [resolve], leaving whoever
         awaits the promise parked forever. *)
      | exn -> Error (exn, Printexc.get_raw_backtrace ()) (* cancel-guard-ok: carried out as a value and re-raised in the requesting fiber; raising here fails the root switch *)
    in
    Keeper_owner_command.Autonomous_child_finished { outcome; resolve })
;;

(* Why an autonomous turn cannot start now, in the order an offer is
   refused: a shutdown reservation, closed admission, then a stopping
   Owner. *)
let autonomous_refusal (a : Actor.t) =
  match Actor.shutdown_operation_id a with
  | Some operation_id -> Some (Ok (Keeper_turn_slot.Shutdown_requested operation_id))
  | None when not (Actor.turn_admission_open a) -> Some (Ok Keeper_turn_slot.Admission_paused)
  | None when Actor.stopping a -> Some (Error Keeper_owner_error.Owner_stopping)
  | None -> None
;;

let busy_with refusal = Result.map (fun block -> Keeper_turn_slot.Autonomous_busy block) refusal

let start_parked_autonomous (a : Actor.t) (Actor.Parked_autonomous_turn { run; resolve; _ }) =
  a.parked_autonomous <- None;
  a.last_line <- Some Keeper_scheduling_laws.Sl_autonomous;
  start_owned_turn a ~lane:Keeper_turn_slot.Autonomous ~run ~resolve
;;

let start_next_turn (a : Actor.t) =
  (* A parked turn that can no longer start hears why instead of waiting. *)
  (match a.parked_autonomous, autonomous_refusal a with
   | Some (Actor.Parked_autonomous_turn { resolve; _ }), Some refusal ->
     a.parked_autonomous <- None;
     Eio.Promise.resolve resolve (busy_with refusal)
   | Some _, None | None, (Some _ | None) -> ());
  (* A free slot goes to the line that did not take the last turn when that
     line has a turn to start, and to the other line otherwise (RFC
     a-keeper-takes-every-waiting-message-in-one-turn 4.1-3). Whose turn it
     is follows from [last_line] and the operator's choice in
     [contended_slot] alone: no clock, weight or priority enters. A
     running turn is never ended for the other line, and an autonomous
     turn that admits no row still counts as that line's turn. *)
  match Actor.turn_in_flight a with
  | Some _ -> ()
  | None ->
    (match
       Keeper_scheduling_laws.select_slot_winner
         a.contended_slot
         a.last_line
         (startable_chat_runner a)
         a.parked_autonomous
     with
     | Keeper_scheduling_laws.Ss_none -> ()
     | Keeper_scheduling_laws.Ss_chat runner -> start_chat_child a runner
     | Keeper_scheduling_laws.Ss_autonomous parked -> start_parked_autonomous a parked)
;;

let offer_autonomous (a : Actor.t) ~offer ~run ~resolve =
  match autonomous_refusal a, a.parked_autonomous with
  | Some refusal, (Some _ | None) -> Eio.Promise.resolve resolve (busy_with refusal)
  | None, Some _ ->
    (* One heartbeat lane offers for a Keeper, and it waits for its
       offer's answer before it offers again. A second offer while one
       is parked is answered busy rather than queued behind it. *)
    Eio.Promise.resolve resolve
      (busy_with (Ok (Keeper_turn_slot.Turn_busy (Actor.turn_in_flight a))))
  | None, None ->
    (* Still parked after this means another turn holds the slot; the
       request waits for its line's turn. *)
    a.parked_autonomous <- Some (Actor.Parked_autonomous_turn { offer; run; resolve });
    start_next_turn a
;;

let withdraw_autonomous (a : Actor.t) offer =
  (* The offering fiber was cancelled and no longer waits for an
     answer, so its parked turn must not start. A turn that already
     started keeps running, as any turn whose requester left does. *)
  match a.parked_autonomous with
  | Some (Actor.Parked_autonomous_turn { offer = parked_offer; _ })
    when Int.equal parked_offer offer ->
    a.parked_autonomous <- None
  | Some (Actor.Parked_autonomous_turn _) | None -> ()
;;

let run_maintenance_if_idle (a : Actor.t) ~defer_to_chat ~run ~resolve =
  let busy block = Eio.Promise.resolve resolve (busy_with (Ok block)) in
  let start () = start_owned_turn a ~lane:Keeper_turn_slot.Maintenance ~run ~resolve in
  match Actor.shutdown_operation_id a, Actor.turn_in_flight a with
  | Some operation_id, (Some _ | None) -> busy (Keeper_turn_slot.Shutdown_requested operation_id)
  | None, (Some _ | None) when Actor.stopping a ->
    Eio.Promise.resolve resolve (Error Keeper_owner_error.Owner_stopping)
  | None, (Some _ as in_flight) -> busy (Keeper_turn_slot.Turn_busy in_flight)
  | None, None when defer_to_chat ->
    ignore (Keeper_owner_store.recover a : (unit, Keeper_owner_error.error) result);
    let inventory = Actor.inventory a in
    if inventory.Keeper_operation_inventory.store_unavailable || inventory.queued_count > 0
       || Option.is_some inventory.running_operation_id
    then busy (Keeper_turn_slot.Turn_busy None)
    else start ()
  | None, None -> start ()
;;
