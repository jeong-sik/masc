(** Caller-owned admission of individual native generation POSTs. Each claim
    runs after connection setup and before the first upstream write. *)
type refusal = At_capacity | Denied of string | Unavailable of string
type settlement = evidence:string -> (unit, string) result
type authority

val authority : identity:string -> claim:(request_sha256:string -> (settlement, refusal) result) -> authority
val identity : authority -> string

type attempt
val prepare : authority option -> url:string -> headers:(string * string) list ->
  body_sha256:Agent_core_sha256.t -> attempt option
(** Fingerprints the exact target, ordered application headers, and request
    body hash using length-prefixed fields. The authority receives only the
    digest. Unconfigured calls do no extra hashing. *)
val claim : attempt -> (unit, refusal) result
(** Each attempt can present a fresh grant exactly once. *)
val terminal : attempt option -> evidence:string -> unit
(** Called only by the provider codec after it has read the upstream terminal.
    A failed settlement leaves the authority occupied and preserves the
    model response. The settlement implementation owns durable recovery. *)
