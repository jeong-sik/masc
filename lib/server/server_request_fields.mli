(** Required fields of a dashboard request body whose object is already open.
    An [Error] is the text the answer carries. *)

type fields = (string * Yojson.Safe.t) list

val member : string -> fields -> (Yojson.Safe.t, string) result
(** ["missing field: <name>"] when it is absent. *)

val string : string -> fields -> (string, string) result
(** ["<name> must be a string"] for any other kind. *)

val trimmed_string : string -> fields -> (string, string) result
(** ["<name> must be non-empty and trimmed"] for an empty string or one with
    space around it. *)
