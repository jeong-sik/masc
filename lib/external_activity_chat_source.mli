(** Where the message behind a Keeper's Discord or Slack activity row can be
    read again. Only identifiers are kept. The text stays in the Keeper's own
    record, so deleting that record removes it from the timeline as well. *)

type t =
  | Attention of { event_id : string }
      (** The Keeper's external-attention item for an inbound message. *)
  | Operation_reply of { operation_id : string; turn_ref : string }
      (** The answer the operation wrote once to the Keeper's conversation,
          from the turn whose answer the channel received. *)
  | Posted_message of { message_id : string }
      (** The conversation row that holds the text of a post or of a fork's
          reply. A post writes it after the send; a fork's reply, when it
          joins the Keeper's transcript. *)

val valid : t -> bool
(** Identifiers are non-empty. *)

val ddl : string
(** Creates the reference table on the first write that carries a source. It
    sits beside the activity table and never changes an existing row. The
    table's shape is its own: the activity table's [user_version] stays as it
    is, so an older binary keeps the store. *)

val count_table : string
(** Counts the reference table: 0 before the first sourced write, then 1. *)

val insert : string

val bindings : event_key:string -> t -> Sqlite3.Data.t list
(** The values for {!insert}, ending with the new activity row's key. *)

val select : int -> string
(** Reads the sources of that many activity ids, with the id in column 0. *)

val of_row : Sqlite3.stmt -> t option
(** The source in a {!select} row. [None] for a row {!ddl} does not admit. *)
