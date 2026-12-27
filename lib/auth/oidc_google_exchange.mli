(* Turns the code of a Google callback into the identity
   of a person. It sends the client secret, and the keys it keeps decide which
   signatures are believed. *)

(** The exchange with Google of a login (design 5.2, plan C2a-3): the
    discovery document, the authorization request, the token exchange, and
    the keys that check the ID token.

    The ID token comes only from the answer of the token endpoint, which the
    server reads itself. A token from the browser is never read, so the key ID
    of a token that is checked is one that Google wrote, and nobody outside
    can make the keys be fetched again.

    The transport is a pair of functions ({!Login_transport}), so this module
    does no I/O of its own and the tests answer for Google. The discovery
    document and the JWKS are read with no headers. The server transport
    of plan C3 is to make the calls with the shared HTTP client, bounded by
    {!Login_transport.max_answer_bytes} and a timeout. *)

(** The addresses that the discovery document gives, each an [https] URL with
    a host and no query or fragment. *)
type endpoints = private
  { authorization_endpoint : string
  ; token_endpoint : string
  ; jwks_uri : string
  }

(** The discovery document and the JWKS that were read, each kept as long as
    its [Cache-Control] allows. Reads and writes take a lock; the fetches run
    outside it. *)
type cache

val cache : unit -> cache

(** How long an answer with these headers may be kept: the [max-age] of
    [Cache-Control] in milliseconds. [None] when there is no such header,
    when it has [no-store] or [no-cache], or when [max-age] is not a whole
    number of seconds written as digits (RFC 9111 section 5.2). *)
val cache_lifetime_ms : (string * string) list -> int option

(** The [error] member of a refused token request (RFC 6749 section 5.2), read
    here so that nobody after this module compares its text. *)
type token_error =
  | Invalid_client
      (** Google does not take the client ID or the client secret of this
          server, whatever the code is. *)
  | Invalid_grant  (** The code of this visit is not valid. *)
  | Other_token_error of string  (** Another value, as Google wrote it, for the log. *)

type error =
  | Discovery_unavailable of string  (** The transport failed, or the status was not 200. *)
  | Discovery_malformed of string
      (** Not a JSON object, or the named member is missing, is not an
          [https] URL, or ([issuer]) is not Google. *)
  | Token_unavailable of string  (** The transport failed. *)
  | Token_refused of
      { status : int
      ; error : token_error option  (** [None] when the answer has no [error] string. *)
      }
      (** The status of the answer to the token request was not 200. *)
  | Token_answer_malformed
      (** Status 200, and no [id_token] string of at most
          {!Login_transport.max_answer_bytes}. *)
  | Keys_unavailable of string  (** The transport failed, or the status was not 200. *)
  | Signature_refused of Oidc_id_token_signature.error
  | Claims_refused of Oidc_google.error

(** For the server log. The text of {!Invalid_client} names the login client,
    because the code of the visit has nothing to do with it. *)
val error_to_string : error -> string

(** The endpoints, from the cache while it is fresh at [now_ms] and from
    {!Oidc_google.discovery_url} otherwise. *)
val endpoints : get:Login_transport.get -> cache -> now_ms:int -> (endpoints, error) result

(** Where the start of a login sends the browser: the authorization endpoint
    with [response_type=code], the client ID, the redirect URI, [scope=openid],
    the state, the nonce, and the S256 challenge of the transaction. Only
    [openid] is asked for: the identity is [sub], and an email is not an
    identity key (design 5.1-4). *)
val authorization_url
  :  endpoints
  -> Login_client.t
  -> Oidc_login_transaction.google Oidc_login_transaction.started
  -> string

(** The identity of the person who came back with [code]: the token exchange
    with the verifier of [taken], the signature and expiry check at [now], and
    the claim check with the nonce of [taken]. The JWKS comes from the cache
    while it is fresh at [now_ms]. If the cached JWKS has no key with the
    token's key ID, it is read once more, because Google rotates its keys; a
    JWKS read in this call is not read again. *)
val identity
  :  get:Login_transport.get
  -> post:Login_transport.post
  -> cache
  -> now:Ptime.t
  -> now_ms:int
  -> Login_client.t
  -> code:string
  -> Oidc_login_transaction.google Oidc_login_transaction.taken
  -> (Authz_external_identity.t, error) result
