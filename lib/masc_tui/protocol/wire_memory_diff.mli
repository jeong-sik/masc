(** What changed in one Keeper's memory, or in World Memory, over a time window
    or a range of revisions. The parts are the generated types of
    [world_memory_graphql.atd]. *)

(** {1 The question} *)

val memory_diff_path :
  keeper:string option ->
  window:World_memory_graphql_t.memory_diff_window option ->
  from_rev:int option ->
  to_rev:int option ->
  string
(** Asks for one Keeper's memory, or for World Memory when [keeper] is
    [None]. *)

(** {1 The range} *)

type memory_diff_range = World_memory_graphql_t.memory_diff_range = {
  end_total : int option;
  (** How many there were at the end of the range. [None] when a change of the
      range, or one after it, cannot be counted. *)
  from_rev : int option;
  to_rev : int option;
  from_unix : float option;
  to_unix : float option;
}

type retrieval_heat_summary = World_memory_graphql_t.retrieval_heat_summary = {
  hot : int;
  warm : int;
  cold : int;
  never_retrieved : int;
  total_events : int;
}

(** {1 One Keeper's memory} *)

type memory_heat = World_memory_graphql_t.memory_heat =
  | Heat_hot
  | Heat_warm
  | Heat_cold
  | Heat_never_retrieved

type fact_retrieval = World_memory_graphql_t.fact_retrieval = {
  retrieval_count : int;
  heat : memory_heat;
}

type fact_origin = World_memory_graphql_t.fact_origin =
  | Origin_authored
  | Origin_injected

val fact_origin_to_string : fact_origin -> string

type memory_fact_entry = World_memory_graphql_t.memory_fact_entry = {
  memory_id : string;
  category : string;
  origin : fact_origin;
  text : string;
  first_seen_unix : float;
  retrieval : fact_retrieval option;
  (** [None] means the retrieval source could not be fully observed. *)
}

type memory_added_fact = World_memory_graphql_t.memory_added_fact = {
  fact : memory_fact_entry;
}

type modification_relation = World_memory_graphql_t.modification_relation =
  | Revision
  | Program_revision
  | Program_absorption

type successor_body_source = World_memory_graphql_t.successor_body_source =
  | Same_commit
  | Held_before
  | Current_snapshot
  | Archived_fact

type memory_updated_fact = World_memory_graphql_t.memory_updated_fact = {
  relation : modification_relation;
  at_rev : int option;
  at_unix : float;
  before : memory_fact_entry;
  after : memory_fact_entry;
  after_source : successor_body_source;
}

type removal_source = World_memory_graphql_t.removal_source =
  | Removed_by_librarian
  | Removed_by_explicit_write
  | Removed_by_explicit_retract

val removal_source_to_string : removal_source -> string

type memory_retracted_fact = World_memory_graphql_t.memory_retracted_fact = {
  memory_id : string;
  category : string;
  text : string;
  at_rev : int option;
  at_unix : float;
  removed_by : removal_source option;
  drop_reason : string option;
  missing_premise_ids : string list option;
  (** The facts it rested on that are gone, when that is why it left. *)
}

type keeper_change = World_memory_graphql_t.keeper_change =
  | Fact_added of memory_added_fact
  | Fact_updated of memory_updated_fact
  | Fact_retracted of memory_retracted_fact

type memory_revision_tick = World_memory_graphql_t.memory_revision_tick = {
  rev : int;
  at_unix : float;
  added : int;
  removed : int;
}

type history_limit = World_memory_graphql_t.history_limit =
  | Live_rows
  | Live_bytes
  | Archive_rows
  | Archive_bytes
  | Result_rows
  | Result_bytes

type sequence_gap = World_memory_graphql_t.sequence_gap = {
  first : int;
  last : int;
}

type partial_history = World_memory_graphql_t.partial_history = {
  folded_through_seq : int option;
  limit_causes : history_limit list;
  archive_inconsistent : bool;
  conflicting_sequences : int;
  missing_sequences : sequence_gap list;
  unreadable_lines : int;
  unplaced_changes : int;
  unresolved_successors : int;
  snapshot_ahead : bool;
  snapshot_behind : bool;
}

type keeper_writer_status =
  | Keeper_writer_none_in_process
  | Keeper_writer_none
  | Keeper_writer_active of Wire_world_memory.librarian_writer_row

(** {1 World Memory} *)

type claim_change_kind = World_memory_graphql_t.claim_change_kind =
  | Claim_added
  | Claim_updated
  | Claim_retracted

type world_claim_change = World_memory_graphql_t.world_claim_change = {
  seq : int;
  at_unix : float option;
  (** [None] when the time that was recorded is not a date. *)
  kind : claim_change_kind;
  claim_id : string;
  actor : string;
  summary : string;
  text : string;
  before_text : string option;
}

type world_other_change = World_memory_graphql_t.world_other_change = {
  seq : int;
  at_unix : float option;
}

type world_change = World_memory_graphql_t.world_change =
  | Claim_changed of world_claim_change
  | Edge_added of world_other_change
  | Index_updated of world_other_change

val world_claim_changes : world_change list -> world_claim_change list

(** {1 The answer} *)

type memory_diff_body =
  | Keeper_diff of {
      total_facts_now : int;
      partial_history : partial_history option;
      (** [None] when the history covers the whole range. *)
      revisions : memory_revision_tick list;
      changes : keeper_change list;
      writer_status : keeper_writer_status;
    }
  | World_diff of {
      total_claims_now : int;
      missing_evidence : int;
      retained_from_seq : int option;
      changes : world_change list;
    }

type memory_diff = {
  range : memory_diff_range;
  retrieval_heat : retrieval_heat_summary option;
  (** [None] means the aggregate inputs were incomplete. *)
  body : memory_diff_body;
}

type memory_diff_read =
  | Memory_diff_ready of memory_diff
  | Memory_diff_unavailable of { detail : string }
      (** The server cannot read this memory at the moment. [detail] is its
          reason. *)

val decode_keeper_memory_diff :
  Yojson.Safe.t -> (memory_diff_read, string) result
(** Reads the answer to [Query.keeperMemoryDiff]. *)

val decode_world_memory_diff :
  Yojson.Safe.t -> (memory_diff_read, string) result
(** Reads the answer to [Query.worldMemoryDiff]. *)
