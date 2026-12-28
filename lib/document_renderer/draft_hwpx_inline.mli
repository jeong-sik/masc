(** The private draft-to-renderer input. Literal text is a string. A formatted
    paragraph or cell carries its runs and one address per link. The runs
    determine the display text. List markers and filenames stay literal. *)
val encode : ?prefix:string -> ?suffix:string -> string -> Yojson.Safe.t
