(** Registering this installation as a client, when the authorization server
    lets a client register itself (RFC 7591).

    Each dynamic login registers a new client for the current callback.
    [client_name] is display metadata. The server issues the client id and
    the user chooses an account and grants access at consent. *)

type error =
  | Transport of string
  | Refused of { status : int; body : string }
      (** the server answered and declined. The body is kept: a server that
          refuses a redirect URI says so there, and that is the one thing an
          operator can act on. *)
  | Malformed of string

val error_to_string : error -> string

type registered = {
  client_id : string;
  client_secret : string option;
      (** What the server handed back beside the id, when it handed one back.

          Most servers register a public client. Some answer with a secret
          anyway, and then it is not optional
          decoration: their token endpoint refuses a redemption without it.
          Measured 2026-08-27 -- monday.com returns one; Vercel and Hugging
          Face echo [none] and return nothing, even though neither lists
          [none] among the methods its metadata says it supports. Which it
          is cannot be read off the metadata, only off this answer. *)
  secret_expires_at : float option;
      (** Unix seconds at which [client_secret] lapses, [Some 0.] for a
          secret the server says never does, and [None] both for a public
          client and for a server that issued a secret without the field RFC
          7591 section 3.2.1 requires beside it. In the last case the server
          stated no deadline, and its own answer to a renewal decides -- see
          {!Keeper_oauth_client_store.secret_expired}. *)
  issued_at : float;  (** unix seconds, as the server dated it *)
}

(** How registration reaches the server. Injected so the request this builds
    and the answer it reads can be exercised against a recorded response. *)
type post =
  url:string -> headers:(string * string) list -> body:string ->
  (int * string, string) result

val http_post :
  clock:[> float Eio.Time.clock_ty ] Eio.Resource.t -> timeout_sec:float -> post
(** The production transport: one request bounded by [timeout_sec] on
    [clock]. The only way to register outside a test. *)

val client_metadata :
  client_name:string -> redirect_uris:string list -> (string * Yojson.Safe.t) list
(** Shared client metadata for the authorization code flow and refresh.
    The caller supplies the authentication method for this kind of client. *)

type application_type = Native | Web

val register :
  post:post ->
  oauth:Keeper_oauth_provider.oauth ->
  application_type:application_type ->
  registration_url:string ->
  client_name:string ->
  redirect_uri:string ->
  unit ->
  (registered, error) result
(** Ask for a client id.

    PKCE applies in both modes. A [client_secret_post] registration must
    issue a secret. A public registration can also return one. *)
