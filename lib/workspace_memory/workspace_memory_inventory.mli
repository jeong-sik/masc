(** Immutable observations shared by the collector and the ledger.
    The decision over a captured inventory never depends on live writers. *)

type gap_reason =
  | Snapshot_read_failed
  | History_read_failed
  | History_unreadable_entries
  | History_head_unconfirmed
  | History_sequence_unconfirmed
  | Store_mismatch
  | Writer_busy
  | Writer_changed
  | Writer_stopped
  | Writer_offline
  | Writer_not_started
  | Writer_booting
  | Writer_retired
  | Writer_snapshot_mismatch
  | Writer_history_mismatch
  | Unconfirmed

(** A read can fail several checks at once. The nonempty set of observed
    reasons may be counted across Keepers. The diagnostic text belongs
    only to the existing scoped read of this store. *)
type gap = private
  { reason : gap_reason
  ; also : gap_reason list
  ; detail : string
  }

val gap : ?also:gap_reason list -> gap_reason -> string -> gap

(** What one read of one store saw. [Missing] is a store with no file, which
    the store reads as fresh empty state. *)
type 'snapshot observation = Missing | Unavailable of gap | Available of 'snapshot

val unreadable : string -> 'a observation
(** A failure to open or decode a snapshot. *)

(** An ordinary fact an answer merged or revised into a fact the ordinary
    snapshot holds now. [into] is that fact's memory id. *)
type absorbed = { earlier : Keeper_memory_os_types.fact; into : string }

(** A complete inventory can retire an absent fact. When the
    beginning is unknown only these SHA-256 claim identities have
    positive evidence of a later exit from this Keeper. *)
type extent =
  | Full
  | Since_start of string list

(** The ordinary facts that left the Keeper's Memory and still bear on the
    shared ledger (RFC shared-ledger-keeps-support-through-molt-and-revise
    §3.1, §3.2), read from its commit log against its snapshot. A fact the
    snapshot holds again is in neither list. *)
type departures =
  { molted : Keeper_memory_os_types.fact list  (** Left by molt. *)
  ; extent : extent
  ; absorbed : absorbed list
      (** Merged or revised into a current fact. A fact a write superseded is
          not here. *)
  }

type keeper =
  { keeper_id : string
  ; ordinary : Keeper_memory_os_current.t observation
  ; source_bound : Keeper_memory_source_current.t observation
  ; departures : departures observation
      (** [Unavailable] on unreadable, incomplete or inconsistent evidence.
          A standalone snapshot can show current claims but cannot establish
          that a missing claim lost all support. *)
  }

(** A missing Keeper or file is a confirmed absence. An unavailable
    store cannot retire any support. After a cut, ordinary claims
    need positive evidence of departure scoped to this Keeper. *)
type support
type source = Ordinary_claim of string | File_claim

val support : keeper list -> support
val may_retire
  :  support
  -> keeper_id:string
  -> source:source
  -> current:bool
  -> kept:bool
  -> bool
