(** The claims that tie an ID token to one login or one link, checked the same
    way for every provider: who issued it, for which client, and for which
    nonce. {!Oidc_google} and {!Oidc_slack} read the claims of their own
    provider after these. *)

(** The constructors are listed in the order the checks run. *)
type error =
  | Issuer_differs  (** [iss] is missing, not a string, or another value. *)
  | Audience_is_a_list
      (** An installation asks for tokens with its own client ID only, so a
          token for several audiences was not issued for it. *)
  | Audience_not_this_client  (** [aud] is missing, not a string, or another client ID. *)
  | Nonce_differs  (** [nonce] is missing, not a string, or another value. *)

(** [provider] is the name of the provider, and [flow] is what the nonce
    belongs to: a login or a link. *)
val error_to_string : provider:string -> flow:string -> error -> string

(** The first failed check is the result. *)
val verify
  :  is_issuer:(string -> bool)
  -> client_id:string
  -> nonce:string
  -> Yojson.Safe.t
  -> (unit, error) result
