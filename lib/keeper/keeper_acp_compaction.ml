open Result.Syntax

let unbounded_start_capacity_bytes = max_int

(* ── Proactive compaction & shrink-retry helpers ─────────────────────────── *)

(* A compaction of the handoff list keeps at least this many of its most
   recent atoms, so it leaves a list of this many atoms or fewer whole. *)
let min_kept_atoms = 2

let without_synthetic_preamble (messages : Agent_core.Types.message list) =
  List.filter
    (fun (m : Agent_core.Types.message) ->
       not (Runtime_model_input_tail_window.is_synthetic_preamble m))
    messages
;;

(* [messages] without synthetic preambles, and how many of its atoms to evict
   from the front. The split is on [Runtime_model_input_tail_window] [Atom]
   boundaries, so pinned entries (System, compaction anchors, working state,
   outside context) are never counted or evicted and [Assistant(tool_use)] +
   [Tool(tool_result)] pairs are never split apart. *)
let split_older_for_rollover ?keep_ratio (messages : Agent_core.Types.message list) =
  let without_preamble = without_synthetic_preamble messages in
  let ratio =
    match keep_ratio with
    | Some ratio -> ratio
    | None -> Env_config_runtime.Official_clients.compaction_keep_ratio ()
  in
  let _, atom_count = Runtime_model_input_tail_window.annotate without_preamble in
  if atom_count <= min_kept_atoms
  then without_preamble, 0
  else (
    let keep_recent =
      max min_kept_atoms (int_of_float (Float.of_int atom_count *. ratio))
    in
    without_preamble, max 1 (atom_count - keep_recent))
;;

(* [messages] without synthetic preambles, and the index of its first atom
   whose turn has one of [rows]. *)
let first_atom_with_row
      ~(rows : Keeper_canonical_turn_store.canonical_turn list)
      (messages : Agent_core.Types.message list)
  =
  let without_preamble = without_synthetic_preamble messages in
  let atoms = Keeper_compaction_atom.atoms_of_messages without_preamble in
  let row_turns : (string, unit) Hashtbl.t = Hashtbl.create (List.length rows) in
  List.iter
    (fun (row : Keeper_canonical_turn_store.canonical_turn) ->
       Hashtbl.replace row_turns (Ids.Turn_id.to_string row.turn_id) ())
    rows;
  let has_row (atom : Keeper_compaction_atom.atom) =
    match atom.name with
    | Keeper_compaction_atom.In_turn { turn; ordinal = _ } ->
      Hashtbl.mem row_turns (Ids.Turn_id.to_string turn)
    | Keeper_compaction_atom.Leading _ -> false
  in
  without_preamble, Array.find_index has_row atoms, Array.length atoms
;;

(* What the fresh session after a rollover or an overflow retry starts from
   decides the list both ACP producers compact. That start sends the handoff
   list when it holds anything, else the run's message history
   ({!Start_list.load}). The history is the whole one, never a projected
   start window: a boundary covers everything before it, so the turns in
   front of the window would count as archived and the watermark would prune
   their rows. A turn may hold only the end of it, so it is read when the
   list to compact turns out to need it. *)
