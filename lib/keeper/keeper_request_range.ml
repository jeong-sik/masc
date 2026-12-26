type t =
  { openings : Runtime_model_input_tail_window.openings
  ; front : Keeper_carried_front.seed option
  ; accepted : Keeper_carried_front.seed option
  ; opens_turn : bool
  ; finished_turn : Keeper_model_input_ledger.finished_turn
  ; input_limit : Llm_provider.Input_budget.t option
  ; past_max_context : Keeper_carried_range.past_max_context option
  ; held_window : Keeper_carried_range.held_window option
  }

type reader =
  { ctx : Keeper_attempt_context.try_provider_ctx
  ; state : Keeper_attempt_state.attempt_state
  ; first_binding_limit : Llm_provider.Input_budget.t option Lazy.t
  ; finished_turn : Keeper_model_input_ledger.finished_turn
  ; mutable stored : Keeper_carried_front.seed_read option
        (* The attempt reads the turn records at most once. A later request
           only adds to the history, so the atoms the read named stay where
           they were, and [Keeper_carried_front.for_history] checks them again
           for each request. *)
  }

let reader
      (ctx : Keeper_attempt_context.try_provider_ctx)
      ~state
      ~provider_config
      ~finished_turn_results
      ~markers_base_path
  =
  { ctx
  ; state
  ; first_binding_limit =
      lazy (Keeper_turn_input_limit.input_limit_of_provider_config provider_config)
  ; finished_turn =
      Keeper_carried_range.finished_turn_for_ledger
        ~finished_turn_results
        ~base_path:markers_base_path
        ~turn_boundary:ctx.turn_boundary
  ; stored = None
  }
;;

let stored_seed reader ~openings =
  let read =
    match reader.stored with
    | Some read -> read
    | None ->
      let read =
        Keeper_turn_front.stored
          reader.ctx.turn.front
          ~runtime_id:reader.ctx.runtime.id
          ~openings
      in
      reader.stored <- Some read;
      read
  in
  read.seed
;;

let warn_unread_records reader =
  Option.iter
    (Keeper_carried_front.warn_seed_read_failures
       ~keeper_name:reader.ctx.turn.keeper_name
       ~runtime_id:reader.ctx.runtime.id)
    reader.stored
;;

let ledger_in_history (ctx : Keeper_attempt_context.try_provider_ctx) ~openings =
  Keeper_model_input_ledger.Table.lookup_in_history
    ~keeper_name:ctx.turn.keeper_name
    ~runtime_id:ctx.runtime.id
    ~session_id:(Keeper_attempt_context.ledger_session ctx)
    ~openings
;;

