(** The expected effect of typing in a field, with the text before
    and after the selection left intact. *)
type t

val units : string -> int
(** How far a range of macOS goes over this text: its UTF-16 code units. *)

val expect :
  page:bool -> before:string -> selected:string option -> range:(int * int) option ->
  no_children:bool -> text:string -> t option
(** Accessibility ranges count UTF-16 code units. An unreadable selection
    or a range inside a surrogate pair gives no prediction. Native selections
    preserve every character beyond the indicated range. Some rich
    fields omit paragraph breaks from the length of a full selection.
    [no_children] requires an explicitly empty list in the same reading
    as the value and caret. Unavailable children give no such evidence. *)

type comparison = Match | Needs_rich_text | Different

val compare_value : t -> string -> comparison
(** A page can expose a paragraph terminator when its rich editor is
    empty. Only a field confirmed as rich after typing can account for
    that terminator disappearing, or for a new one appearing. A value can
    match that was there before, too, as when a text replaces the same one. *)

val has_changed : t -> string -> bool
(** Since before the input. *)
