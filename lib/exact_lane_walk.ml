module Provider_admission = Llm_provider.Provider_admission

(* Which slots a step may call and what its visit leaves are decided in
   proofs/runtime_standing. *)
module Law = Runtime_standing_laws.Walk

type kind =
  | Http
  | Cli

type seats =
  | Seats_of of Provider_admission.seat_source
  | Refused_before_seat

type 'slot wait =
  { queues : ('slot list * Llm_provider.Slot_scheduler.wait_snapshot) list
  ; held_count : int
  ; postponed_count : int
  }

let map_wait f wait =
  { wait with queues = List.map (fun (slots, snapshot) -> List.map f slots, snapshot) wait.queues }
;;

type wait_end = Seat_granted | Wait_stopped

type ('value, 'failure, 'stop) visit_end = ('value, 'failure, 'stop) Law.visit_end =
  | Answer of 'value
  | Advance of 'failure
  | Stop of 'stop

type ('slot, 'failure) ruled_out =
  | Held of
      { slot : 'slot
      ; until : float
      }
  | Failed of
      { slot : 'slot
      ; failure : 'failure
      }

type ('slot, 'failure) passed =
  | Ruled_out of ('slot, 'failure) ruled_out
  | Seats_full of 'slot

type standing =
  | Every_slot_resting
  | Not_every_slot_resting

type ('slot, 'value, 'failure, 'stop) walk_result =
  | Answered of
      { slot : 'slot
      ; value : 'value
      ; passed : ('slot, 'failure) passed list
      }
  | Exhausted of
      { passed : ('slot, 'failure) ruled_out list
      ; standing : standing
      }
  | Stopped of
      { slot : 'slot
      ; stop : 'stop
      ; passed : ('slot, 'failure) passed list
      }

(* A slot with its place in the list given, which tells two slots apart
   whatever the lane's slot values are. *)
type 'slot placed =
  { place : int
  ; slot : 'slot
  }

let same_place a b = Int.equal a.place b.place

let[@tail_mod_cons] rec ahead_of called = function
  | [] -> []
  | placed :: more ->
    if same_place placed called then [] else placed :: ahead_of called more
;;

(* The slot this step calls, the slots ahead of it whose seats were all
   taken, and the seat it holds. *)
type 'slot choice =
  { called : 'slot placed
  ; full : 'slot placed list
  ; seat : Provider_admission.seat option
  }

let choose ~seats ~on_wait ~background_flow first rest =
  let refused called = { called; full = []; seat = None } in
  let source (placed : _ placed) =
    match seats placed.slot with
    | Seats_of source -> Ok (placed, source)
    | Refused_before_seat -> Error placed
  in
  match source first with
  | Error placed -> refused placed
  | Ok initial ->
    let rec later slots () =
      match slots with
      | [] -> Seq.Nil
      | slot :: more -> Seq.Cons (source slot, later more)
    in
    match Provider_admission.take_first_seat_until ?on_wait ?background_flow initial (later rest) with
    | Ok (called, seat) ->
      { called; full = ahead_of called (first :: rest); seat = Some seat }
    | Error placed ->
      (* A refusal takes no seat from the busy slots ahead of it, so a walk
         that stops there has passed none of them. *)
      refused placed
;;

type ('slot, 'stop) next =
  | Next_call of 'slot choice
  | Next_stop of 'stop

(* [choose] ends with a seat or a refused slot, and its wait has no limit.
   [await_stop] runs beside it for a caller whose question can end first. A
   seat that comes as the caller stops is still the walk's to give back, so
   the choice wins over the stop. A cancellation between the grant and the
   end of the race drops the choice, so its seat is given back here. *)
let choose_or_stop ~seats ~on_wait ~background_flow ~await_stop first rest =
  match await_stop with
  | None -> Next_call (choose ~seats ~on_wait ~background_flow first rest)
  | Some await_stop ->
    let granted = ref None in
    let call () =
      let choice = choose ~seats ~on_wait ~background_flow first rest in
      granted := choice.seat;
      Next_call choice
    in
    let the_call earlier later =
      match earlier, later with
      | Next_call _, (Next_call _ | Next_stop _) | Next_stop _, Next_stop _ -> earlier
      | Next_stop _, Next_call _ -> later
    in
    (match Eio.Fiber.first ~combine:the_call call (fun () -> Next_stop (await_stop ())) with
     | next -> next
     | exception raised ->
       let backtrace = Printexc.get_raw_backtrace () in
       Option.iter Provider_admission.release_seat !granted;
       Printexc.raise_with_backtrace raised backtrace)
;;

let standing ~rests passed =
  let rests_on_standing = function
    | Held { slot = _; until = _ } -> true
    | Failed { slot = _; failure } -> rests failure
  in
  if Runtime_standing_laws.Exact.all_resting rests_on_standing passed
  then Every_slot_resting
  else Not_every_slot_resting
;;

type ('value, 'failure, 'stop) admission =
  | Held_after_wait of float
  | Step_ended of ('value, 'failure, 'stop) visit_end

(* The check and the move both run under the grant. A raise in either
   returns the seat just as a raise in the visit does. *)
let visit_called ~after_grant ~visit ~on_advance ~last_failure choice =
  let next = choice.called.slot in
  let run () =
    match last_failure with
    | None -> visit next choice.seat
    | Some failed ->
      (match on_advance ~failed ~next with
       | Ok () -> visit next choice.seat
       | Error stop -> Stop stop)
  in
  match choice.seat with
  | None -> Step_ended (run ())
  | Some seat ->
    Fun.protect ~finally:(fun () -> Provider_admission.release_seat seat) (fun () ->
      match after_grant next with
      | None -> Step_ended (run ())
      | Some until -> Held_after_wait until)
;;

let walk
      ?await_stop
      ?on_wait
      ?on_wait_end
      ?background_flow
      ~now
      ~quota_scope_of
      ~candidate_backpressure_of
      ~seats
      ~visit
      ~on_failed
      ~on_advance
      ~on_pass
      ~rests
      slots
  =
  (* [passed] is kept newest first. [on_pass] hears each entry as it is
     added. *)
  let pass passed entry =
    on_pass (Ruled_out entry);
    entry :: passed
  in
  let rec step ~remaining ~last_failure ~passed =
    let { Runtime_candidate_standing.ready; resting; held } =
      Runtime_candidate_standing.split_exact
        ~now:(now ())
        ~quota_scope_of:(fun placed -> quota_scope_of placed.slot)
        ~candidate_backpressure_of:(fun placed -> candidate_backpressure_of placed.slot)
        remaining
    in
    let passed =
      List.fold_left
        (fun passed (placed, until) -> pass passed (Held { slot = placed.slot; until }))
        passed
        held
    in
    (* A resting slot is offered only when no slot that is not resting
       remains. Its account may refuse every request at once, which keeps
       its seat free, so choosing by free seat alone would call it ahead of
       a busy slot nothing rests. *)
    match Law.offer ready resting with
    | [] -> Exhausted { passed = List.rev passed; standing = standing ~rests passed }
    | (first :: rest) as offered ->
      (* Observe the walk's own decisions, without asking about each
         candidate's standing or resolving its seat again for the report. *)
      let describe report queues =
        let held_count =
          List.fold_left (fun n -> function Held _ -> n + 1 | Failed _ -> n) 0 passed
        in
        let postponed_count = List.length ready + List.length resting - List.length offered in
        report (map_wait (fun placed -> placed.slot) { queues; held_count; postponed_count })
      in
      (* The admission callback runs exactly when the offer has no free
         seat, before queuing. The grant can come much later. *)
      let waiting_since = ref None in
      let before_wait queues =
        Option.iter (fun report -> describe report queues) on_wait;
        waiting_since := Some (Monotonic_deadline.start ())
      in
      let report_end result started =
        Option.iter
          (fun report -> report result ~elapsed_ms:(Monotonic_deadline.elapsed_ms started))
          on_wait_end
      in
      (* Run the observer under the same release guard as the fresh
         standing check, including when the grant is returned unused. *)
      let after_grant slot =
        match !waiting_since with
        | None -> None
        | Some started ->
          report_end Seat_granted started;
          Runtime_candidate_standing.stated_until ~now:(now ())
            ~quota_scope_of ~candidate_backpressure_of slot
      in
      let choice, stopped =
        match choose_or_stop ~seats ~on_wait:(Some before_wait) ~background_flow ~await_stop first rest with
        | Next_call choice -> choice, None
        | Next_stop stop -> { called = first; full = []; seat = None }, Some stop
      in
      let slot = choice.called.slot in
      let as_full busy = List.map (fun placed -> Seats_full placed.slot) busy in
      let ended_past busy =
        let full = as_full busy in
        List.iter on_pass full;
        List.rev_append (List.map (fun entry -> Ruled_out entry) passed) full
      in
      let after visit_end =
        Law.after_visit same_place remaining held choice.called choice.full visit_end
      in
      let admission =
        match stopped with
        | Some stop ->
          Option.iter (report_end Wait_stopped) !waiting_since;
          Step_ended (Stop stop)
        | None ->
          (match visit_called ~after_grant ~visit ~on_advance ~last_failure choice with
           | admission -> admission
           | exception raised ->
             (* A visit that is cut ends the walk too. Nothing else tells the
                lane's run why the walk had gone past the busy slots. *)
             let backtrace = Printexc.get_raw_backtrace () in
             List.iter on_pass (as_full choice.full);
             Printexc.raise_with_backtrace raised backtrace)
      in
      match admission with
      | Held_after_wait until ->
        let passed = pass passed (Held { slot; until }) in
        let remaining =
          List.filter (fun p -> not (Law.spent same_place held choice.called p)) remaining
        in
        step ~remaining ~last_failure ~passed
      | Step_ended visit_end ->
        let decided =
          match after visit_end with
          | Law.Goes_on (failure, _ :: _) as goes_on ->
            (* The call is over and slots remain. The caller hears so here,
               because the next step may wait for a seat without a limit. *)
            (match on_failed ~failed:failure with
             | Ok () -> goes_on
             | Error stop -> after (Stop stop))
          | (Law.Goes_on (_, []) | Law.Answered _ | Law.Stopped _) as ended -> ended
        in
        (match decided with
         | Law.Answered (value, busy) -> Answered { slot; value; passed = ended_past busy }
         | Law.Stopped (stop, busy) -> Stopped { slot; stop; passed = ended_past busy }
         | Law.Goes_on (failure, remaining) ->
           let passed = pass passed (Failed { slot; failure }) in
           step ~remaining ~last_failure:(Some failure) ~passed)
  in
  step
    ~remaining:(List.mapi (fun place slot -> { place; slot }) slots)
    ~last_failure:None
    ~passed:[]
;;
