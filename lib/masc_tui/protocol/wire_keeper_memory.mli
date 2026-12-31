(** One Keeper's memory wire codecs: ordinary and source facts, and memory activity. *)

val keeper_memory_facts_path : keeper:string -> string
val keeper_memory_activity_path : keeper:string -> ?limit:int -> unit -> string
(** GET of GraphQL [Query.keeperMemoryJournal] with [includeActivity: true]. *)

(** {1 Per-Keeper Memory Facts ([/api/v1/keepers/:name/memory-facts])} *)

type memory_fact_category =
  | Cat_code_change
  | Cat_fact
  | Cat_preference
  | Cat_blocker
  | Cat_goal
  | Cat_constraint
  | Cat_validated_approach
  | Cat_lesson
  | Cat_custom of string

type memory_fact_origin =
  | Origin_authored
  | Origin_injected

type memory_derivation_ref = {
  rule_id : string;
  premise_ids : string list;
}

type memory_fact_basis =
  | Basis_observed
  | Basis_observed_board of Wire_board.memory_board_ref
  | Basis_derived of memory_derivation_ref list

type memory_retrieval_state =
  | Never_retrieved
  | Retrieved of {
      count : int;
      distinct_days : int;
      last_at_unix : float;
    }

type memory_search_turn = {
  search_turn_ref : Ids.Turn_ref.t;
  search_recorded_at : float;
  search_count : int;
}

type memory_search_history = Search_available | Search_partial | Search_absent | Search_unavailable

type memory_fact_events = {
  search_turns : memory_search_turn list;
  retrieval : memory_retrieval_state;
  retracted_count : int;
  revised_from : string list;
}

type keeper_ordinary_fact = {
  memory_id : string;
  claim : string;
  category : memory_fact_category;
  origin : memory_fact_origin;
  basis : memory_fact_basis;
  first_seen_unix : float;
  last_seen_unix : float;
  merged_from : string list;
  events : memory_fact_events;
}

type keeper_support_invalidation = {
  memory_id : string;
  claim : string;
  basis : memory_fact_basis;
  missing_premise_ids : string list;
}

type keeper_ordinary_memory = {
  revision : int;
  snapshot_sha256 : string;
  updated_at_unix : float;
  facts : keeper_ordinary_fact list;
  support_invalidations : keeper_support_invalidation list;
}

type keeper_source_fact = {
  claim : string;
  first_seen_unix : float;
  path : string;
  sha256 : string;
}

type source_invalidation_reason =
  | Source_changed
  | Source_unavailable

type keeper_source_invalidation = {
  source_path : string;
  invalidated_at_unix : float;
  reason : source_invalidation_reason;
}

type keeper_source_memory = {
  revision : int;
  updated_at_unix : float;
  facts : keeper_source_fact list;
  invalidations : keeper_source_invalidation list;
}

type 'a memory_store_state =
  | Memory_store_read_error of string
  | Memory_store_absent
  | Memory_store_present of 'a

type keeper_memory_facts = {
  keeper : string;
  ordinary : keeper_ordinary_memory memory_store_state;
  source_bound : keeper_source_memory memory_store_state;
  search_history : memory_search_history option;
  events_unreadable_lines : int;
  events_read_error : string option;
}

val memory_fact_category_to_string : memory_fact_category -> string
val memory_fact_origin_to_string : memory_fact_origin -> string
val source_invalidation_reason_to_string : source_invalidation_reason -> string

val decode_keeper_memory_facts :
  Yojson.Safe.t -> (keeper_memory_facts, string) result

(** {1 Per-Keeper Memory Evolution / Activity ([Query.keeperMemoryJournal])} *)

type memory_activity_kind =
  | Activity_created
  | Activity_reobserved
  | Activity_revised
  | Activity_absorbed
  | Activity_retracted
  | Activity_removed
  | Activity_invalidated
  | Activity_relation_unavailable

type memory_activity_fact = {
  memory_id : string;
  claim : string option;
}

type memory_activity_event = {
  identity : string;
  recorded_at_unix : float;
  revision : int;
  kind : memory_activity_kind;
  before : memory_activity_fact list;
  after : memory_activity_fact list;
  reason : string option;
}

type keeper_memory_activity = {
  keeper : string;
  limit : int;
  journal_lines : int;
  undecodable_lines : int;
  events : memory_activity_event list;
  notes : string list;
}

val equal_memory_activity_kind :
  memory_activity_kind -> memory_activity_kind -> bool
val memory_activity_kind_to_string : memory_activity_kind -> string

val decode_memory_activity_from_graphql :
  keeper:string ->
  limit:int ->
  returned:int ->
  undecodable_lines:int ->
  Keeper_memory_journal_graphql_t.memory_activity ->
  (keeper_memory_activity, string) result

type memory_activity_read =
  | Memory_activity_ready of keeper_memory_activity
  | Memory_activity_read_error of string

val decode_keeper_memory_activity :
  ?limit:int -> Yojson.Safe.t -> (memory_activity_read, string) result
