(* The range of the turn's list a fresh session sent, as the host composed
   it. Kept until the prompt answers so the agent's count is written against
   that very range. A handoff list's range is none of the history's. *)
type sent_start =
  { openings : Runtime_model_input_tail_window.openings
  ; place : Keeper_request_start.place
  }

let ledger_request ~system_prompt ~tools { openings; place } =
  let atom_count = Runtime_model_input_tail_window.openings_atom_count openings in
  (* The host reports where the request starts as a message number
     ({!Runtime_model_input_tail_window.sends_from}) taken on these openings,
     so it falls on the list; the range's first atom is the one that message
     or the next unpinned one opens or joins. *)
  let first_atom =
    match
      Runtime_model_input_tail_window.atom_at_or_after
        openings
        ~message:place.Keeper_request_start.message
    with
    | Runtime_model_input_tail_window.Position atom -> atom
    | Runtime_model_input_tail_window.Before_list -> 0
    | Runtime_model_input_tail_window.Past_list -> atom_count
  in
  let digest_at = Runtime_model_input_tail_window.opening_digest openings in
  let ends =
    match digest_at first_atom, digest_at (atom_count - 1) with
    | Some front_digest, Some end_digest when first_atom < atom_count ->
      Keeper_model_input_ledger.Carried_atoms { front_digest; end_digest }
    | (Some _ | None), (Some _ | None) -> Keeper_model_input_ledger.No_atom_carried
  in
  { Keeper_model_input_ledger.prefix_digest =
      Keeper_model_input_ledger.prefix_digest ~system_prompt ~tools
  ; first_atom
  ; atom_count
  ; ends
  ; tail_bytes = 0
  ; turn_context = true
  ; turn_boundary = None
  ; finished_turn = Keeper_model_input_ledger.Carried_whole
  ; demote_before = 0
  ; working_state = None
  }
;;

let observe_count ~keeper_name ~runtime_id ~session_id ~system_prompt ~tools ~used_tokens sent =
  let observation =
    Keeper_model_input_ledger.Table.observe
      ~keeper_name
      ~runtime_id
      ~session_id
      ~openings:sent.openings
      ~request:(ledger_request ~system_prompt ~tools sent)
      ~usage:
        (Keeper_model_input_ledger.usage_of_counts
           ~input_tokens:used_tokens
           ~cache_read_input_tokens:None)
  in
  Log.Keeper.debug
    ~keeper_name
    "ACP model input ledger runtime=%s %s"
    runtime_id
    (Yojson.Safe.to_string (Keeper_model_input_ledger.observation_to_json observation))
;;

(* The size signal on this lane (RFC keeper-context-window-in-tokens): the
   ledger holds the agent's own count for the last start range this runtime
   sent. When that count passed the declared limit, the next start opens
   where {!Keeper_carried_range.past_max_context} moves it, ahead
   of the stored seed, as the Agent Core lanes do. *)
let seed_past_max_context
      ~keeper_name
      ~runtime_id
      ~session_id
      ~input_limit
      ~librarian_front
      ~turn_start
      ~openings
      carried_front_seed
  =
  let digest_at = Runtime_model_input_tail_window.opening_digest openings in
  let ledger =
    match
      Keeper_model_input_ledger.Table.lookup_in_history
        ~keeper_name
        ~runtime_id
        ~session_id
        ~openings
    with
    | Keeper_model_input_ledger.Table.Holds ledger -> Some ledger
    | Keeper_model_input_ledger.Table.Dropped_stale | Keeper_model_input_ledger.Table.Absent ->
      None
  in
  match
    Keeper_carried_range.past_max_context
      ~input_limit:(Some input_limit)
      ~finished_turn:Keeper_model_input_ledger.Carried_whole
      ~continuity:librarian_front
      ~history_digest_at:digest_at
      ~turn_boundary:turn_start
      ledger
  with
  | None -> carried_front_seed
  | Some { Keeper_carried_range.moved_to; window_first_atom; peak_tokens; _ } ->
    Log.Keeper.info
      ~keeper_name
      "ACP start range passed max context runtime=%s peak_tokens=%d limit_tokens=%d \
       window_first_atom=%d moved_to_atom=%d"
      runtime_id
      peak_tokens
      (Llm_provider.Input_budget.to_int input_limit)
      window_first_atom
      moved_to.Keeper_carried_front.first_atom;
    Some
      (fun ~runtime_id ~openings ->
        let read =
          match carried_front_seed with
          | Some read -> read ~runtime_id ~openings
          | None -> Keeper_carried_front.no_seed_read
        in
        match read.Keeper_carried_front.seed with
        | Some seed
          when seed.Keeper_carried_front.first_atom
               >= moved_to.Keeper_carried_front.first_atom -> read
        | Some _ | None -> { read with Keeper_carried_front.seed = Some moved_to })
;;
