(** Keeper names and UTF-8 repair. *)

(* ── Name validation ────────────────────────────────────────── *)

val validate_name : string -> bool
(** {!Keeper_id.Keeper_name.of_string} accepts it: a portable lowercase name
    bounded by {!Keeper_id.Keeper_name.max_length} that is not the directory
    name of a runtime store kept directly under [keepers/]
    ([Common.Keepers_root_scoped]). *)
val invalid_name_error : string -> string
(** Canonical explanation for a value rejected by {!validate_name}. *)

(* ── UTF-8 string processing ────────────────────────────────── *)

val utf8_repair_string : string -> string

