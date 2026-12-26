(** Keeper names and UTF-8 repair. *)

(* ── Name validation ────────────────────────────────────────── *)

val validate_name : string -> bool
(** Whether {!Keeper_id.Keeper_name.of_string} accepts the name. *)
val invalid_name_error : string -> string
(** Canonical explanation for a value rejected by {!validate_name}. *)

(* ── UTF-8 string processing ────────────────────────────────── *)

val utf8_repair_string : string -> string

