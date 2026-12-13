(** Whole-second UTC for Memory OS. Persisted data keeps the original
    numeric Unix seconds, including fractions and legacy timestamps. *)

val valid : float -> bool
(** Admission of a newly recorded clock value. *)

val utc : float -> string option
(** The historical display precision, if expressible in RFC 3339. *)

val json : float -> Yojson.Safe.t
(** The displayed UTC string, or JSON null for an unrepresentable date. *)

val label : float -> string
(** A prompt has no JSON null and marks an unavailable date explicitly. *)
