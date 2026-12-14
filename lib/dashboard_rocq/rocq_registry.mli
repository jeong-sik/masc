(** Ordered input to the compiler and to the read-only dashboard. All
    exposed paths are relative and use the verifier's restricted alphabet. *)
type suite = private
  { name : string
  ; namespace : string
  ; proof : string
  ; extraction : string
  ; listed : int
  }

val of_fields :
  name:string -> namespace:string -> proof:string -> extraction:string ->
  listed:int -> (suite, unit) result
(** Apply the same rules to GraphQL rows as to TSV. The proof directory
    must name this suite and both paths must be canonical. *)

val unique : suite list -> bool
(** Suite names, namespaces and extraction basenames must be distinct. *)

val descriptor : suite -> string Verification_report_laws.descriptor
val count_limit : int
val valid_closed : suite -> int -> bool
(** Check the closure count against the suite and the GraphQL integer bound. *)

val decode : string -> (suite list, unit) result
(** Reject duplicate directories, namespaces or extraction modules and
    records that do not have six tab-separated fields. *)

val registry_path : string
val control_files : string list
(** The registry and verifier programs included in every manifest. *)

val manifest : suite list -> string list -> (string list, unit) result
(** Require a two-way match against the observed [.v] and extracted
    [*_laws.ml] and [*_laws.mli] files. Returns all verifier inputs,
    including the registry and verifier scripts, in byte order. *)