(* The table names places by message number, so it is read once there is a
   history to read it against: at the attempt's first request. *)
let read_table (ctx : Keeper_attempt_context.try_provider_ctx) ~openings =
  match ledger_in_history ctx ~openings with
  | Keeper_model_input_ledger.Table.Holds ledger -> Some ledger
  | Keeper_model_input_ledger.Table.Absent -> None
  | Keeper_model_input_ledger.Table.Dropped_stale ->
    Log.Keeper.info
      ~keeper_name:ctx.turn.keeper_name
      "model input ledger dropped runtime=%s: the history this request composes from does \
       not hold the positions the table recorded"
      ctx.runtime.id;
    None
;;

(* The working ledger answers only while the history still opens its front and
   its newest atom with the messages it recorded. Kept past that, its front
   would be dropped for every request while its blocks went on answering size
   refusals, and a refusal would resend the whole history without end. The
   table is asked again: another response may have replaced the entry this
   candidate started from. *)
let drop_stale_ledger
      (ctx : Keeper_attempt_context.try_provider_ctx)
      ~(state : Keeper_attempt_state.attempt_state)
      ~openings
      ~digest_at
  =
  match !(state.ledger) with
  | Some stale when not (Keeper_model_input_ledger.holds ~digest_at stale) ->
    let text ledger = Yojson.Safe.to_string (Keeper_model_input_ledger.to_json ledger) in
    (match ledger_in_history ctx ~openings with
     | Keeper_model_input_ledger.Table.Holds observed ->
       state.ledger := Some observed;
       Log.Keeper.info
         ~keeper_name:ctx.turn.keeper_name
         "model input working ledger replaced runtime=%s: the history this request composes \
          from does not hold the working ledger; the observed table entry does working=%s \
          observed=%s"
         ctx.runtime.id
         (text stale)
         (text observed)
     | Keeper_model_input_ledger.Table.Dropped_stale
     | Keeper_model_input_ledger.Table.Absent ->
       state.ledger := None;
       Log.Keeper.info
         ~keeper_name:ctx.turn.keeper_name
         "model input working ledger dropped runtime=%s: the history this request composes \
          from does not open the ledger's front or newest atom with the message it recorded \
          ledger=%s"
         ctx.runtime.id
         (text stale))
  | Some _ | None -> ()
;;

(* The front a size refusal moved this turn to, while the history opens it. *)
let refusal_front (ctx : Keeper_attempt_context.try_provider_ctx) ~digest_at =
  Option.bind (Keeper_turn_front.moved ctx.turn.front) (fun moved ->
    match Keeper_carried_front.for_history ~digest_at moved with
    | Ok moved -> Some moved
    | Error reason ->
      Log.Keeper.warn
        ~keeper_name:ctx.turn.keeper_name
        "model input refusal front dropped runtime=%s reason=%s front=%s"
        ctx.runtime.id
        (Keeper_carried_front.dropped_front_to_string reason)
        (Yojson.Safe.to_string (Keeper_carried_front.seed_to_json moved));
      None)
;;

(* RFC keeper-context-window-in-tokens §10.3, §10.4, §13.4: the later of the
   front a refusal moved and the ledger's own; with no ledger, the refusal's
   front, else the one the newest turn record joined to a response. *)
let carried_front reader ~openings ~digest_at : Keeper_carried_front.seed option =
  let moved = refusal_front reader.ctx ~digest_at in
  match !(reader.state.ledger) with
  | None ->
    (match moved with
     | Some _ -> moved
     | None -> stored_seed reader ~openings)
  | Some ledger ->
    (match moved, Keeper_carried_front.of_ledger ledger with
     | Some refused, Some carried when refused.first_atom > carried.first_atom -> moved
     | Some _, None -> moved
     | (Some _ | None), carried -> carried)
;;

(* RFC librarian-lifecycle §4.10, rules 1 and 2: where the turn moved to, else
   the newest turn record joined to a response. The ledger is not asked, since
   only this process has it: a restart and the lane's next candidate have to
   choose the same place. *)
let accepted_front reader ~openings =
  match Keeper_turn_front.moved reader.ctx.turn.front with
  | Some _ as moved -> moved
  | None -> stored_seed reader ~openings
;;

let read reader messages =
  let ctx = reader.ctx
  and state = reader.state in
  let working_ledger = !(state.ledger) in
  let openings, turn_context =
    Keeper_message_measurement.offload_model_input_cpu (fun () ->
      let openings =
        Runtime_model_input_tail_window.openings_from
          ~first_message:(Keeper_turn_history.front_first_message ctx.turn.history_front)
          messages
      in
      (* Only for the digests of the two messages it reads, which [openings]
         keeps: this request and its answer check the ledger against them on
         the turn's own fiber. *)
      Option.iter
        (fun ledger ->
           ignore
             (Keeper_model_input_ledger.holds
                ~digest_at:(Runtime_model_input_tail_window.opening_digest openings)
                ledger
              : bool))
        working_ledger;
      openings, List.exists Runtime_model_input_tail_window.is_extra_context messages)
  in
  let digest_at = Runtime_model_input_tail_window.opening_digest openings in
  let continuity = Keeper_turn_continuity.input_continuity ctx.request_input in
  if !(state.ledger_unread)
  then (
    state.ledger_unread := false;
    state.ledger := read_table ctx ~openings);
  let front, accepted =
    match continuity with
    | Some (Keeper_turn_continuity.Covered _) -> None, accepted_front reader ~openings
    | None | Some Keeper_turn_continuity.No_read_end ->
      drop_stale_ledger ctx ~state ~openings ~digest_at;
      carried_front reader ~openings ~digest_at, None
  in
  let ledger = !(state.ledger) in
  let opens_turn =
    Keeper_carried_range.opens_turn_for_request
      ~continues:ctx.continues
      ~first_composition_in_attempt:(Option.is_none !(state.last_request))
      ~turn_context
      ~turn_boundary:(Keeper_carried_range.turn_boundary_for_ledger ctx.turn_boundary)
      ledger
  in
  Keeper_turn_input_limit.watch_composed
    state.rollover
    ~opens_turn
    ~on_ledger:(Option.is_some ledger);
  let finished_turn = reader.finished_turn in
  let input_limit =
    Keeper_attempt_context.active_input_limit_of_ctx ~fallback:reader.first_binding_limit ctx
  in
  { openings
  ; front
  ; accepted
  ; opens_turn
  ; finished_turn
  ; input_limit
  ; past_max_context =
      (if opens_turn
       then
         Keeper_carried_range.past_max_context
           ~input_limit
           ~finished_turn
           ~continuity
           ~history_digest_at:digest_at
           ~turn_boundary:ctx.turn_boundary
           ledger
       else None)
  ; held_window =
      Keeper_carried_range.held_window
        ~opens_turn
        ~input_limit
        ~finished_turn
        ~history_digest_at:digest_at
        ledger
  }
;;