type next_start =
  | Handoff_list of Agent_core.Types.message list
  (* The handoff list, when a summary applies or its rows reach back to the
     history's first atom. The start holds the new summary and the rows past
     its settled turn, so the most recent atoms stay whole. *)
  | History_before_rows of
      { history : Agent_core.Types.message list
      ; before_rows : int
      }
  (* No summary applies yet, the first [before_rows] atoms of [history]
     belong to turns the handoff list does not hold, such as the turns before
     a Fresh state, and the next atom's turn has a row. The summary takes
     those atoms. Its settled turn has no row, so the watermark prunes none,
     and the handoff list, which then holds the summary and every row, is
     compacted next. *)
  | History_without_rows of
      { history : Agent_core.Types.message list
      ; atom_count : int
      }
  (* No summary applies yet, and no turn of [history] has a row: there is no
     row, or every row carries an id the history lacks, such as the current
     turn's ACP turn id. The summary takes every atom, and the start holds it
     and every row. Nothing tells which turns those rows are: the summary may
     hold them under Keeper turn ids, and summarizing them again could make
     an older request the active intent (#55026). So the rows stay whole, and
     when an overflow retry still overflows, a later shrink drops the oldest
     of them from its start window. *)
  | History_list of Agent_core.Types.message list
  (* The canonical turn store cannot be read, and this is the history. The
     start sends it while the store stays unreadable, so the most recent
     atoms stay whole. *)

(* Why no epoch committed: the store that would hold it failed, or the
   messages before the turn's list could not be read back. *)
type compaction_refusal =
  | Store_failed of Keeper_compaction.store_error
  | Earlier_history_unread of Keeper_checkpoint_store.before_base_error

let compaction_refusal_to_string = function
  | Store_failed error -> Keeper_compaction.store_error_to_string error
  | Earlier_history_unread error ->
    "the messages before the turn's list were not read: "
    ^ Keeper_checkpoint_store.before_base_error_to_string error
;;

let next_start_list ~keepers_dir ~keeper_id ~history_front ~initial_messages =
  let whole_history () =
    Keeper_turn_history.whole history_front initial_messages
    |> Result.map_error (fun error -> Earlier_history_unread error)
  in
  match Keeper_canonical_turn_store.load_handoff_context ~keepers_dir ~keeper_id with
  | Ok ({ Keeper_canonical_turn_store.anchor = Some _; turns_after_anchor = _ } as handoff) ->
    Ok (Handoff_list (Keeper_canonical_turn_store.handoff_messages handoff))
  | Ok ({ Keeper_canonical_turn_store.anchor = None; turns_after_anchor = rows } as handoff) ->
    let+ history = whole_history () in
    (match first_atom_with_row ~rows history with
     | _, Some 0, _ | _, None, 0 ->
       Handoff_list (Keeper_canonical_turn_store.handoff_messages handoff)
     | history, Some before_rows, _ -> History_before_rows { history; before_rows }
     | history, None, atom_count -> History_without_rows { history; atom_count })
  | Error (Keeper_canonical_turn_store.Compaction_store err) ->
    (* The compaction would fail on the same store. *)
    Error (Store_failed err)
  | Error
      ((Keeper_canonical_turn_store.Sqlite_error _
       | Keeper_canonical_turn_store.Corrupt_record _
       | Keeper_canonical_turn_store.Schema_not_current _) as err) ->
    Log.Keeper.warn
      ~keeper_name:keeper_id
      "ACP compaction uses the message history; handoff list unreadable: %s"
      (Keeper_canonical_turn_store.store_error_to_string err);
    let+ history = whole_history () in
    History_list history
;;

let compact_prefix ~keepers_dir ~keeper_id ~trigger ~frame ~messages ~prefix =
  if prefix = 0
  then Ok None
  else
    Keeper_compaction.compact_evicted_messages
      ~keepers_dir
      ~keeper_id
      ~trigger
      ~frame
      ~messages
      ~eviction:{ Keeper_compaction_atom.prefix; later = [] }
      ()
;;

let compact_handoff_list ?keep_ratio ~keepers_dir ~keeper_id ~trigger source =
  let messages, prefix = split_older_for_rollover ?keep_ratio source in
  compact_prefix
    ~keepers_dir
    ~keeper_id
    ~trigger
    ~frame:Keeper_compaction_atom.Canonical_turns
    ~messages
    ~prefix
;;

(* What compacting the list the next fresh session starts from did. *)
type start_compaction =
  | Start_compacted
  (* That list is compacted as far as a compaction takes it. *)
  | Nothing_new
  (* No epoch committed: the atoms a compaction would take were too few or
     already archived. *)
  | Rows_kept_whole
  (* The history before the rows was summarized, but no row was compacted
     after it: the handoff list could not be read or compacted. The cause is
     logged where it happened. *)
  | History_cleared
  (* The history before the rows was summarized, and the history was cleared
     before the handoff list was read, so that summary does not apply. This
     run's history is from before the clear. *)

(* Whether an overflow retry counts its run compacted, so that it compacts
   nothing more in that run: when the start's list is compacted as far as it
   goes, and after a clear, since compacting this run's history again would
   put atoms from before the clear into a summary that applies. Otherwise the
   next shrink compacts the list it then starts from. *)
let run_compacted = function
  | Start_compacted | History_cleared -> true
  | Nothing_new | Rows_kept_whole -> false
;;

let compacted_or_nothing_new = function
  | Some (_ : Keeper_compaction.compaction_anchor) -> Start_compacted
  | None -> Nothing_new
;;

(* The second step of a [History_before_rows] compaction, once the summary of
   the history before the rows committed: [handoff] is the handoff list read
   after that commit. *)
let compact_rows_after_summary ?keep_ratio ~keepers_dir ~keeper_id ~trigger handoff =
  let rows_kept detail =
    Log.Keeper.warn
      ~keeper_name:keeper_id
      "ACP compaction summarized the history before the rows but kept every row: %s"
      detail;
    Rows_kept_whole
  in
  match handoff with
  | Ok ({ Keeper_canonical_turn_store.anchor = Some _; turns_after_anchor = _ } as handoff) ->
    (match
       Keeper_canonical_turn_store.handoff_messages handoff
       |> compact_handoff_list ?keep_ratio ~keepers_dir ~keeper_id ~trigger
     with
     | Ok (Some _ | None) -> Start_compacted
     | Error err -> rows_kept (Keeper_compaction.store_error_to_string err))
  | Ok { Keeper_canonical_turn_store.anchor = None; turns_after_anchor = _ } ->
    Log.Keeper.warn
      ~keeper_name:keeper_id
      "ACP compaction summarized the history before the rows, and the history was \
       cleared after it";
    History_cleared
  | Error err -> rows_kept (Keeper_canonical_turn_store.store_error_to_string err)
;;

(* [Error] only when no epoch committed. *)
let compact_next_start_list
      ?keep_ratio ~keepers_dir ~keeper_id ~trigger ~history_front ~initial_messages ()
  =
  let* start = next_start_list ~keepers_dir ~keeper_id ~history_front ~initial_messages in
  let compact_history ~messages ~prefix =
    compact_prefix
      ~keepers_dir
      ~keeper_id
      ~trigger
      ~frame:Keeper_compaction_atom.Message_history
      ~messages
      ~prefix
    |> Result.map_error (fun error -> Store_failed error)
  in
  match start with
  | Handoff_list source ->
    compact_handoff_list ?keep_ratio ~keepers_dir ~keeper_id ~trigger source
    |> Result.map compacted_or_nothing_new
    |> Result.map_error (fun error -> Store_failed error)
  | History_list source ->
    let messages, prefix = split_older_for_rollover ?keep_ratio source in
    compact_history ~messages ~prefix |> Result.map compacted_or_nothing_new
  | History_without_rows { history; atom_count } ->
    compact_history ~messages:history ~prefix:atom_count
    |> Result.map compacted_or_nothing_new
  | History_before_rows { history; before_rows } ->
    let* summary = compact_history ~messages:history ~prefix:before_rows in
    (match summary with
     | None -> Ok Nothing_new
     | Some (_ : Keeper_compaction.compaction_anchor) ->
       Ok
         (compact_rows_after_summary
            ?keep_ratio
            ~keepers_dir
            ~keeper_id
            ~trigger
            (Keeper_canonical_turn_store.load_handoff_context ~keepers_dir ~keeper_id)))
;;

let compact_for_rollover
      ?keep_ratio
      ~keepers_dir
      ~keeper_id
      ~history_front
      ~(rollover : Keeper_acp_rollover.rollover)
      ~initial_messages
      ()
  =
  let trigger =
    Keeper_compaction.Provider_counted_window
      { used_tokens = rollover.Keeper_acp_rollover.used_tokens; limit_tokens = rollover.Keeper_acp_rollover.limit_tokens }
  in
  match
    compact_next_start_list
      ?keep_ratio ~keepers_dir ~keeper_id ~trigger ~history_front ~initial_messages ()
  with
  | Ok (Start_compacted | Nothing_new | Rows_kept_whole | History_cleared) -> ()
  | Error refusal ->
    Log.Keeper.warn
      ~keeper_name:keeper_id
      "proactive ACP context rollover compaction skipped: %s"
      (compaction_refusal_to_string refusal)
;;

(* Named by what the refused attempt sent. A resumed session sent no range,
   and an uncapped start was refused by the agent alone: both are the
   provider's overflow against the declared limit. Only a start masc capped
   carries bytes it measured, and those bytes, never the cap, are what was
   observed. *)
let overflow_trigger ~input_limit ~previous_capacity ~refused_sent_bytes ~capacity =
  match refused_sent_bytes with
  | Some observed_bytes when previous_capacity <> unbounded_start_capacity_bytes ->
    Keeper_compaction.Explicit_hard_limit { capacity_bytes = capacity; observed_bytes }
  | Some _ | None ->
    Keeper_compaction.Provider_context_overflow
      { provider_limit_tokens = Some (Llm_provider.Input_budget.to_int input_limit) }
;;

let compact_once_for_overflow_with
      ?keep_ratio
      ~already_compacted
      ~keepers_dir
      ~keeper_id
      ~history_front
      ~input_limit
      ~previous_capacity
      ~refused_sent_bytes
      ~capacity
      ~initial_messages
      ()
  =
  if not !already_compacted
  then (
    (* The retry starts a fresh session ([force_fresh_retry]), so this shrinks
       the same list a rollover does. *)
    let trigger =
      overflow_trigger ~input_limit ~previous_capacity ~refused_sent_bytes ~capacity
    in
    match
      compact_next_start_list
        ?keep_ratio ~keepers_dir ~keeper_id ~trigger ~history_front ~initial_messages ()
    with
    | Ok outcome -> if run_compacted outcome then already_compacted := true
    | Error refusal ->
      Log.Keeper.warn
        ~keeper_name:keeper_id
        "ACP context overflow compaction skipped: %s"
        (compaction_refusal_to_string refusal))
;;

let compact_once_for_overflow
      ~already_compacted
      ~keepers_dir
      ~keeper_id
      ~input_limit
      ~previous_capacity
      ~refused_sent_bytes
      ~capacity
      ~initial_messages
  =
  compact_once_for_overflow_with
    ~already_compacted
    ~keepers_dir
    ~keeper_id
    ~history_front:Keeper_turn_history.starts_whole
    ~input_limit
    ~previous_capacity
    ~refused_sent_bytes
    ~capacity
    ~initial_messages
    ()
;;
