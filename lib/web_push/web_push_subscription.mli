(** A browser's push subscription as the server keeps it: where to send
    (RFC 8030 section 4), the keys to encrypt for (RFC 8291 section 2), who
    saved it and for which server key. *)

type endpoint
(** The push resource a browser's [PushSubscription.endpoint] names, as the
    browser wrote it. *)

val endpoint_of_string : string -> (endpoint, Web_push_vapid.audience_error) result
(** Refuses a URL that is not [https] with a host and a valid port. *)

val endpoint_to_string : endpoint -> string

val endpoint_audience : endpoint -> Web_push_vapid.audience
(** The push service's origin, for the token's [aud] and for a log line that
    must not show the endpoint. *)

val endpoint_digest : endpoint -> string
(** The SHA-256 of {!endpoint_to_string}, lowercase hex. A page computes it
    for its own subscription to find that one in a list that shows no
    endpoint. *)

type t =
  { id : string  (** made by the server when it saved the subscription *)
  ; endpoint : endpoint
  ; keys : Web_push_encryption.subscription_keys
  ; account : string  (** the user id of the person who saved it *)
  ; key_id : string  (** {!Web_push_vapid.key_id} of the server key it was made for *)
  ; saved_at : float  (** Unix seconds *)
  }
