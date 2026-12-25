(** Which Keeper may read a declaration document that is not shared, by the
    document's exact bytes. The record is durable, and it depends on neither
    the TOML still parsing nor a live worker.
    These blocking operations run at the runtime's filesystem effect boundary. *)
type t
val read : root:string -> source_path:string -> (t option, string) result
(** What the last record says. [None] when there is no record, or the last one
    withdrew the owner. *)
val admits : t -> source_revision:Agent_core_sha256.t -> bool
(** Whether the record names these exact bytes, whoever its Keeper is. A record
    that does not was written for a document that has changed since. *)
val permits : t -> keeper:string -> source_revision:Agent_core_sha256.t -> bool
(** {!admits}, for this Keeper alone. *)
val assign : root:string -> source_path:string -> keeper:string ->
  source_revision:Agent_core_sha256.t -> (unit, string) result
(** Operator configuration authority only: [keeper] alone may read these exact
    bytes, whatever an earlier record said. *)

val revoke : root:string -> source_path:string -> (unit, string) result
(** Withdraw the owner when operator configuration becomes shared or
    operator-only. Leaves the store untouched when no ownership ledger exists. *)

val dirname : string
(** The directory declaration owners sit in below the Lane add-on store. *)
