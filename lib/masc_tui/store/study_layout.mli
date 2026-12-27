(** Shared geometry and reading order of an answer sheet. *)
open Masc_tui_core

type line = Heading | Prompt | Text | Caption | Status of Theme.status_token
type t = {
  title : string;
  badge : string option;
  hint : string;
  content : Rect.t;
  visible : (line * string) list;
  max_scroll : int;
  offset : int;
}

val modal_rect : rect:Rect.t -> Rect.t
val layout : modal_rect:Rect.t -> Model.t -> t
val for_viewport : Model.t -> t
