(** Shared utility functions.

    Small helpers extracted from multiple modules to eliminate
    duplication.

    @stability Internal
    @since 0.93.1 *)

(** Construct a {!Error.Serialization} [JsonParseError]. *)
val json_parse_error : string -> Error.t

(** Append a single element to the end of a list. *)
val snoc : 'a list -> 'a -> 'a list

(** Concatenate two lists (alias for [@]). *)
val snoc_list : 'a list -> 'a list -> 'a list

(** Truncate string to [max_len] bytes on a UTF-8 character boundary,
    appending "..." if truncated. *)
val clip : string -> int -> string

(** Filter out empty strings from a list. *)
val filter_non_empty : string list -> string list

(** Serialize optional int to JSON: [Some n] -> [`Int n], [None] -> [`Null]. *)
val json_of_int_opt : int option -> Yojson.Safe.t

(** Serialize optional float to JSON: [Some f] -> [`Float f], [None] -> [`Null]. *)
val json_of_float_opt : float option -> Yojson.Safe.t

(** Serialize optional bool to JSON: [Some b] -> [`Bool b], [None] -> [`Null]. *)
val json_of_bool_opt : bool option -> Yojson.Safe.t

(** Serialize optional string to JSON: [Some s] -> [`String s], [None] -> [`Null]. *)
val json_of_string_opt : string option -> Yojson.Safe.t

