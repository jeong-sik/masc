(** HTTP header fields and the names that go in them. *)

val values : string -> (string * string) list -> string list
(** Every value under that name, in order. Names are compared without regard
    to case, as HTTP compares them. *)

val value : string -> (string * string) list -> string option
(** The first of {!values}. *)

val is_token : string -> bool
(** RFC 9110 section 5.6.2 [token]: one or more of the characters a field name
    or a word in a value may use without quoting. *)

val is_media_type_name : string -> bool
(** RFC 6838 section 4.2 [restricted-name], the type or the subtype of a media
    type: a letter or digit, then up to 126 of letters, digits and
    ["!#$&-^_.+"]. No such name can end a header line. *)
