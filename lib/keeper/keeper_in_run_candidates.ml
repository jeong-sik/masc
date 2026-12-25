module Ladder = Keeper_size_refusal_ladder
module Range = Keeper_carried_range
module Message_indices = Set.Make (Int)

(* A request after the run's checkpoint stage, and how to compose it again once
   a step moved something in the candidate's state. *)
type sent =
  { ctx : Keeper_attempt_context.try_provider_ctx
  ; state : Keeper_attempt_state.attempt_state
  ; rungs : Ladder.history_rungs
  ; messages : Agent_core.Types.message list
  ; compose : unit -> (Llm_provider.Types.message list, Agent_core.Error.t) result
  }

let compose_again sent = Result.map Option.some (sent.compose ())

(* An in-run candidate does not send the attempt again, so the ladder's
   same-run authority does not gate its steps. *)
let authorized () = true

(* {1 The ladder's rungs, answered inside the run} *)

let carrier_moves_to_address { ctx; state; _ } refusal =
  let reduction =
    Keeper_client_tool_outbox.run_carrier_reprojection
      state.retained_results
      ~then_:Ladder.memory_unchanged
      ~refusal
  in
  Result.iter_error
    (Log.Keeper.warn
       ~keeper_name:ctx.turn.keeper_name
       "model input retained results stay inline runtime=%s: %s"
       ctx.runtime.id)
    reduction;
  reduction
;;

(* A front a step held waits for the answer to the narrower request composed
   here ([Ladder.settle_in_run_answer]). *)
let after_front_move sent = function
  | Ladder.Front_kept -> Ok None
  | Ladder.Front_held { before } ->
    Keeper_attempt_state.note_in_run_answer sent.state (In_run_front_held { before });
    compose_again sent
;;

let from_turn_boundary ({ ctx; rungs; _ } as sent) refusal =
  let front = ctx.turn.front in
  Ladder.turn_boundary_step
    ~authorized
    ~refused_range:rungs.refused_range
    ~turn_start_front:rungs.turn_start_front
    ~held_front:(fun () -> Keeper_turn_front.moved front)
    ~hold_front:(Keeper_turn_front.move_to front)
    ~on_turn_start:rungs.on_turn_start
    refusal
  |> after_front_move sent
;;

let with_results_as_markers ({ rungs; _ } as sent) refusal =
  match
    Ladder.current_turn_demotion_step
      ~authorized
      ~demotable:rungs.demotable
      ~demote:rungs.demote
      refusal
  with
  | Ladder.Results_demoted -> compose_again sent
  | Ladder.Nothing_to_demote -> Ok None
;;

let from_this_turn ({ ctx; rungs; _ } as sent) refusal =
  let front = ctx.turn.front in
  Ladder.this_turn_start_step
    ~authorized
    ~refused_first_atom:rungs.refused_first_atom
    ~this_turn_front:rungs.this_turn_front
    ~held_front:(fun () -> Keeper_turn_front.moved front)
    ~hold_front:(Keeper_turn_front.move_to front)
    ~on_this_turn_start:rungs.on_this_turn_start
    refusal
  |> after_front_move sent
;;

(* {1 The current turn's own tool rounds}

   Past every rung of the ladder the request holds little but this turn. Its
   closed tool rounds then leave as markers, then as short previews, then not
   at all, oldest first. *)

type closed_rounds =
  | As_markers
  | As_previews

let demotion_of closed_rounds ~atom_count : Range.in_turn_overflow_demotion =
  match closed_rounds with
  | As_markers -> Demote_closed_current_turn_tools { refused_atom_count = atom_count }
  | As_previews ->
    Demote_and_preview_closed_current_turn_tools { refused_atom_count = atom_count }
;;

let demotion_name = function
  | As_markers -> "demoted"
  | As_previews -> "preview-compacted"
;;

(* Asked again only once the turn has grown past what an earlier refusal
   already covered, and never back from previews to markers. *)
let covers_more closed_rounds ~atom_count (current : Range.in_turn_overflow_demotion) =
  match closed_rounds, current with
  | (As_markers | As_previews), No_in_turn_demotion -> true
  | As_markers, Demote_closed_current_turn_tools { refused_atom_count }
  | As_previews, Demote_and_preview_closed_current_turn_tools { refused_atom_count } ->
    atom_count > refused_atom_count
  | As_previews, Demote_closed_current_turn_tools _ -> true
  | As_markers, Demote_and_preview_closed_current_turn_tools _ -> false
;;

(* A marker names a stored body, so it is worth sending only to a run that can
   read the body back. *)
let can_send closed_rounds (ctx : Keeper_attempt_context.try_provider_ctx) =
  match closed_rounds with
  | As_previews -> true
  | As_markers ->
    (not (String.equal ctx.turn.base_path ""))
    && Result.is_ok (Keeper_recovery_transmission.require_reader ctx.tools)
;;

let with_closed_rounds closed_rounds ({ ctx; state; messages; _ } as sent) refusal =
  let atom_count = snd (Runtime_model_input_tail_window.annotate messages) in
  let previous = !(state.in_turn_demotion) in
  if
    not
      (Ladder.is_size_refusal refusal
       && atom_count > 0
       && covers_more closed_rounds ~atom_count previous
       && can_send closed_rounds ctx)
  then Ok None
  else (
    let bytes_before = !(state.last_composed_bytes) in
    state.in_turn_demotion := demotion_of closed_rounds ~atom_count;
    let composed = sent.compose () in
    match composed, bytes_before, !(state.last_composed_bytes) with
    | Ok request, Some before, Some after when after < before ->
      Log.Keeper.info
        ~keeper_name:ctx.turn.keeper_name
        "model input closed current-turn tool bodies %s after overflow runtime=%s \
         refused_atom_count=%d before_bytes=%d after_bytes=%d error=%s"
        (demotion_name closed_rounds)
        ctx.runtime.id
        atom_count
        before
        after
        (Agent_core.Error.to_string refusal);
      Ok (Some request)
    | (Ok _ | Error _), (Some _ | None), (Some _ | None) ->
      state.in_turn_demotion := previous;
      Result.map (fun _ -> None) composed)
;;

let drop_rounds ({ ctx; state; messages; _ } as sent) refusal ~first_atom oldest =
  let dropped = Message_indices.add_seq (List.to_seq oldest) !(state.dropped_current_turn_atoms) in
  state.dropped_current_turn_atoms := dropped;
  Keeper_refusal_compaction.prepare_refusal_anchor
    ~base_path:ctx.turn.base_path
    ~keeper_name:ctx.turn.keeper_name
    ~history_front:ctx.turn.history_front
    ~trigger:
      (Keeper_compaction.Provider_context_overflow
         { provider_limit_tokens = !(state.last_input_limit) })
    ~pending:state.pending_anchor
      (* Atoms dropped before [first_atom] are part of the prefix. *)
    ~eviction:
      { Keeper_compaction_atom.prefix = first_atom
      ; later = List.filter (fun atom -> atom >= first_atom) (Message_indices.elements dropped)
      }
    messages;
  Keeper_attempt_state.note_in_run_answer state In_run_rounds_dropped;
  Log.Keeper.info
    ~keeper_name:ctx.turn.keeper_name
    "model input oldest current-turn tool rounds dropped after overflow runtime=%s \
     dropped_count=%d total_dropped_current_turn=%d error=%s"
    ctx.runtime.id
    (List.length oldest)
    (Message_indices.cardinal dropped)
    (Agent_core.Error.to_string refusal);
  compose_again sent
;;

let without_oldest_rounds ({ state; messages; _ } as sent) refusal =
  if not (Ladder.is_size_refusal refusal)
  then Ok None
  else (
    let first_atom =
      match !(state.last_request) with
      | Some { request; _ } -> request.first_atom
      | None -> 0
    in
    match
      Range.droppable_current_turn_tool_atoms
        ~first_atom
        ~already_dropped:(Message_indices.elements !(state.dropped_current_turn_atoms))
        messages
    with
    | [] -> Ok None
    | _ :: _ as oldest -> drop_rounds sent refusal ~first_atom oldest)
;;

(* Each drop takes half of what is left, so this many reach the last round. *)
let rec drops_to_reach_the_last n =
  if n <= 0 then 0 else 1 + drops_to_reach_the_last (n - max 1 (n / 2))
;;

let drops sent =
  (* Finding the oldest rounds walks the whole history. Once there is none to
     drop, the steps left over do not walk it again. *)
  let none_left = ref false in
  let drop refusal =
    if !none_left
    then Ok None
    else (
      let next = without_oldest_rounds sent refusal in
      (match next with
       | Ok None -> none_left := true
       | Ok (Some _) | Error _ -> ());
      next)
  in
  List.init (drops_to_reach_the_last (List.length sent.messages)) (fun (_ : int) -> drop)
;;

(* {1 In order}

   Agent Core asks each step only after the request before it was refused for
   its size, so each composes over what the steps before it moved. A step that
   moves nothing names no candidate. *)
let steps sent =
  (* A carrier that cannot switch ends the search, as the ladder's
     [on_projection_failure] closes its rungs: the turn ends with the
     refusal. *)
  let ended = ref false in
  let carrier_by_address refusal =
    match carrier_moves_to_address sent refusal with
    | Ok Keeper_memory_delivery_reprojection.Reprojected -> compose_again sent
    | Ok Keeper_memory_delivery_reprojection.Unchanged -> Ok None
    | Error (_ : string) ->
      ended := true;
      Ok None
  in
  [ carrier_by_address
  ; from_turn_boundary sent
  ; with_results_as_markers sent
  ; from_this_turn sent
  ; with_closed_rounds As_markers sent
  ; with_closed_rounds As_previews sent
  ]
  @ drops sent
  |> List.map (fun step refusal -> if !ended then Ok None else step refusal)
;;

let of_request
      (ctx : Keeper_attempt_context.try_provider_ctx)
      ~state
      ~rungs
      ~compose
      messages
      request
  =
  if Keeper_checkpoint_progress.same_run_retry_allowed ctx.turn.checkpoint_progress
  then Agent_core.Agent.one_request request
  else (
    let sent = { ctx; state; rungs; messages; compose = (fun () -> compose messages) } in
    { Agent_core.Agent.request; narrower = steps sent })
;;
