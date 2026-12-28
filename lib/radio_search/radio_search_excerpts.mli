(** Plain text sections as returned by the MediaWiki extracts service. *)

val length : string -> int
(** Number of Unicode scalar values in UTF-8 text. *)

val opening : string -> string
(** At most 420 characters from the first paragraph. *)

val sections : string -> Radio_store.Credits.section list * string list
(** At most 1,200 characters per section and 7,000 in total. Retain
    the heading path of each section omitted for lack of space. *)
