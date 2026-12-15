(** Transport primitives shared by webhook formats, independent of
    authentication. Form and CloudEvents decoders intentionally handle
    literal plus signs differently. *)
val valid_escapes : string -> bool
val media_type : string -> string
val parse_body : string -> (Yojson.Safe.t, string) result
