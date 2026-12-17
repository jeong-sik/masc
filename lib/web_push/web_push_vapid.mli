(** The server's VAPID key and the [Authorization] header it signs for a push
    service (RFC 8292). *)

type key
(** A P-256 signing key. *)

val generate : unit -> key

val of_private_octets : string -> (key, Mirage_crypto_ec.error) result

val private_octets : key -> string

val public_octets : key -> string
(** The 65-octet uncompressed point. *)

val application_server_key : key -> string
(** {!public_octets} in base64url: the browser's [applicationServerKey]. *)

val key_id : key -> string
(** The SHA-256 of {!public_octets} in base64url. Two keys share it only when
    they are the same key. *)

type audience
(** The origin of a push service: [https], the host, and a port other than
    443. RFC 8292 section 2 puts it in the token's [aud]. *)

type audience_error =
  | Not_https of string option  (** the endpoint's scheme *)
  | Missing_host
  | Port_out_of_range of int  (** not 1 to 65535 *)

val audience_of_endpoint : Uri.t -> (audience, audience_error) result

val audience_to_string : audience -> string

val audience_error_to_string : audience_error -> string

val subject : string
(** The token's [sub]: the project's address. Apple refuses a token whose
    [sub] is not a URL or a [mailto:] address. *)

val token_lifetime_seconds : int
(** 12 hours. RFC 8292 section 2 allows at most 24. *)

type authorization =
  { header : string  (** [vapid t=<token>, k=<application server key>] *)
  ; expires_at : int  (** the token's [exp], in Unix seconds *)
  }

val authorization : key -> audience:audience -> now:float -> authorization
(** A token signed with ES256 that expires {!token_lifetime_seconds} after
    [now] (Unix seconds). *)
