(** Base64url without padding: how Web Push writes keys, salts and the VAPID
    token (RFC 8291 section 3.2, RFC 8292 section 3.2). *)

val encode : string -> string

val decode : string -> (string, string) result
(** [Error] carries the decoder's message. *)
