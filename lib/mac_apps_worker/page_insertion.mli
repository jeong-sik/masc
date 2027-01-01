(** The expected effect of typing in a web field, with the text before
    and after the selection left intact. *)
type t

val expect :
  before:string -> selected:string option -> range:(int * int) option -> text:string -> t option
(** Accessibility ranges count UTF-16 code units. An unreadable selection
    or a range inside a surrogate pair gives no prediction. Some rich
    fields omit paragraph breaks from the length of a full selection. *)

val confirmed : t -> string -> bool
(** The value must have changed and now show the expected contents. *)
