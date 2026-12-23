(** The fields of a stored draft or discussion record. A reader takes the
    fields of the object and names the field in its error. *)

val string : string -> (string * Yojson.Safe.t) list -> (string, string) result
val int : string -> (string * Yojson.Safe.t) list -> (int, string) result

val string_or_null : string -> (string * Yojson.Safe.t) list -> (string option, string) result
(** [None] for an omitted field too. *)

val int_or_null : string -> (string * Yojson.Safe.t) list -> (int option, string) result
(** [None] for an omitted field too. *)
