(** What changed in memory over a range: in the World Memory every Keeper
    shares, and in the Memory of one Keeper.

    Both reads open files or a database and block. Neither depends on the
    HTTP server or on GraphQL. *)

type diff_window =
  | Window_24h
  | Window_7d
  | Window_30d
[@@deriving enumerate]

(** [to_rev = None] is up to the newest revision. *)
type diff_range =
  | Range_window of diff_window
  | Range_revs of
      { from_rev : int
      ; to_rev : int option
      }

(** The range that was read. [end_total] is the number of facts at its end,
    and [None] when the history cannot prove it. *)
type diff_range_view =
  { end_total : int option
  ; from_rev : int option
  ; to_rev : int option
  ; from_unix : float option
  ; to_unix : float option
  }

(** {1 Retrieval heat} *)

type retrieval_heat =
  | Heat_hot
  | Heat_warm
  | Heat_cold
  | Heat_never
[@@deriving enumerate]

type fact_retrieval =
  { count : int
  ; heat : retrieval_heat
  }

(** Current facts by heat, and the retrievals they were counted from. *)
type heat_counts =
  { hot : int
  ; warm : int
  ; cold : int
  ; never_retrieved : int
  ; total_events : int
  }

(** {1 World Memory} *)

type claim_change_kind =
  | Added
  | Updated
  | Retracted
[@@deriving enumerate]

val claim_change_kind_name : claim_change_kind -> string

(** The active, shared version at the time the history was read.
    Never substitutes today's sentence for a recorded one. *)
type world_current_ref =
  { current_id : string
  ; current_revision : int
  ; current_category : string
  }

(** In every change, [recorded_at] is [None] when the stored time is not a
    date. *)
type world_claim_change =
  { seq : int
  ; recorded_at : float option
  ; kind : claim_change_kind
  ; fact_id : string
  ; revision : int  (** The version of the fact this change wrote. *)
  ; actor : string
  ; summary : string
  ; claim : string
  ; previous_claim : string option
  ; current_ref : world_current_ref option
  }

type world_added_edge =
  { seq : int
  ; recorded_at : float option
  ; from_fact_id : string
  ; relation : World_memory_changes.relation option
  ; current_ref : world_current_ref option
  }

type world_updated_index =
  { seq : int
  ; recorded_at : float option
  ; target_id : string
  }

type world_change =
  | World_claim of world_claim_change
  | World_edge of world_added_edge
  | World_index of world_updated_index

val world_change
  : World_memory_types.change_event -> World_memory_changes.shared_change -> world_change option
(** One entry from [World_memory_changes.read_balance_snapshot], as shown in
    the World diff. [None] for private or unproven changes.
    Only [read_world] also resolves [current_ref] against the active facts. *)

val world_changes_in_period :
  from_unix:float -> to_unix:float -> World_memory_changes.balance_snapshot ->
  world_change list * int
(** The reader's retained changes and missing evidence count for the exact
    bounds of an earlier World diff. Both endpoints are included. *)

type world_diff =
  { store_state : World_memory_changes.store_state
  ; observed_rev : int  (** The newest change this reader gets, [0] for none. *)
  ; range : diff_range_view
  ; total_claims_now : int
  ; retrieval_heat : unit -> heat_counts option
      (** Over the Keepers this reader may read, read when it is asked for.
          [None] when a log or a snapshot did not read. *)
  ; missing_evidence : int
      (** Changes in the range that are not listed, because nothing says
          whether they may be shown. *)
  ; retained_from_seq : int option  (** The first retained change this reader gets. *)
  ; changes : world_change list  (** Oldest first. *)
  }

val read_world :
  ?now:float ->
  reads_keeper:(string -> bool) ->
  config:Workspace.config ->
  range:diff_range ->
  unit ->
  (world_diff, string) result
(** What a reader of the Keepers that [reads_keeper] accepts may be told
    ({!World_memory_types.fact_readable}): a write to a fact it may not read
    leaves the answer as it was. No database is a history without changes.
    [Error] says why it did not read. *)

(** {1 One Keeper's Memory} *)

(** The limit that left a part of the history out. *)
type limit_cause =
  | Live_rows
  | Live_bytes
  | Archive_rows
  | Archive_bytes
  | Result_rows
  | Result_bytes
[@@deriving enumerate]

type partial_history =
  { folded_through_seq : int option
      (** Changes up to here are only counted, and some are in the range. *)
  ; limit_causes : limit_cause list
  ; archive_inconsistent : bool
      (** The archive does not hold the rows its own summary counts. *)
  ; conflicting_sequences : int
  ; missing_sequences : Librarian_history_diff.gap list
  ; unreadable_lines : int
  ; unplaced_changes : int
      (** Changes of an old log that carry no place in its order. *)
  ; unresolved_successors : int
      (** Facts replaced by one that is no longer known. *)
  ; snapshot_ahead : bool
  ; snapshot_behind : bool
  }

type keeper_fact =
  { memory_id : string
  ; category : string
  ; origin : Keeper_memory_os_types.origin_kind
  ; claim : string
  ; first_seen : float
  ; retrieval : fact_retrieval option  (** [None] when the log did not read. *)
  }

type keeper_updated_fact =
  { relation : Librarian_history_diff.relation
  ; at_rev : int option
  ; recorded_at : float
  ; before : keeper_fact
  ; after : keeper_fact
  ; after_source : Librarian_history_diff.body_source
  }

(** [missing_premise_ids] is there when the fact went because what it was
    derived from went. Then there is no [reason]. *)
type keeper_retracted_fact =
  { memory_id : string
  ; category : string
  ; claim : string
  ; at_rev : int option
  ; recorded_at : float
  ; removed_by : Keeper_memory_os_current.source_kind option
  ; reason : string option
  ; missing_premise_ids : string list option
  }

type keeper_change =
  | Fact_added of keeper_fact
  | Fact_updated of keeper_updated_fact
  | Fact_retracted of keeper_retracted_fact

type keeper_revision =
  { rev : int
  ; recorded_at : float
  ; added : int
  ; removed : int
  }

type keeper_diff =
  { keeper : string
  ; range : diff_range_view
  ; total_facts_now : int
  ; retrieval_heat : heat_counts option
      (** [None] when the retrieval log did not read whole. *)
  ; partial_history : partial_history option
      (** What the range is missing. [None] when the history covers it. *)
  ; revisions : keeper_revision list  (** Oldest first. *)
  ; changes : keeper_change list  (** Oldest first. *)
  ; writer_status : Keeper_memory_writer_health.keeper_writer
  }

val read_keeper :
  ?now:float ->
  config:Workspace.config ->
  keeper_id:string ->
  range:diff_range ->
  unit ->
  (keeper_diff, string) result
(** Lists at most {!Librarian_archive.max_detailed_rows} changes and
    revisions, the newest first to be kept. [Error] says why the snapshot or
    the history did not read. The caller judges who may read this Keeper. *)
