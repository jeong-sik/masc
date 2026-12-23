module Session_store = Keeper_official_client_session_store
module Window = Runtime_model_input_tail_window

type t =
  { client : string
  ; base_path : string
  ; keeper_name : string
  ; history_front : Keeper_turn_history.front
  ; mutable anchor : Keeper_compaction.compaction_anchor option
  ; mutable commits_eviction : bool
  ; mutable anchor_only : bool
  ; mutable committed_atoms : int option
    (* The prefix this run last committed, in its own list's atoms. *)
  ; mutable trigger : Keeper_compaction.compaction_trigger
  }

let latest ~client ~base_path ~keeper_name =
  if String_util.is_blank base_path
  then None
  else (
    let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
    match Keeper_compaction.latest_anchor ~keepers_dir ~keeper_id:keeper_name with
    | Ok anchor -> anchor
    | Error error ->
      Log.Keeper.warn
        ~keeper_name
        "%s compaction anchor load failed: %s"
        client
        (Keeper_compaction.store_error_to_string error);
      None)
;;

let start ~client ~base_path ~keeper_name ~history_front =
  { client
  ; base_path
  ; keeper_name
  ; history_front
  ; anchor = latest ~client ~base_path ~keeper_name
  ; commits_eviction = false
  ; anchor_only = false
  ; committed_atoms = None
  ; trigger = Keeper_compaction.Provider_context_overflow { provider_limit_tokens = None }
  }
;;

let supersede t ~runtime_id rejection =
  match rejection with
  | Session_store.Superseding_bootstrap_floor_exceeded ->
    t.commits_eviction <- true;
    if not t.anchor_only
    then (
      t.anchor_only <- true;
      Log.Keeper.info
        ~keeper_name:t.keeper_name
        "%s superseding Input_rejected(Bootstrap_floor_exceeded) with minimal anchor-only \
         fresh start runtime=%s"
        t.client
        runtime_id);
    true
  | Session_store.Superseding_effect_fenced ->
    t.commits_eviction <- true;
    Log.Keeper.info
      ~keeper_name:t.keeper_name
      "%s superseding Input_rejected(Effect_fenced) on next turn into fresh session \
       runtime=%s"
      t.client
      runtime_id;
    t.anchor_only
  | Session_store.Not_superseding_input_rejection -> t.anchor_only
;;

let shrink t ~unbounded_capacity_bytes ~previous_capacity_bytes ~capacity_bytes =
  t.commits_eviction <- true;
  t.trigger
  <- (if capacity_bytes < unbounded_capacity_bytes / 2
      then (
        let observed_bytes =
          if previous_capacity_bytes = unbounded_capacity_bytes
          then min max_int (capacity_bytes * 2)
          else previous_capacity_bytes
        in
        Keeper_compaction.Explicit_hard_limit { capacity_bytes; observed_bytes })
      else Keeper_compaction.Provider_context_overflow { provider_limit_tokens = None })
;;

(* [messages] is the offered list, [prefix] its atoms the request left out.
   A tail's list commits over the whole history: its messages before the base
   are read first and the prefix moves to the whole list's atoms
   ({!Keeper_turn_history.whole_for_eviction}), so a tail with no atom of its
   own left out still archives the atoms before its base. *)
let commit t ~prefix messages =
  let { client; base_path; keeper_name; history_front; trigger; _ } = t in
  if String_util.is_blank base_path
     || (prefix <= 0 && Keeper_turn_history.front_first_message history_front = 0)
  then None
  else (
    match
      Keeper_turn_history.whole_for_eviction
        history_front
        messages
        { Keeper_compaction_atom.prefix; later = [] }
    with
    | Error reason ->
      Log.Keeper.warn ~keeper_name "%s anchored compaction skipped: %s" client reason;
      latest ~client ~base_path ~keeper_name
    | Ok (messages, eviction) ->
      let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
      (match
         Keeper_compaction.compact_evicted_messages
           ~keepers_dir
           ~keeper_id:keeper_name
           ~trigger
           ~frame:Keeper_compaction_atom.Message_history
           ~messages
           ~eviction
           ()
       with
       | Ok (Some anchor) ->
         Log.Keeper.info
           ~keeper_name
           "%s anchored compaction committed epoch=%d covers=%s"
           client
           anchor.epoch_id
           (Keeper_compaction_atom.coverage_to_string anchor.coverage);
         Some anchor
       | Ok None -> latest ~client ~base_path ~keeper_name
       | Error error ->
         Log.Keeper.warn
           ~keeper_name
           "%s anchored compaction commit failed: %s"
           client
           (Keeper_compaction.store_error_to_string error);
         latest ~client ~base_path ~keeper_name))
;;

(* Asked only when the request leaves something out, so a run that committed
   nothing yet commits even a tail's zero of its own atoms. *)
let anchor_over_evicted t ~dropped_atoms offered =
  let leaves_out_more =
    match t.committed_atoms with
    | None -> true
    | Some committed -> dropped_atoms > committed
  in
  if t.commits_eviction && leaves_out_more
  then
    Option.iter
      (fun anchor ->
         t.committed_atoms <- Some dropped_atoms;
         t.anchor <- Some anchor)
      (commit t ~prefix:dropped_atoms offered);
  t.anchor
;;

let attach t ~anchor_only ~offered ~windowed =
  if List.exists Window.is_working_state windowed
     || List.exists Window.is_compaction_anchor windowed
  then windowed
  else (
    let offered_messages, dropped_atoms =
      Keeper_compaction.prefix_eviction_of_window ~offered ~windowed
    in
    (* A tail (a first message past 0) leaves out its messages before the
       base too, as the whole history would when the window opens past them. *)
    let leaves_out =
      dropped_atoms > 0 || Keeper_turn_history.front_first_message t.history_front > 0
    in
    let anchor =
      if leaves_out
      then anchor_over_evicted t ~dropped_atoms offered_messages
      else if anchor_only
      then t.anchor
      else None
    in
    match anchor with
    | Some anchor -> Keeper_compaction.anchor_to_message anchor :: windowed
    | None -> windowed)
;;

let pinned_messages messages =
  let labelled, _ = Window.annotate messages in
  List.filter_map
    (fun (message, label) ->
       match label with
       | Window.Pinned -> Some message
       | Window.Atom _ -> None)
    labelled
;;
