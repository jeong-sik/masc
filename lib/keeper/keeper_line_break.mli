(** The characters a reader may take as a line break: LF, VT, FF, CR, NEL,
    LINE SEPARATOR and PARAGRAPH SEPARATOR. The host cuts and joins the lines
    of a Keeper's user message with this one set, so a line the host writes
    and a line a writer starts are told apart the same way everywhere. *)

val is_line_break : Uchar.t -> bool

val replace : replacement:string -> string -> string
(** [text] with each line break, CRLF counting once, replaced. Bytes that are
    not valid UTF-8 are kept as they are. *)

val lines : string -> string list
(** [text] cut at each line break, CRLF counting once. The breaks are not
    kept; [""] is [[ "" ]]. *)
