(** The lines of the Models screen, and which of them a person can stand on. *)

open Masc_tui_core
open Masc_tui_protocol
open Masc_tui_store

type view = {
  settings : Wire_models.t;
  folds : Models_rows.folds;
  refused : (Models_rows.t * Say.t) list;
      (** What the server said of a change that was not saved, at its line. *)
  clock : Models_words.clock;
  lang : Say.lang;
  width : int;
  airy : bool;  (** There is room for an empty line between two things. *)
}

type line = {
  row : Models_rows.t option;  (** [None] for a line nobody can stand on. *)
  text : Screen_models_text.t;
}

val margin : int
(** Before every line: the selection rail stands there. *)

val number_width : int
val indent : int
(** Where the text after a number starts. *)

val is_wide : view -> bool
(** There is room for more than the line needs to say. *)

val say : view -> ko:string -> en:string -> string

val column : least:int -> most:int -> string list -> int
(** A width that fits what is there, inside bounds that keep the line whole. *)

val title :
  ?row:Models_rows.t ->
  ?right:Screen_models_text.piece list ->
  view ->
  ko:string ->
  en:string ->
  about:(string * string) list ->
  line list
(** Of a part of the screen, with what it is: sentences in Korean and in English.
    They stand below when there is no room for them beside the name. *)

val shorter : 'a list -> 'a list list
(** The list, then without its last item, and so on down to one. *)

val roomiest :
  view ->
  ?right:Screen_models_text.piece list ->
  Screen_models_text.piece list ->
  Screen_models_text.piece list list ->
  Screen_models_text.t
(** The line with the first of these after it that leaves it whole, or with
    none of them. *)

val selectable : view -> Models_rows.t -> Screen_models_text.t -> line list
(** The line, and under it what the server refused there. *)

val note : view -> Say.t -> line list
(** Under a line, in as many lines as it needs. *)

val fold :
  view ->
  Models_rows.t ->
  is_open:bool ->
  open_:string ->
  closed:string ->
  holds:string list ->
  line list
(** While it is closed, the names of what it holds follow. *)

val spaced : view -> line list list -> line list
(** With an empty line between them when there is room. *)

val between : view -> line list
