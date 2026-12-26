(** How many rows the list of the open Knowledge tab shows at once. *)

val artifact_columns : Masc_tui_ui.Table.column list

val shown : Model.t -> int
(** A selection moves its list by this many. An estimate in the Memory tab. The
    Studio has no list. *)
