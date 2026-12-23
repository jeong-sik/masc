(** What the windows that open over the Models screen are made of. *)

open Masc_tui_core
open Masc_tui_protocol
open Masc_tui_store

type t = {
  head : Screen_models_text.t list;
  items : Screen_models_text.t list;  (** What the cursor moves over. *)
  cursor : int option;
  foot : Screen_models_text.t list;
}

val title : Screen_models_line.view -> Say.t -> Screen_models_text.t

val written :
  ?label:string ->
  ?is_here:bool ->
  Screen_models_line.view ->
  hint:string ->
  string ->
  Screen_models_text.t
(** A line that is being written, or that can be when [is_here] is false.
    [hint] stands there while it is empty. *)

val choices :
  Screen_models_line.view ->
  label:string ->
  chosen:'a ->
  ('a * string) list ->
  Screen_models_text.t
(** All of them when they fit, and else the chosen one with its place. *)

val sentences :
  Screen_models_line.view -> most:int -> Models_sentence.t list -> Screen_models_text.t list
(** Each starts a line, and there are at most [most] lines. A sentence that no
    longer fits ends in an ellipsis, and those after it are left out. *)

val orders : Screen_models_line.view -> Wire_models.order list -> Screen_models_text.t list
(** Each order with its models and the Keepers that walk it. *)
