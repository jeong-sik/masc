(** One captured workspace inventory shared by HTTP observation and the curator.
    Each store is read independently. Stored file bindings are not revalidated.
    Missing and unreadable stores remain explicit gaps. *)
type t

(** What one read of one store saw. [Missing] is a store with no file, which
    the store reads as fresh empty state. *)
type 'snapshot observation = Missing | Unavailable of string | Available of 'snapshot

type keeper =
  { keeper_id : string
  ; ordinary : Keeper_memory_os_current.t observation
  ; source_bound : Keeper_memory_source_current.t observation
  ; molted : Keeper_memory_os_types.fact list observation
      (** The ordinary facts the Keeper's commit log last saw leave by molt
          (RFC shared-ledger-keeps-support-through-molt-and-revise §3.1). A
          fact the ordinary snapshot holds again is not here. [Unavailable]
          when the snapshot or the log could not be read. *)
  }

val collect : base_path:string -> (t, string) result
val keepers : t -> keeper list
(** Every discovered Keeper, in discovery order. *)
val fingerprint : t -> string
(** Compute the stable identity from the captured inventory, excluding
    observation time. Uses only its immutable snapshots; does not reread stores.
    Collection and HTTP observation do not compute this identity. *)
val http_json : base_path:string -> Yojson.Safe.t
