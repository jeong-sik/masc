module Tail = Runtime_model_input_tail_window

let is_from_history message = not (Tail.is_synthetic_preamble message)

(* The bytes of the messages a request is given anew each time: its pinned
   context and the preamble before its atoms. Kept apart, so that the
   difference between two requests is the atoms appended between them. *)
let tail_bytes ~measure_message_bytes sent =
  let history, preamble = List.partition is_from_history sent in
  let labelled, _ = Tail.annotate history in
  let bytes_of sum message = sum + measure_message_bytes message in
  let pinned =
    List.fold_left
      (fun sum (message, label) ->
         match label with
         | Tail.Pinned -> bytes_of sum message
         | Tail.Atom _ -> sum)
      0
      labelled
  in
  List.fold_left bytes_of pinned preamble
;;

(* Both places are looked up in the history the range was composed from.
   - (Some, Some): the request carried [first_atom] to the newest atom.
   - (None, None): the history has no atom.
   - (None, Some _): a working state covers every atom, so only pinned context
     went out.
   - (Some _, None): cannot occur; a front below the atom count has an end at
     or past it.
   Without a place the next request checks nothing against this one. *)
let ends ~digest_at ~first_atom ~atom_count =
  match digest_at first_atom, digest_at (atom_count - 1) with
  | Some front_digest, Some end_digest ->
    Keeper_model_input_ledger.Carried_atoms { front_digest; end_digest }
  | None, (Some _ | None) | Some _, None -> Keeper_model_input_ledger.No_atom_carried
;;

(* A narrower request that stands in for an opening request nobody answered
   opens the turn in its place. *)
let opens_turn ~(range : Keeper_request_range.t) ~turn_context = function
  | Keeper_turn_input_limit.Opening_composed
      { answer = Keeper_turn_input_limit.Opening_not_answered; _ } ->
    range.opens_turn || turn_context
  | Keeper_turn_input_limit.Opening_not_composed
  | Keeper_turn_input_limit.Opening_composed
      { answer = Keeper_turn_input_limit.Opening_answered _; _ } -> range.opens_turn
;;

let of_request
      (ctx : Keeper_attempt_context.try_provider_ctx)
      ~prefix_digest
      ~measure_message_bytes
      ~(range : Keeper_request_range.t)
      ~(view : Keeper_request_view.request_view)
      ~opening
      ~sent
  : Keeper_carried_range.sent_request
  =
  let atom_count = view.composed.history_atom_count in
  let first_atom, ends, turn_context, tail_bytes =
    Keeper_message_measurement.offload_model_input_cpu (fun () ->
      let from_history = List.filter is_from_history view.carried in
      let _, carried_atoms = Tail.annotate from_history in
      let first_atom =
        if carried_atoms = 0 then atom_count else view.composed.projection.dropped_atoms
      in
      ( first_atom
      , ends ~digest_at:(Tail.opening_digest range.openings) ~first_atom ~atom_count
      , List.exists Tail.is_extra_context from_history
      , tail_bytes ~measure_message_bytes sent ))
  in
  { request =
      { prefix_digest
      ; first_atom
      ; atom_count
      ; ends
      ; tail_bytes
      ; turn_context
      ; turn_boundary = Keeper_carried_range.turn_boundary_for_ledger ctx.turn_boundary
      ; finished_turn = range.finished_turn
      ; demote_before = view.composed.demote_before
      ; working_state = view.composed.working_state
      }
  ; openings = range.openings
  ; origin = view.composed.origin
  ; opens_turn = opens_turn ~range ~turn_context opening
  }
;;
