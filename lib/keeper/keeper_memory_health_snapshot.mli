(** One Keeper's current Memory health: the counts read from its stores and the
    alerts they raise. {!Keeper_memory_health} keeps what was read and makes
    the rows an answer shows. *)

type alert_severity =
  | Alert_warn
  | Alert_error
[@@deriving enumerate]

type alert_code =
  | Snapshot_read_error  (** The current snapshot or the commit log could not be read. *)
  | Commit_log_rows_skipped
  | Source_snapshot_read_error
  | Librarian_failures  (** Runs failed; the ordinary snapshot is still there. *)
  | Librarian_starvation  (** Runs failed and there is no ordinary snapshot. *)
  | Vision_ingest_errors
[@@deriving enumerate]

type alert =
  { code : alert_code
  ; severity : alert_severity
  ; label : string
  ; message : string
  }

type keeper_health =
  { keeper_id : string
  ; revision : int
  ; facts : int
  ; observed_facts : int
  ; derived_facts : int
  ; support_invalidations : int
  ; snapshot_bytes : int
  ; added : int
  ; removed : int
  ; snapshot_present : bool
  ; first_seen : float list option
  ; facts_by_hour : Keeper_memory_journal_outcome.facts_at_hour list
      (** Oldest first, as the journal fold keeps them. A cached row outlives
          the hour it was read in, so answers slice these with
          {!Keeper_memory_journal_outcome.within} at answer time. *)
  ; librarian_failures : int
  ; vision_ingest_errors : int
  ; vision_ingest_error_reasons : (string * int) list
  ; read_error : string option
  ; journal_skipped_rows : Keeper_memory_journal_outcome.skipped_rows option
  ; source_facts : int
  ; source_invalidations : int
  ; source_snapshot_bytes : int
  ; source_snapshot_present : bool
  ; source_read_error : string option
  }

val health_keeper_ids : keepers_dir:string -> string list

val keeper_health :
  config:Workspace.config -> keepers_dir:string -> string -> keeper_health

val alerts : keeper_health -> alert list

val age_bins : now:float -> keeper_health -> Keeper_memory_age_bins.t option
(** How old the facts are at [now], or [None] when the snapshot could not say. *)
