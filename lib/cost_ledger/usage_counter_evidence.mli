(** Validation claims attached to a single usage observation. Valid
    numbers alone cannot establish that the producer attested to them. *)
type t = Not_assessed | Trusted | Missing | Partial | Untrusted of string list

val declaration : (string * Yojson.Safe.t) list -> t
(** Read the explicit trust and anomaly fields, including contradictory
    or repeated claims. *)

val read : reported:bool -> (string * Yojson.Safe.t) list -> t
(** Validate the producer's claim against the reported counters. Invalid
    readings remain available for diagnosis, without a positive verdict. *)

val permits_counters : t -> bool
(** No explicit denial. Each consumer still needs the counters it uses. *)

val label : t -> string option
val reasons : t -> string list
