(** What an app answers for an attribute, taken as the kind that it should be.
    One that answers with another kind has said nothing. *)

open Mac_apps.Mac_port

val text : _ value -> string option
val number : _ value -> float option
val flag : _ value -> bool option
val span : _ value -> (int * int) option
val element : 'element value -> 'element option

val elements : 'element value -> 'element list
(** Those in a list. *)

val frame : place:_ value -> extent:_ value -> frame option

val only : ('element value -> 'kind option) -> ('element value list, trouble) result -> 'kind option
(** The answer to a question about a single attribute. *)
