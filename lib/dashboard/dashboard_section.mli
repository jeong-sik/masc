(** Text sections shared by the full dashboard and the tool's byte budget. *)
type t = { title : string; content : string list; empty_msg : string }

val format : min_border_length:int -> t -> string

val tasks : ?max_rows:int -> pending_more:int -> string list -> t
(** Count rows removed by the row limit and the earlier pending limit together. *)

val render_with_tasks :
  min_border_length:int ->
  ?max_bytes:int ->
  ?empty_tasks:string ->
  before:string list ->
  after:string list ->
  pending_more:int ->
  string list ->
  string
(** Fit the longest prefix of task rows between the other rendered sections.
    Count the actual bytes of indentation, separators, borders and the omission
    notice. Keep the fixed sections and notice even if they alone exceed the budget. *)
