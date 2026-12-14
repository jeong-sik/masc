(** Strict JSON reading for the patchbay's stored shapes, and the stored form
    of a trigger envelope.

    Every reader answers [Error] with the path of the value it could not
    take. A field nobody named, a field named twice and a value of another
    JSON kind are all errors: a stored shape is read whole or not at all. *)

val ( let* ) : ('a, 'e) result -> ('a -> ('b, 'e) result) -> ('b, 'e) result
val ( let+ ) : ('a, 'e) result -> ('a -> 'b) -> ('b, 'e) result

val json_kind : Yojson.Safe.t -> string
(** The JSON kind's name, for an error message. *)

val expect_json_assoc :
  ctx:string -> Yojson.Safe.t -> ((string * Yojson.Safe.t) list, string) result

val expect_json_list :
  ctx:string -> Yojson.Safe.t -> (Yojson.Safe.t list, string) result

val expect_json_string : ctx:string -> Yojson.Safe.t -> (string, string) result

val expect_json_string_opt :
  ctx:string -> Yojson.Safe.t -> (string option, string) result

val expect_json_int : ctx:string -> Yojson.Safe.t -> (int, string) result

val expect_json_float_opt :
  ctx:string -> Yojson.Safe.t -> (float option, string) result
(** [null], a finite float or an int. *)

val check_allowed_fields :
  ctx:string -> allowed:string list -> (string * 'a) list -> (unit, string) result
(** An error for a field outside [allowed] and for a field named twice. *)

val require_field :
  ctx:string -> (string * 'a) list -> string -> ('a, string) result

val is_blank : string -> bool

val require_string :
  ctx:string -> (string * Yojson.Safe.t) list -> string -> (string, string) result

val require_non_blank_string :
  ctx:string -> (string * Yojson.Safe.t) list -> string -> (string, string) result

val require_non_blank_string_opt :
  ctx:string ->
  (string * Yojson.Safe.t) list ->
  string ->
  (string option, string) result
(** The field has to be there; [null] is [None]. *)

val require_patch_id :
  ctx:string -> (string * Yojson.Safe.t) list -> string -> (string, string) result
(** A string {!Patchbay_toml.validate_patch_id} takes. *)

val require_int :
  ctx:string -> (string * Yojson.Safe.t) list -> string -> (int, string) result

val require_float_opt :
  ctx:string ->
  (string * Yojson.Safe.t) list ->
  string ->
  (float option, string) result

val require_list :
  ctx:string ->
  (string * Yojson.Safe.t) list ->
  string ->
  (Yojson.Safe.t list, string) result

val map_result_indexed :
  (int -> 'a -> ('b, 'e) result) -> 'a list -> ('b list, 'e) result
(** Stops at the first error. *)

val payload_ref_to_yojson : Patchbay_first_class.payload_ref -> Yojson.Safe.t

val payload_ref_of_yojson :
  ctx:string -> Yojson.Safe.t -> (Patchbay_first_class.payload_ref, string) result

val envelope_to_yojson : Patchbay_signal.trigger_envelope -> Yojson.Safe.t

val envelope_of_yojson :
  ctx:string -> Yojson.Safe.t -> (Patchbay_signal.trigger_envelope, string) result
(** {!envelope_to_yojson} read back. *)
