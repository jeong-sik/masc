(** Ordered input to the compiler and to the read-only dashboard. All
    exposed paths are relative and use the verifier's restricted alphabet. *)
type suite = private
  { name : string
  ; namespace : string
  ; proof : string
  ; extraction : string
  ; listed : int
  }

val decode : string -> (suite list, unit) result
(** Reject duplicate directories, namespaces or extraction modules and
    records that do not have six tab-separated fields. *)

val manifest : suite list -> string list -> (string list, unit) result
(** Require a two-way match against the observed [.v] and extracted
    [*_laws.ml] and [*_laws.mli] files. Returns all verifier inputs,
    including the registry and verifier scripts, in byte order. *)
