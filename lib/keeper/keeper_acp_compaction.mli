(** Compacts the list the next fresh ACP session starts from, after a rollover or a refusal for size. *)

val unbounded_start_capacity_bytes : int

val default_keep_ratio : float

val split_older_for_rollover : ?keep_ratio:float -> Agent_core.Types.message list -> Agent_core.Types.message list * int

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

type compaction_refusal =
  | Store_failed of Keeper_compaction.store_error
  | Earlier_history_unread of Keeper_checkpoint_store.before_base_error

val next_start_list : keepers_dir:string -> keeper_id:string -> history_front:Keeper_turn_history.front -> initial_messages:Agent_core.Types.message list -> (next_start, compaction_refusal) result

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

val run_compacted : start_compaction -> bool

val compact_rows_after_summary : ?keep_ratio:float -> keepers_dir:string -> keeper_id:string -> trigger:Keeper_compaction.compaction_trigger -> (Keeper_canonical_turn_store.handoff_context, Keeper_canonical_turn_store.store_error) result -> start_compaction

val compact_for_rollover : ?keep_ratio:float -> keepers_dir:string -> keeper_id:string -> history_front:Keeper_turn_history.front -> rollover:Keeper_acp_rollover.rollover -> initial_messages:Agent_core.Types.message list -> unit -> unit

val overflow_trigger : input_limit:Llm_provider.Input_budget.t -> previous_capacity:int -> refused_sent_bytes:int option -> capacity:int -> Keeper_compaction.compaction_trigger

val compact_once_for_overflow_with : ?keep_ratio:float -> already_compacted:bool ref -> keepers_dir:string -> keeper_id:string -> history_front:Keeper_turn_history.front -> input_limit:Llm_provider.Input_budget.t -> previous_capacity:int -> refused_sent_bytes:int option -> capacity:int -> initial_messages:Agent_core.Types.message list -> unit -> unit

val compact_once_for_overflow : already_compacted:bool ref -> keepers_dir:string -> keeper_id:string -> input_limit:Llm_provider.Input_budget.t -> previous_capacity:int -> refused_sent_bytes:int option -> capacity:int -> initial_messages:Agent_core.Types.message list -> unit
