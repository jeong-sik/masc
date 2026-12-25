(** The form fields whose value the arrow keys pick instead of moving the
    cursor. *)

val step :
  delta:int ->
  Model.t ->
  Model.inline_modal_state ->
  Model.inline_modal_state option
(** The form with the choice [delta] places on. [None] when the active field is
    typed, or holds a typed value that is not one of its choices. *)
