(** Strict readers for the patchbay engine state file
    ([<config_root>/patchbay-state.json]).

    Every reader names where it is ([ctx]) in its error, refuses a value of
    the wrong JSON kind, and never puts a default in place of a missing or
    unknown field. *)

val ( let* ) : ('a, 'e) result -> ('a -> ('b, 'e) result) -> ('b, 'e) result
val ( let+ ) : ('a, 'e) result -> ('a -> 'b) -> ('b, 'e) result

type fields = (string * Yojson.Safe.t) list

val expect_assoc : ctx:string -> Yojson.Safe.t -> (fields, string) result
val expect_list : ctx:string -> Yojson.Safe.t -> (Yojson.Safe.t list, string) result
val expect_string : ctx:string -> Yojson.Safe.t -> (string, string) result

val expect_string_opt :
  ctx:string -> Yojson.Safe.t -> (string option, string) result
(** [null] reads as [None]. *)

val is_blank : string -> bool

val check_allowed_fields :
  ctx:string -> allowed:string list -> fields -> (unit, string) result
(** Refuses a duplicate field and a field outside [allowed]. *)

val require_field : ctx:string -> fields -> string -> (Yojson.Safe.t, string) result
val require_string : ctx:string -> fields -> string -> (string, string) result

val require_non_blank_string :
  ctx:string -> fields -> string -> (string, string) result

val require_non_blank_string_opt :
  ctx:string -> fields -> string -> (string option, string) result
(** The field must be present: [null] reads as [None], a blank string is an
    error. *)

val require_int : ctx:string -> fields -> string -> (int, string) result
val require_bool : ctx:string -> fields -> string -> (bool, string) result

val require_float_opt : ctx:string -> fields -> string -> (float option, string) result
(** The field must be present: [null] reads as [None]; a number must be
    finite. *)

val require_list : ctx:string -> fields -> string -> (Yojson.Safe.t list, string) result

val require_patch_id : ctx:string -> fields -> string -> (string, string) result
(** A patch id {!Patchbay_toml.validate_patch_id} accepts. *)

val require_slug :
  ctx:string -> fields -> string -> (Patchbay_first_class.slug, string) result

val require_sha256_hex : ctx:string -> fields -> string -> (string, string) result
(** 64 lowercase hex characters, the form every patchbay digest takes. *)

val map_result_indexed :
  (int -> 'a -> ('b, string) result) -> 'a list -> ('b list, string) result
(** Stops at the first error, passing each item its position. *)
