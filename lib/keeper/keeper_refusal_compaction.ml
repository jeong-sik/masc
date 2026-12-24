(* Conservative bytes-per-token factor translating a provider's declared token
   input budget into {!Keeper_compaction.Explicit_hard_limit}'s byte contract
   so anchor budgets are never undersized by mixing token and byte units.
   Owner lives in [Keeper_compaction]; this module aliases the conversion
   so the two token→byte conversions cannot drift. The raw factor alias
   is intentionally not kept here: it was unused and broke the build under
   warnings-as-errors; the factor is owned in [Keeper_compaction] only. *)
let compaction_bytes_of_tokens = Keeper_compaction.compaction_bytes_of_tokens
;;

(* A producer names its eviction over [messages], the list from the
   history's front on, and commits over the whole history's list: atoms are
   named by their turn and their place in it, counted from the whole
   history's front, so a tail would name them differently (RFC
   keeper-checkpoint-cost-follows-what-a-turn-touches, S3d6). A history read
   whole commits over [messages] itself. When the messages before a tail
   cannot be read, or moved, nothing is committed and the reason is logged:
   the evicted atoms stay unarchived, as after a failed commit. *)
let whole_for_eviction ~keeper_name ~history_front ~eviction messages =
  match Keeper_turn_history.whole_for_eviction history_front messages eviction with
  | Ok whole -> Some whole
  | Error reason ->
    Log.Keeper.warn ~keeper_name "anchored compaction skipped: %s" reason;
    None
;;

let commit_compaction
      ?max_anchor_bytes
      ~base_path
      ~keeper_name
      ~history_front
      ~trigger
      ~(state : Keeper_attempt_state.attempt_state)
      ~(eviction : Keeper_compaction_atom.eviction)
      messages
  =
  match Keeper_attempt_state.keepers_dir_for_base_path base_path with
  | None -> false
  | Some keepers_dir ->
    (match whole_for_eviction ~keeper_name ~history_front ~eviction messages with
     | None -> false
     | Some (messages, eviction) ->
       (match
          Keeper_compaction.compact_evicted_messages
            ?max_anchor_bytes
            ~keepers_dir
            ~keeper_id:keeper_name
            ~trigger
            ~frame:Keeper_compaction_atom.Message_history
            ~messages
            ~eviction
            ()
        with
        | Ok (Some anchor) ->
          state.Keeper_attempt_state.compaction_anchor := Some anchor;
          Log.Keeper.info ~keeper_name
            "anchored compaction committed epoch=%d covers=%s"
            anchor.epoch_id
            (Keeper_compaction_atom.coverage_to_string anchor.coverage);
          true
        | Ok None -> false
        | Error err ->
          Log.Keeper.warn ~keeper_name "anchored compaction commit failed: %s"
            (Keeper_compaction.store_error_to_string err);
          false))
;;

let commit_compaction_for_evicted
      ?max_anchor_bytes ~base_path ~keeper_name ~history_front ~trigger ~first_atom ~state
      messages =
  commit_compaction
    ?max_anchor_bytes
    ~base_path
    ~keeper_name
    ~history_front
    ~trigger
    ~state
    ~eviction:{ Keeper_compaction_atom.prefix = first_atom; later = [] }
    messages
;;

(* A refusal step's summary of what its move leaves out, folded for the
   request it sends instead and kept in [pending] without writing the store
   (RFC a-refused-request-commits-no-summary-until-its-resend-is-accepted,
   R1 and R2). A refusal whose reason is unknown may not be about size, so
   only the answer to that request says whether the summary commits
   ([settle_refusal_anchor]). A later step of the same request moves further
   over the same store, so its summary replaces the one before. *)
let prepare_refusal_anchor
      ?max_anchor_bytes ~base_path ~keeper_name ~history_front ~trigger ~pending ~eviction
      messages =
  match Keeper_attempt_state.keepers_dir_for_base_path base_path with
  | None -> ()
  | Some keepers_dir ->
    (match whole_for_eviction ~keeper_name ~history_front ~eviction messages with
     | None -> ()
     | Some (messages, eviction) ->
       (match
          Keeper_compaction.prepare_evicted_anchor
            ?max_anchor_bytes
            ~keepers_dir
            ~keeper_id:keeper_name
            ~trigger
            ~frame:Keeper_compaction_atom.Message_history
            ~messages
            ~eviction
            ()
        with
        | Ok (Some prepared) ->
          pending := Some prepared;
          let anchor = Keeper_compaction.prepared_anchor prepared in
          Log.Keeper.info ~keeper_name
            "anchored compaction prepared epoch=%d covers=%s: it commits when the \
             request sent instead is accepted or refused for size"
            anchor.epoch_id
            (Keeper_compaction_atom.coverage_to_string anchor.coverage)
        | Ok None -> ()
        | Error err ->
          Log.Keeper.warn ~keeper_name "anchored compaction prepare failed: %s"
            (Keeper_compaction.store_error_to_string err)))
;;

(* What the answer to a request sent instead of a refused one says about the
   front the refusal moved (RFC librarian-lifecycle §4.10, rules 1 and 8). *)
type held_front_answer =
  | Front_stays
  | Front_given_back

(* R3 and R4: only a retained front may commit the prepared summary. A
   rollback (#57364) or a changed checkpoint prefix leaves the epoch in
   place. After a failed commit the next request carries [committed] (D3). *)
let settle_refusal_anchor ~history_front ~keeper_name ~committed ~pending answer =
  match !pending with
  | None -> ()
  | Some prepared ->
    pending := None;
    (match answer with
     | Front_stays ->
       (* The resend may have waited while another writer replaced the
          checkpoint. Recheck the prefix used to prepare the anchor.
          A whole history reads nothing and an append keeps the prefix. *)
       (match Keeper_turn_history.whole history_front [] with
        | Error error ->
          Log.Keeper.warn ~keeper_name "anchored compaction skipped at settlement: %s"
            (Keeper_checkpoint_store.before_base_error_to_string error)
        | Ok _ ->
          match Keeper_compaction.commit_prepared_anchor prepared with
          | Ok (Some (anchor : Keeper_compaction.compaction_anchor)) ->
            committed := Some anchor;
            Log.Keeper.info ~keeper_name
              "anchored compaction committed epoch=%d covers=%s"
              anchor.epoch_id
              (Keeper_compaction_atom.coverage_to_string anchor.coverage)
          | Ok None -> ()
          | Error err ->
            Log.Keeper.warn ~keeper_name "anchored compaction commit failed: %s"
              (Keeper_compaction.store_error_to_string err))
     | Front_given_back ->
       Log.Keeper.info ~keeper_name
         "anchored compaction prepared epoch=%d dropped: the request sent instead \
          was refused for a reason not about size"
         (Keeper_compaction.prepared_anchor prepared).epoch_id)
;;

(* An anchor folded while answering a size refusal rides ahead of the
   shorter range and is part of the request that has to fit. The provider
   just refused a request of [last_composed_bytes], so that size bounds the
   window it accepts; the anchor's budget is the one for the smaller of that
   and the window the trigger declares. Without it the rung that drops a
   turn carried the dropped turn's text back in through the anchor, and the
   shorter request was refused again (#57397). *)
let refusal_anchor_budget ~trigger (state : Keeper_attempt_state.attempt_state) =
  Option.map
    (fun refused_bytes ->
       Int.min
         (Keeper_compaction.effective_anchor_budget trigger)
         (Keeper_compaction.anchor_budget_for_window
            ~capacity_bytes:refused_bytes
            ~reserved_bytes:0))
    !(state.Keeper_attempt_state.last_composed_bytes)
;;
