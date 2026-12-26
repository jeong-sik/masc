type 'a display = Current of 'a | Checking | Outdated | Unavailable of string | Not_read

(** Only a fresh answer with no further request in flight can supply counts. *)
val display : 'a Masc_tui_core.Observed.t -> 'a display

(** The pane and its scroll limit use the same wrapped lines. *)
val lines : width:int -> Model.t -> Detail_text.styled_line list
