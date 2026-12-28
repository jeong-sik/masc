(** The private draft-to-renderer input. Literal text is a string. A formatted
    paragraph or cell is a list of runs whose concatenation is the display
    text. List markers and attachment names are always literal. *)
val encode : ?prefix:string -> ?suffix:string -> string -> Yojson.Safe.t
