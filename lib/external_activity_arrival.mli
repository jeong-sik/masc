(** How often a webhook in the activity list has come so far, and which event
    it is. The list keeps this itself, so a row says the same after the webhook
    inbox has removed the webhook. This table is written in the activity
    transaction and pruned by the same foreign key. *)

type t = {
  count : int;  (** The number of the latest arrival. The first one is 1. *)
  last_at : float;
  occurrence : (string * Yojson.Safe.t) list;
      (** The name of the event, as {!Lane_webhook_activity.occurrence} shows
          it. It holds nothing else from the body or the headers. *)
}

val table : string
(** The optional table to look for when reading a receipt page. *)

val ddl : string

val record : string
(** Writes one arrival. Of two, the one with the higher number stays. *)

val bindings : event_key:string -> t -> Sqlite3.Data.t list
(** The values for {!record}. *)

val columns : present:bool -> string
(** Three more columns for the visible activity query. *)

val of_row : Sqlite3.stmt -> int -> (t option, string) result
(** What {!columns} read, from the given column on. [None] for a row that was
    written without it. *)

val to_json : first_at:float -> t -> Yojson.Safe.t
