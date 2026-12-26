(** Durable v1 operation and transition identifiers. *)

(** Whether the queue snapshot gives this operation id back as it is. The
    snapshot keeps control characters as spaces and replaces broken ones, so
    another id would come back blank, or as the id of another operation, and
    either closes the whole queue of its Keeper. *)
val is_storable : string -> bool

val turn : admitted_revision:int64 -> source_ref:string -> string
val schedule : keeper_name:string -> admitted_revision:int64 -> source_ref:string -> string
val transition : Keeper_queue_operation_laws.action -> string -> string

val operation_of_transition : string -> string option
val issuer : keeper_name:string -> string -> Keeper_queue_operation_laws.issuer
val is_operator : keeper_name:string -> string -> bool
val is_retired : evicted_transition_ids:string list -> string -> bool

(** An external claim cannot take an automatic id or a known retirement,
    even across two different transition kinds. *)
val available :
  keeper_name:string -> operator_operation_id:string -> evicted_transition_ids:string list -> bool
