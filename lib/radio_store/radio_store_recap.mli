(** On-air panel activity during one slot. Read all related reports in
    the caller's existing station snapshot. *)

type scope = Handover | Live of float
type pair = private {
  item : Radio_store_ask.kept;
  question : Radio_panel_laws.piece;
  answer : Radio_panel_laws.piece;
}
type t

val read :
  Radio_store_database.t -> channel:string -> first:int -> past:int ->
  programme:string option -> scope:scope -> (t, string) result
(** The slot runs from [first] up to but excluding [past], in whole seconds. A named programme carries
    a previous question only when a reply or a decision falls in this
    interval. [Live now] retains historical counts across channel stops
    and excludes closed conversations from [latest]. *)

val latest : t -> pair option
val exchange : pair -> Yojson.Safe.t
val json : t -> Yojson.Safe.t
