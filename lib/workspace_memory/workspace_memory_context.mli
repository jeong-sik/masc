(** One captured workspace inventory shared by HTTP observation and the curator.
    Each store is read independently. Stored file bindings are not revalidated.
    Missing and unreadable stores remain explicit gaps. *)
type t

(** What one read of one store saw. [Missing] is a store with no file, which
    the store reads as fresh empty state. *)
type 'snapshot observation = Missing | Unavailable of string | Available of 'snapshot

(** An ordinary fact an answer merged or revised into a fact the ordinary
    snapshot holds now. [into] is that fact's memory id. *)
type absorbed = { earlier : Keeper_memory_os_types.fact; into : string }

(** The ordinary facts that left the Keeper's Memory and still bear on the
    shared ledger (RFC shared-ledger-keeps-support-through-molt-and-revise
    §3.1, §3.2), read from its commit log against its snapshot. A fact the
    snapshot holds again is in neither list. *)
type departures =
  { molted : Keeper_memory_os_types.fact list  (** Left by molt. *)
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

val collect : base_path:string -> (t, string) result
val keepers : t -> keeper list
(** Every discovered Keeper, in discovery order. *)

val fingerprint : t -> string
(** Compute the stable identity from the captured inventory, excluding
    observation time. Uses only its immutable snapshots; does not reread stores.
    Collection and HTTP observation do not compute this identity. *)

(** The inventory {!http_json} writes, before it becomes JSON. [generated_at] is
    the capture time, or the time of the failure when discovery failed. *)
type view =
  { generated_at : float
  ; discovery : (keeper list, string) result
  }

val observe : base_path:string -> view
val http_json : base_path:string -> Yojson.Safe.t
