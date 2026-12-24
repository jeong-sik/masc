(** What the worker answers with: JSON in which some lists are shown a part at
    a time. *)

type window = {
  rows : Yojson.Safe.t list;  (** The rows from [offset] on. *)
  offset : int;
  total : int;  (** How many rows the whole list has. *)
}

type t =
  | Value of Yojson.Safe.t
  | Window of window
  | Object of (string * t) list

val rows_per_page : int
val notes_per_page : int

val to_json : t -> Yojson.Safe.t
(** A window is [{total, offset, next_offset, items}]. [next_offset] is null
    once no row is left. *)

val field : string -> t -> Yojson.Safe.t option

val of_json : row:(unit -> (Yojson.Safe.t, string) result) -> Yojson.Safe.t -> (t, string) result
(** Reads what the music programs answer. They write a list that is long as its
    number of rows, and then send the rows: [row] takes the next one. *)

val windows : t -> window list
(** From the first to the last. *)

val without_rows : t -> t
(** Every window empty, and its cursors as wide as they can be. *)

val shorter : int list -> t -> t
(** Of each window that many rows, in the order of {!windows}. *)
