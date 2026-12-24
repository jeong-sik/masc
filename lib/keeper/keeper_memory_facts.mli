(** What one Keeper remembers, fact by fact, as the REST and the GraphQL
    answers both show it.

    The ordinary and the source-bound stores are two readings and stay two
    fields, each with its own read error, so one failing store never blanks
    the other. *)

type ordinary_fact =
  { memory_id : string
  ; fact : Keeper_memory_os_types.fact
  ; merged_from : string list
      (** Memory ids the journal merged into this fact, sorted, without repeats. *)
  ; search_turns : Keeper_memory_search_history.occurrence list
  ; events : Keeper_memory_os_events.summary
  }

type ordinary =
  { revision : int
  ; snapshot_sha256 : string
      (** Of the stored bytes: the revision an admin cleanup compares before it writes. *)
  ; updated_at : float
  ; facts : ordinary_fact list
  ; support_invalidations : Keeper_memory_os_current.support_invalidation list
  }

type t =
  { keeper : string
  ; ordinary : (ordinary option, string) result
      (** [Ok None]: the Keeper has no ordinary snapshot. *)
  ; source_bound : (Keeper_memory_source_current.t option, string) result
      (** [Ok None]: the Keeper has no source-bound snapshot. *)
  ; search_history : Keeper_memory_search_history.coverage
  ; events_unreadable_lines : int
      (** Lines of the retrieval sidecar this build cannot decode. *)
  ; events_read_error : string option
      (** Why the counts in [events] may be too low: a history that could not
          be read is named here, so its zeros are not taken for an empty one. *)
  }

val read : config:Workspace.config -> keeper:string -> t
(** Reads the stores, the retrieval sidecar, the commit journal and the
    decision log in one pool job. Nothing it computes is stored. *)

val dashboard_surface : string
(** The route an answer names as its own. *)

val to_json : t -> Yojson.Safe.t
