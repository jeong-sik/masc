(** Choosing a model, as lines: the search, what it leaves, and what else is
    chosen with the model. *)

open Masc_tui_store

type sheet = {
  head : Screen_models_text.t list;
  items : Screen_models_text.t list;  (** What the cursor moves over. *)
  cursor : int option;
  foot : Screen_models_text.t list;
}

val sheet : Screen_models_line.view -> Models_choice.t -> sheet

val written : Screen_models_line.view -> hint:string -> string -> Screen_models_text.t
(** A line that is being written. [hint] stands there while it is empty. *)
