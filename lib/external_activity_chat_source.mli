(** Where the message behind a Keeper's Discord or Slack activity row can be
    read again. Only identifiers are kept. The text stays in the Keeper's own
    record, so deleting that record removes it from the timeline as well. *)

type t =
  | Attention of { event_id : string }
      (** The Keeper's external-attention item for an inbound message. *)
  | Reply_span of { operation_id : string; first_seq : int; last_seq : int }
      (** The operation journal events of one reply, both bounds inclusive. *)
  | Tool_call of { execution_id : string }
      (** The settled tool call that posted the message. *)

val valid : t -> bool
(** Identifiers are non-empty and a reply's span is ordered. *)

val ddl : string
(** Creates the reference table on the first write that carries a source.
    It sits beside the activity table and never changes an existing row. *)

val insert : string

val bindings : event_key:string -> t -> Sqlite3.Data.t list
(** The values for {!insert}, ending with the new activity row's key. *)

val select : int -> string
(** Reads the sources of that many activity ids, with the id in column 0. *)

val of_row : Sqlite3.stmt -> t option
(** The source in a {!select} row. [None] for a row {!ddl} does not admit. *)
