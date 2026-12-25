type t =
  { ctx : Keeper_attempt_context.try_provider_ctx
  ; state : Keeper_attempt_state.attempt_state
  ; mutable turn_start_covered : bool
        (* The second cause is looked at once per attempt. *)
  }

let create ctx ~state = { ctx; state; turn_start_covered = false }

let summarize t ~trigger ~first_atom messages =
  let turn = t.ctx.turn in
  Keeper_refusal_compaction.commit_compaction_for_evicted
    ~base_path:turn.base_path
    ~keeper_name:turn.keeper_name
    ~history_front:turn.history_front
    ~trigger
    ~first_atom
    ~state:t.state
    messages
;;

let first_atom (view : Keeper_request_view.request_view) =
  view.composed.projection.dropped_atoms
;;

let first_message t = Keeper_turn_history.front_first_message t.ctx.turn.history_front

(* The rest of the turn opens where the signal moved it: a Librarian point and
   a candidate whose ledger has not seen this request both read the front. *)
let after_signal t ~(range : Keeper_request_range.t) ~compose messages view =
  match range.past_max_context, view.Keeper_request_view.composed.moved_at_max_context with
  | None, (Some _ | None) | Some _, None -> Ok view
  | Some signal, Some moved ->
    Keeper_turn_front.move_to t.ctx.turn.front moved;
    let input_limit = Llm_provider.Input_budget.to_int signal.input_limit in
    let summarized =
      summarize
        t
        ~trigger:
          (Keeper_compaction.Explicit_hard_limit
             { capacity_bytes = Keeper_refusal_compaction.compaction_bytes_of_tokens input_limit
             ; observed_bytes =
                 Keeper_refusal_compaction.compaction_bytes_of_tokens signal.peak_tokens
             })
        ~first_atom:moved.first_atom
        messages
    in
    Log.Keeper.info
      ~keeper_name:t.ctx.turn.keeper_name
      "model input window moved past input limit runtime=%s peak_tokens=%d input_limit=%d \
       window_first_atom=%d front=%s"
      t.ctx.runtime.id
      signal.peak_tokens
      input_limit
      signal.window_first_atom
      (Yojson.Safe.to_string (Keeper_carried_front.seed_to_json moved));
    if summarized
       && Keeper_carried_range.leaves_out_past_working_state
            ~working_state:view.composed.working_state
            ~first_message:(first_message t)
            ~first_atom:(first_atom view)
    then compose ()
    else Ok view
;;

(* A cold or smaller runtime can start at the turn with nothing standing in for
   what came before. A tail of the history leaves out the messages before its
   base too, so dropping none of its atoms still leaves some out. *)
let at_turn_start t ~compose messages (view : Keeper_request_view.request_view) =
  match view.composed.origin, view.composed.working_state with
  | (Keeper_carried_front.Turn_start _ | Keeper_carried_front.Turn_start_unknown _), None
    when (not t.turn_start_covered) && (first_atom view > 0 || first_message t > 0) ->
    t.turn_start_covered <- true;
    let summarized =
      summarize
        t
        ~trigger:
          (Keeper_compaction.Provider_context_overflow
             { provider_limit_tokens = !(t.state.last_input_limit) })
        ~first_atom:(first_atom view)
        messages
    in
    if summarized then compose () else Ok view
  | ( ( Keeper_carried_front.Turn_start _
      | Keeper_carried_front.Turn_start_unknown _
      | Keeper_carried_front.Covered _
      | Keeper_carried_front.Carried _ )
    , (Some _ | None) ) -> Ok view
;;

let carry t ~range ~compose messages =
  let open Result.Syntax in
  let* view = compose () in
  let* view = after_signal t ~range ~compose messages view in
  at_turn_start t ~compose messages view
;;
