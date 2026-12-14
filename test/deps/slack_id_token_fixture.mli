(** Slack, as a test plays it: ID tokens signed with an RSA key made for
    the run, and the JWKS that verifies them. No network. *)

(** The JWKS of the key of the run, as Slack's keys endpoint answers it. *)
val jwks : unit -> string

(** An RS256 JWT of [claims], signed with the key of the run. *)
val sign : (string * Yojson.Safe.t) list -> string
