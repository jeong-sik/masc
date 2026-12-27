(** A correction writes a label for one submission. An indirect shortcut can
    use a known review request, or a unique submission in a complete sample. *)
type t = Selected of string | No_match | Choose_submission | Refresh

val resolve : Model.t -> t
