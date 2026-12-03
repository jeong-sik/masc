(** PKCE S256 code challenge (RFC 7636 section 4.2) for the login and Keeper
    OAuth flows this server runs as a client. *)

val s256 : string -> string
(** [s256 verifier] is the unpadded base64url encoding of the SHA-256 digest
    of [verifier]. *)
