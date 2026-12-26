(** Memory diff wire codecs: what changed in Keeper and world memory over a range. *)

val memory_diff_path :
  keeper:string option ->
  ?window:string ->
  ?from_rev:int ->
  ?to_rev:int ->
  unit ->
  string

type memory_scope =
  | Scope_world
  | Scope_keeper of string

type memory_diff_range = {
  window : string option;
  end_total : int option;
  (** A verified count at this range's end. Absent on older servers
      or when the source cannot establish the entire series. *)
  from_rev : int option;
  to_rev : int option;
  from_unix : float option;
  to_unix : float option;
}

type retrieval_heat_summary = {
  hot : int;
  warm : int;
  cold : int;
  never_retrieved : int;
  total_events : int;
  unreadable_event_lines : int;
}

type memory_heat =
  | Heat_hot
  | Heat_warm
  | Heat_cold
  | Heat_never_retrieved

type fact_retrieval = {
  retrieval_count : int;
  last_retrieved_at_unix : float option;
  heat : memory_heat;
}

type modification_relation =
  | Revision
  | Program_revision
  | Program_absorption

type memory_revision_tick = {
  rev : int;
  at_unix : float;
  source : string;
  added : int;
  removed : int;
  invalidated : int;
}

type memory_fact_entry = {
  event_order : int option;
  added_at_rev : int option;
  memory_id : string;
  category : string;
  origin : string;
  text : string;
  first_seen_unix : float;
  last_seen_unix : float option;
  retrieval : fact_retrieval option;
  (** [None] means the retrieval source could not be fully observed. *)
}

type successor_body_source = Same_commit | Held_before | Current_snapshot | Archived_fact

type memory_updated_fact = {
  event_order : int option;
  relation : modification_relation;
  at_rev : int option;
  at_unix : float option;
  before : memory_fact_entry;
  after : memory_fact_entry;
  after_source : successor_body_source option;
}

type memory_retracted_fact = {
  event_order : int option;
  memory_id : string;
  category : string;
  text : string;
  removed_at_rev : int option;
  at_unix : float option;
  removed_by : string option;
  drop_reason : string option;
}

type memory_invalidated_fact = {
  event_order : int option;
  memory_id : string;
  text : string;
  at_rev : int option;
  at_unix : float option;
  missing_premise_ids : string list;
}

type history_limit = Live_rows | Live_bytes | Archive_rows | Archive_bytes | Result_rows | Result_bytes

type folded_history =
  { through_seq : int; min_revision : int; max_revision : int; min_at : float; max_at : float }

type keeper_history_coverage =
  | Complete_history
  | Complete_with_retention of folded_history
  | Partial_history of
      { missing_sequences : (int * int) list
      ; unsequenced_in_window : int
      ; unplaced_in_revision_range : int
      ; folded_detail : folded_history option
      ; retention_applies : bool
      ; input_limited : bool
      ; output_limited : bool
      ; limit_causes : history_limit list
      ; conflicting_sequences : int
      ; unreadable_lines : int
      ; unresolved_successors : int
      ; snapshot_ahead : bool
      ; snapshot_behind : bool
      }

type keeper_diff_counts = {
  total_facts_now : int;
  added : int;
  updated : int;
  retracted : int;
  invalidated : int;
  journal_failures_in_window : int;
  journal_quarantines_in_window : int;
  undecodable_journal_lines : int;
  (** Historical count across the live commit log and the cold archive, including
      unresolved conflicting sequences. *)
  history_coverage : keeper_history_coverage option;
}

type keeper_writer_status =
  | Keeper_writer_none_in_process
  | Keeper_writer_none
  | Keeper_writer_active of {
      state : Wire_world_memory.writer_state;
      available_act_tokens : string list;
      snapshot_file : Wire_world_memory.snapshot_file_status option;
    }

type world_diff_counts = {
  total_claims_now : int;
  added : int;
  updated : int;
  retracted : int;
  incomplete_batches : int;
  aborted_batches : int;
}

type world_change_history = {
  edge_changes : int;
  index_updates : int;
  digest_commits : int;
  missing_evidence : int;
  retained_from_seq : int option;
}

type world_revision_op =
  | World_op_added
  | World_op_updated
  | World_op_retracted
  | World_op_edge_added
  | World_op_index_upserted
  | World_op_digest_committed
  | World_op_other of string  (** A word this terminal does not know. *)

type world_revision_tick = {
  rev : int;
  batch_id : string;
  fact_id : string;
  recorded_at : string;
  op : world_revision_op;
}

type world_change_entry = {
  claim_id : string option;
  author_keeper : string option;
  seq : int;
  batch_id : string;
  fact_id : string;
  summary : string;
  recorded_at : string;
  claim_text : string option;
  payload : Yojson.Safe.t;
}

type world_updated_entry = {
  claim_id : string option;
  author_keeper : string option;
  seq : int;
  fact_id : string;
  summary : string;
  recorded_at : string;
  before_text : string option;
  claim_text : string option;
  before : Yojson.Safe.t;
  after : Yojson.Safe.t;
}

type memory_diff_body =
  | Keeper_diff of {
      counts : keeper_diff_counts;
      revisions : memory_revision_tick list;
      added : memory_fact_entry list;
      updated : memory_updated_fact list;
      retracted : memory_retracted_fact list;
      invalidated : memory_invalidated_fact list;
      writer_status : keeper_writer_status option;
    }
  | World_diff of {
      counts : world_diff_counts;
      history : world_change_history option;
      unparseable_timestamps : int;
      revisions : world_revision_tick list;
      added : world_change_entry list;
      updated : world_updated_entry list;
      retracted : world_change_entry list;
    }

type memory_diff = {
  scope : memory_scope;
  range : memory_diff_range;
  retrieval_heat : retrieval_heat_summary option;
  (** [None] means the aggregate inputs were incomplete. *)
  body : memory_diff_body;
}
val decode_memory_diff : Yojson.Safe.t -> (memory_diff, string) result
