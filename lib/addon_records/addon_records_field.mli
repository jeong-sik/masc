(** Strict readers of a logged value. Each refusal is a [`Log_error] that
    names [label], in the words the 0.6.x Python quiz worker used, so an
    event codec built on them refuses a line the way that worker did. *)

type fields = (string * Yojson.Safe.t) list

val exact : Yojson.Safe.t -> string list -> string -> (fields, [> Addon_records_errors.log_error ]) result
(** The object's fields when it names exactly [keys]. Refused: not an
    object (["<label> must be an object"]), a key named twice, an unknown
    key (["<label> has unknown field k"], the first in code point order),
    a missing key (["<label> is missing k"]). *)

val get : fields -> string -> Yojson.Safe.t
(** The value of a key, [`Null] when absent (Python's [dict.get]). *)

val text : Yojson.Safe.t -> string -> (string, [> Addon_records_errors.log_error ]) result
(** A string that Python's [strip()] does not empty. *)

val count : Yojson.Safe.t -> string -> (int, [> Addon_records_errors.log_error ]) result
(** An integer of at least 1. A boolean is not one. An integer past the
    63-bit range is refused, where Python took any size. *)

val index : Yojson.Safe.t -> string -> (int, [> Addon_records_errors.log_error ]) result
(** An integer of at least 0, as {!count}. *)

val number : Yojson.Safe.t -> string -> (float, [> Addon_records_errors.log_error ]) result
(** An integer or a float, as a float. NaN and booleans are refused;
    an infinity is kept, as Python kept it. *)

val texts : Yojson.Safe.t -> string -> (string list, [> Addon_records_errors.log_error ]) result
(** An array of {!text}s, each refused under [label]. *)
