let is_size_refusal = Keeper_context_overflow.is_size_refusal

(* The refusals the turn boundary resend answers (RFC librarian-lifecycle
   §4.10, rule 1). A typed size refusal, and also a refusal whose reason
   agent core does not model: every live size refusal measured so far
   arrives that way -- a 400 whose only size signal is its sentence, with
   no typed code (RFC librarian-lifecycle §4.10 lists the measured wires) --
   and reading the sentence
   would be a string classifier. [is_size_refusal] names only the two typed
   size refusals (#38286); this check keeps the third.
   - A refusal that was not about size draws the same refusal from the
     boundary. The held front is then given back ([turn_boundary_resend_sequence]),
     so a later candidate that the declared-lane walk asks opens on the
     original range and no accepted start at the boundary is recorded.
   - A refusal that was about size leaves a gap the Librarian still reads.
     Once it reaches the accepted start the request starts at its point
     again (rule 5), so no context is lost for good.
   - The cost: one more request for each 400 or 422 whose reason is
     unknown, and for each status no classifier arm names.
   Enumerated so a new variant forces a decision here. *)
let boundary_resend_on = function
  | Agent_core.Error.Api (ContextOverflow _)
  | Agent_core.Error.Api
      (InvalidRequest
         { reason =
             ( Request_body_refused_by_provider _
             | Unknown_invalid_request
             | Unclassified_status _ )
         ; _
         }) ->
    true
  | Agent_core.Error.Api
      ( InvalidRequest
          { reason = (Json_parse_error | Attempt_rejected | Refusal_body_not_received); _ }
      | InputCapacity _
      | RateLimited _
      | Overloaded _
      | ServerError _
      | AuthError _
      | AuthorizationError _
      | PaymentRequired _
      | NotFound _
      | NetworkError _ | Connect_failed _
      | Timeout _ )
  | Agent_core.Error.Provider _
  | Agent_core.Error.Agent _
  | Agent_core.Error.Config _
  | Agent_core.Error.Mcp _
  | Agent_core.Error.Serialization _
  | Agent_core.Error.Io _
  | Agent_core.Error.Orchestration _
  | Agent_core.Error.Media _
  | Agent_core.Error.Internal _
  | Agent_core.Error.Internal_carried _ -> false
;;

(* A memory answer that changes nothing: the answer when the caller has no
   memory to defer, and the in-run candidates' answer, since a request after
   the checkpoint stage runs no hook that draws memory again. *)
let memory_unchanged : Keeper_memory_delivery_reprojection.t =
  fun ~refusal:_ -> Ok Keeper_memory_delivery_reprojection.Unchanged
;;

(* The three history rungs of a size refusal, each as the step that reads the
   refusal and moves what the next composition of this candidate carries.
   The ladder sends the attempt again after a step moves something
   ([turn_boundary_resend_sequence], [current_turn_demotion_sequence],
   [this_turn_start_resend_sequence]). A request after the run's checkpoint
   stage composes again in the same run instead ([in_run_narrower]). Both
   call these steps over the same [history_rungs], so a rung answers a
   refusal the same way on either path.
   [authorized] is the ladder's same-run authority, asked where the ladder
   always asked it. *)

(* What a step that moves the turn's front did. [before] is the front held
   until then, which the ladder gives back when the attempt it sends again
   fails for a reason not about size ([resend_holding]). *)
type front_move =
  | Front_held of { before : Keeper_carried_front.seed option }
  | Front_kept

type demotion_move =
  | Results_demoted
  | Nothing_to_demote

(* Rule 1 of RFC librarian-lifecycle §4.10. *)
let turn_boundary_step
      ~(authorized : unit -> bool)
      ~(refused_range : unit -> (Keeper_carried_front.origin * int) option)
      ~(turn_start_front : unit -> Keeper_carried_front.seed option)
      ~(held_front : unit -> Keeper_carried_front.seed option)
      ~(hold_front : Keeper_carried_front.seed -> unit)
      ~(on_turn_start : Agent_core.Error.t -> Keeper_carried_front.seed -> unit)
      error
  =
  match refused_range () with
  | Some
      ( (Keeper_carried_front.Carried _ | Keeper_carried_front.Covered _)
      , refused_first_atom )
    when boundary_resend_on error && authorized () ->
    (match turn_start_front () with
     | Some (front : Keeper_carried_front.seed) when front.first_atom > refused_first_atom ->
       let before = held_front () in
       hold_front front;
       on_turn_start error front;
       Front_held { before }
     | Some (_ : Keeper_carried_front.seed) | None -> Front_kept)
  | Some
      ( ( Keeper_carried_front.Carried _
        | Keeper_carried_front.Covered _
        | Keeper_carried_front.Turn_start _
        | Keeper_carried_front.Turn_start_unknown _ )
      , _ )
  | None -> Front_kept
;;

(* #28845. *)
let current_turn_demotion_step
      ~(authorized : unit -> bool)
      ~(demotable : unit -> int option)
      ~(demote : Agent_core.Error.t -> refused_atom_count:int -> unit)
      error
  =
  if is_size_refusal error && authorized ()
  then (
    match demotable () with
    | Some refused_atom_count ->
      demote error ~refused_atom_count;
      Results_demoted
    | None -> Nothing_to_demote)
  else Nothing_to_demote
;;

(* Rule 8 of RFC librarian-lifecycle §4.10. *)
let this_turn_start_step
      ~(authorized : unit -> bool)
      ~(refused_first_atom : unit -> int option)
      ~(this_turn_front : unit -> Keeper_carried_front.seed option)
      ~(held_front : unit -> Keeper_carried_front.seed option)
      ~(hold_front : Keeper_carried_front.seed -> unit)
      ~(on_this_turn_start : Agent_core.Error.t -> Keeper_carried_front.seed -> unit)
      error
  =
  if not (is_size_refusal error && authorized ())
  then Front_kept
  else (
    match refused_first_atom (), this_turn_front () with
    | Some refused, Some (front : Keeper_carried_front.seed) when front.first_atom > refused ->
      let before = held_front () in
      hold_front front;
      on_this_turn_start error front;
      Front_held { before }
    | Some (_ : int), (Some (_ : Keeper_carried_front.seed) | None) | None, (Some _ | None) ->
      Front_kept)
;;

(* What the steps read and move on one candidate's state: the range the last
   composition carried, the fronts a refusal can move to, and the demotion a
   composition offers. *)
type history_rungs =
  { refused_range : unit -> (Keeper_carried_front.origin * int) option
  ; turn_start_front : unit -> Keeper_carried_front.seed option
  ; on_turn_start : Agent_core.Error.t -> Keeper_carried_front.seed -> unit
  ; demotable : unit -> int option
  ; demote : Agent_core.Error.t -> refused_atom_count:int -> unit
  ; refused_first_atom : unit -> int option
  ; this_turn_front : unit -> Keeper_carried_front.seed option
  ; on_this_turn_start : Agent_core.Error.t -> Keeper_carried_front.seed -> unit
  }

let history_rungs (ctx : Keeper_attempt_context.try_provider_ctx) ~(state : Keeper_attempt_state.attempt_state) ~(continuity : Keeper_turn_continuity.continuity) =
  (* A refused range gives way to the turn start, from the read end or from a
     seed. Without a read end, an unknown boundary puts the front on the
     newest atom alone for the rest of the turn. *)
  let on_boundary_front =
    match continuity with
    | Keeper_turn_continuity.Covered _ -> fun (_ : Keeper_carried_front.seed) -> ()
    | Keeper_turn_continuity.No_read_end ->
      fun (_ : Keeper_carried_front.seed) ->
        (match ctx.Keeper_attempt_context.turn_boundary with
         | Keeper_carried_front.Turn_boundary_unknown { reason } ->
           Keeper_carried_front.warn_range_opens_on_newest_atom
             ~keeper_name:ctx.Keeper_attempt_context.keeper_name ~reason
         | Keeper_carried_front.Turn_boundary _ -> ())
  in
  (* The summary of what a moved front leaves out rides on the request sent
     instead and commits only when that request's answer keeps the front
     ([settle_refusal_anchor]). *)
  let prepare_left_out (front : Keeper_carried_front.seed) =
    Option.iter
      (fun msgs ->
         let trigger =
           Keeper_compaction.Provider_context_overflow
             { provider_limit_tokens = !(state.Keeper_attempt_state.last_input_limit) }
         in
         Keeper_refusal_compaction.prepare_refusal_anchor
           ?max_anchor_bytes:(Keeper_refusal_compaction.refusal_anchor_budget ~trigger state)
           ~base_path:ctx.Keeper_attempt_context.base_path
           ~keeper_name:ctx.Keeper_attempt_context.keeper_name
           ~history_front:ctx.Keeper_attempt_context.history_front
           ~trigger
           ~pending:state.Keeper_attempt_state.pending_anchor
           ~eviction:{ Keeper_compaction_atom.prefix = front.first_atom; later = [] }
           msgs)
      !(state.Keeper_attempt_state.last_history_messages)
  in
  { refused_range =
      (fun () ->
        Option.map
          (fun (sent : Keeper_carried_range.sent_request) ->
             sent.Keeper_carried_range.origin, sent.Keeper_carried_range.request.Keeper_model_input_ledger.first_atom)
          !(state.Keeper_attempt_state.last_request))
  ; turn_start_front =
      (fun () ->
        Option.bind !(state.Keeper_attempt_state.last_request) (fun (sent : Keeper_carried_range.sent_request) ->
          let atom_count = sent.Keeper_carried_range.request.Keeper_model_input_ledger.atom_count in
          let first_atom =
            match ctx.Keeper_attempt_context.turn_boundary with
            | Keeper_carried_front.Turn_boundary { end_atom } ->
              Keeper_carried_front.clamp ~atom_count end_atom
            | Keeper_carried_front.Turn_boundary_unknown _ ->
              Keeper_carried_front.newest_atom ~atom_count
          in
          Option.map
            (fun front_digest ->
               { Keeper_carried_front.first_atom
               ; front = Model_input_front.At_atom front_digest
               ; source = Keeper_carried_front.Turn_start_after_refusal
               })
            (Runtime_model_input_tail_window.opening_digest sent.Keeper_carried_range.openings first_atom)))
  ; on_turn_start =
      (fun error front ->
        on_boundary_front front;
        prepare_left_out front;
        Log.Keeper.info
          ~keeper_name:ctx.Keeper_attempt_context.keeper_name
          "model input carried range refused runtime=%s: the turn's front moves to \
           the turn boundary and the same candidate is asked again front=%s error=%s"
          ctx.Keeper_attempt_context.runtime_id
          (Yojson.Safe.to_string (Keeper_carried_front.seed_to_json front))
          (Agent_core.Error.to_string error))
  ; demotable =
      (fun () -> Option.bind !(state.Keeper_attempt_state.current_turn_demotion) (fun demotion -> demotion ()))
  ; demote =
      (fun error ~refused_atom_count ->
        let step = Keeper_carried_range.Current_turn_demoted { refused_atom_count } in
        state.Keeper_attempt_state.current_turn_results := step;
        let decision =
          [ "kind", `String "demoted_current_turn"
          ; "refused_atom_count", `Int refused_atom_count
          ]
        in
        Keeper_attempt_context.emit_carried_range_retry_manifest ctx ~retry:1 decision;
        Log.Keeper.info
          ~keeper_name:ctx.Keeper_attempt_context.keeper_name
          "model input current turn demoted runtime=%s: the refused request's tool \
           results leave as markers and the same candidate is asked once more %s error=%s"
          ctx.Keeper_attempt_context.runtime_id
          (Yojson.Safe.to_string (`Assoc decision))
          (Agent_core.Error.to_string error))
  ; refused_first_atom =
      (fun () ->
        Option.map
          (fun (sent : Keeper_carried_range.sent_request) -> sent.Keeper_carried_range.request.Keeper_model_input_ledger.first_atom)
          !(state.Keeper_attempt_state.last_request))
  ; this_turn_front =
      (fun () ->
        Option.bind !(state.Keeper_attempt_state.last_request) (fun (sent : Keeper_carried_range.sent_request) ->
          Option.bind ctx.Keeper_attempt_context.this_turn_start (fun start_atom ->
            let first_atom =
              Keeper_carried_front.clamp
                ~atom_count:sent.Keeper_carried_range.request.Keeper_model_input_ledger.atom_count start_atom
            in
            Option.map
              (fun front_digest ->
                 { Keeper_carried_front.first_atom
                 ; front = Model_input_front.At_atom front_digest
                 ; source = Keeper_carried_front.This_turn_start_after_refusal
                 })
              (Runtime_model_input_tail_window.opening_digest sent.Keeper_carried_range.openings first_atom))))
  ; on_this_turn_start =
      (fun error front ->
        prepare_left_out front;
        Log.Keeper.info
          ~keeper_name:ctx.Keeper_attempt_context.keeper_name
          "model input carried range refused runtime=%s: the turn's front moves to \
           where this turn began and the same candidate is asked again front=%s error=%s"
          ctx.Keeper_attempt_context.runtime_id
          (Yojson.Safe.to_string (Keeper_carried_front.seed_to_json front))
          (Agent_core.Error.to_string error))
  }
;;

(* The next candidates of a request after the run's checkpoint stage, the ladder's
   rungs in its order without memory: the carrier, the turn boundary, the
   demotion and where this turn began. Agent Core asks each only after the
   one before it was refused for size before it was sent, so each composes
   over what the rungs before it moved. A step that moves nothing gives no
   candidate. A carrier that cannot switch gives none and closes the rest,
   as the ladder's [on_projection_failure] closes its rungs, so the turn
   ends with the refusal. *)
let in_run_narrower
      ~carrier
      ~boundary
      ~demotion
      ~this_turn
      ~current_turn_tools_blob
      ~current_turn_tools_preview
      ~drop_current_turn_rounds
      ~compose
  =
  let closed = ref false in
  let composed () = Result.map Option.some (compose ()) in
  let holding step refusal =
    match step refusal with
    | Front_held _ -> composed ()
    | Front_kept -> Ok None
  in
  List.map
    (fun candidate refusal -> if !closed then Ok None else candidate refusal)
    ([ (fun refusal ->
         match carrier refusal with
         | Ok Keeper_memory_delivery_reprojection.Reprojected -> composed ()
         | Ok Keeper_memory_delivery_reprojection.Unchanged -> Ok None
         | Error (_ : string) ->
           closed := true;
           Ok None)
     ; holding boundary
     ; (fun refusal ->
         match demotion refusal with
         | Results_demoted -> composed ()
         | Nothing_to_demote -> Ok None)
     ; holding this_turn
     ; current_turn_tools_blob
     ; current_turn_tools_preview
     ]
     @ drop_current_turn_rounds)
;;

(* The front a refusal moved stays when the request sent instead was
   accepted or refused for a typed size, and goes back for any other
   refusal. *)
let held_front_answer = function
  | Ok _ -> Keeper_refusal_compaction.Front_stays
  | Error refusal -> if is_size_refusal refusal then Keeper_refusal_compaction.Front_stays else Keeper_refusal_compaction.Front_given_back
;;

(* The ladder's resend after a step held a front: a failure of it that is
   not about size gives the front back, and [settle_anchor] hears the same
   answer, so the summary prepared for the resend commits only with a front
   that stays. *)
let resend_holding ~restore_front ~settle_anchor ~before attempt =
  let result = attempt () in
  let answer = held_front_answer result in
  (match answer with
   | Keeper_refusal_compaction.Front_given_back -> restore_front before
   | Keeper_refusal_compaction.Front_stays -> ());
  settle_anchor answer;
  result
;;

(* The end of a run whose in-run step moved something for a narrower
   request no AfterTurn accepted (RFC
   a-refused-request-commits-no-summary-until-its-resend-is-accepted, R5).
   The run's result answers that request as the ladder's resend answers its
   own ([resend_holding]): a refusal not about size gives back the front the
   first step of that request held and drops the prepared summary; any
   other ending keeps both. *)
let settle_in_run_answer (ctx : Keeper_attempt_context.try_provider_ctx) ~(state : Keeper_attempt_state.attempt_state) result =
  match !(state.Keeper_attempt_state.in_run_answer) with
  | None -> ()
  | Some moved ->
    state.Keeper_attempt_state.in_run_answer := None;
    let answer = held_front_answer result in
    (match answer, moved with
     | Keeper_refusal_compaction.Front_given_back, Keeper_attempt_state.In_run_front_held { before } -> ctx.Keeper_attempt_context.restore_carried_front before
     | Keeper_refusal_compaction.Front_given_back, Keeper_attempt_state.In_run_rounds_dropped
     | Keeper_refusal_compaction.Front_stays, (Keeper_attempt_state.In_run_front_held _ | Keeper_attempt_state.In_run_rounds_dropped) -> ());
    Keeper_refusal_compaction.settle_refusal_anchor ~history_front:ctx.Keeper_attempt_context.history_front ~keeper_name:ctx.Keeper_attempt_context.keeper_name
      ~committed:state.Keeper_attempt_state.compaction_anchor ~pending:state.Keeper_attempt_state.pending_anchor answer
;;

(* The lane's answer to a size refusal of a range that opened before this
   turn's boundary (RFC keeper-context-window-in-tokens §13.4; RFC
   librarian-lifecycle §4.10, rule 1). When the provider refuses such a range
   -- one a seed opened, or one opened at a Librarian point or at the accepted
   start past it -- with a refusal [boundary_resend_on] names, and the turn
   boundary lies after that range's
   first atom, the boundary is held as the turn's front and the same
   candidate is asked once more. The front belongs to the turn (§10.4): a
   later candidate or lane opens there instead of on the refused range. An
   accepted request is what the turn record keeps, so the next turn starts
   from that boundary until the range grows back through responses or, with
   a Librarian point, the Librarian reads past it. A refused boundary
   request, a refusal of a range that opened at or after the boundary, and
   every other error end the sequence with the error in hand. The range is
   never halved on this path.

   The front stays held only when the boundary request is accepted or is
   refused for a typed size ([is_size_refusal]). A boundary request refused
   for any other reason says the boundary did not answer the refusal, so
   the front held before it comes back: without that, the later candidate
   the walk asks opens at the boundary, its success records that boundary as
   the accepted start, and every later turn starts there -- context cut for
   a refusal that was never about size. *)
let turn_boundary_resend_sequence
      ~same_run_retry_authorized
      ~refused_range
      ~turn_start_front
      ~held_front
      ~restore_front
      ~settle_anchor
      ~hold_front
      ~on_turn_start
      ~(attempt : unit -> ('ok, Agent_core.Error.t) result)
      ()
  : ('ok, Agent_core.Error.t) result
  =
  match attempt () with
  | Ok _ as ok -> ok
  | Error error as failed ->
    (match
       turn_boundary_step ~authorized:same_run_retry_authorized ~refused_range
         ~turn_start_front ~held_front ~hold_front ~on_turn_start error
     with
     | Front_held { before } -> resend_holding ~restore_front ~settle_anchor ~before attempt
     | Front_kept -> failed)
;;

(* #28845's step, an answer to a size refusal on every continuity (RFC
   keeper-context-window-in-tokens §10.4, §13.9), before rule 8
   ([this_turn_start_resend_sequence]). When [first] -- the
   lane's own answer, which on a turn with an absorbed point is one attempt --
   ends with a refusal [is_size_refusal] names, [same_run_retry_authorized]
   holds, and [demotable] names the refused request's atom count because
   demoting the tool results and bound arguments in those atoms would carry
   fewer bytes, [demote] makes the compositions demote them and [resend] runs once on the
   same candidate; its result is returned as it is. The range is not
   narrowed. Nothing to demote, or any other failure, returns the failure at
   once, to rule 8. *)
let current_turn_demotion_sequence
      ~same_run_retry_authorized
      ~demotable
      ~demote
      ~(first : unit -> ('ok, Agent_core.Error.t) result)
      ~(resend : unit -> ('ok, Agent_core.Error.t) result)
      ()
  : ('ok, Agent_core.Error.t) result
  =
  match first () with
  | Ok _ as ok -> ok
  | Error error as failed ->
    (match
       current_turn_demotion_step ~authorized:same_run_retry_authorized ~demotable ~demote
         error
     with
     | Results_demoted -> resend ()
     | Nothing_to_demote -> failed)
;;

(* Rule 8 of RFC librarian-lifecycle §4.10: the last rung, after
   [current_turn_demotion_sequence]. The messages between the turn boundary
   and this turn's start were closed between two turns (a [Closed] line's
   [unattributed]): rule 1 keeps them and rule 6 turns their results into
   markers. When [first] ends with a refusal [is_size_refusal] names,
   [same_run_retry_authorized] holds, and [this_turn_front] names where this
   turn began strictly after [refused_first_atom], that front is given to
   [hold_front], [on_this_turn_start] is told, and [attempt] runs once more
   with whatever demotion [first] chose. A refusal of that resend for a
   reason [is_size_refusal] does not name gives back the front [held_front]
   reported before, as rule 1 does. Any other failure returns at once. The
   atoms between the boundary and this turn's start stay in the checkpoint. *)
let this_turn_start_resend_sequence
      ~same_run_retry_authorized
      ~refused_first_atom
      ~this_turn_front
      ~held_front
      ~restore_front
      ~settle_anchor
      ~hold_front
      ~on_this_turn_start
      ~(first : unit -> ('ok, Agent_core.Error.t) result)
      ~(attempt : unit -> ('ok, Agent_core.Error.t) result)
      ()
  : ('ok, Agent_core.Error.t) result
  =
  match first () with
  | Ok _ as ok -> ok
  | Error error as failed ->
    (match
       this_turn_start_step ~authorized:same_run_retry_authorized ~refused_first_atom
         ~this_turn_front ~held_front ~hold_front ~on_this_turn_start error
     with
     | Front_held { before } -> resend_holding ~restore_front ~settle_anchor ~before attempt
     | Front_kept -> failed)
;;

let native_retry_allowed (ctx : Keeper_attempt_context.try_provider_ctx) =
  match ctx.Keeper_attempt_context.native_binding with
  | None -> true
  | Some binding ->
    Keeper_direct_native_continuation.binding_effect_observation ~binding
    |> Keeper_provider_attempt_effect.allows_same_turn_retry
;;

let memory_capacity_retry_sequence ~same_run_retry_authorized
    ~on_memory_capacity_refusal ~on_projection_failure ~attempt () =
  let rec go () = match attempt () with
    | Ok _ as result -> result
    | Error error as failed ->
      if not (is_size_refusal error && same_run_retry_authorized ()) then failed
      else match on_memory_capacity_refusal ~refusal:error with
        | Error _ -> on_projection_failure (); failed
        | Ok Keeper_memory_delivery_reprojection.Unchanged -> failed
        | Ok Reprojected -> go () in
  go ()
;;
