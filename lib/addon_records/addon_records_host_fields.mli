(** Fields of an object the host delivered, read as the 0.6.x Python quiz
    worker read them. Each refusal is an [`Invalid_result] that names the
    object's label and the key, in that worker's words. *)

type fields = (string * Yojson.Safe.t) list

val all : ('a -> ('b, 'e) result) -> 'a list -> ('b list, 'e) result
(** Left to right; the first refusal is returned. *)

val obj : Yojson.Safe.t -> string -> (fields, [> Addon_records_errors.invalid_result ]) result
(** An object with distinct keys. *)

val get : fields -> string -> Yojson.Safe.t
(** [`Null] when absent. *)

val string : fields -> string -> string -> (string, [> Addon_records_errors.invalid_result ]) result
(** [string fields key label] *)

val nullable_string :
  fields -> string -> string -> (string option, [> Addon_records_errors.invalid_result ]) result
(** The key must be present; its value a string or null. *)

val integer : fields -> string -> string -> (int, [> Addon_records_errors.invalid_result ]) result
(** An integer, not a boolean. One past 63 bits is refused, where Python
    took any size. *)

val number : fields -> string -> string -> (Addon_records_material.at, [> Addon_records_errors.invalid_result ]) result
(** An integer or a float, kept as the host wrote it. *)

val flag : fields -> string -> string -> (bool, [> Addon_records_errors.invalid_result ]) result
val array : fields -> string -> string -> (Yojson.Safe.t list, [> Addon_records_errors.invalid_result ]) result

val strings : fields -> string -> string -> (string list, [> Addon_records_errors.invalid_result ]) result
(** An array of strings. *)

val base64_decode : string -> string option
(** Python's [base64.b64decode(validate=True)]: the standard alphabet only,
    a length that is a multiple of 4, at most two [=] and only at the end.
    Bits past the last byte are dropped, as Python drops them. *)
