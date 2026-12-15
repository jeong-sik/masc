(** Live operator input for one attached call. Only a local id and the
    validated form travel through the dashboard. The original caller owns
    the connection and continuation throughout the wait. *)

type host

val host :
  clock:[> float Eio.Time.clock_ty ] Eio.Resource.t ->
  base_path:string -> keeper:string -> provider:Keeper_oauth_provider.t ->
  account:Keeper_oauth_account.t -> tool:string -> arguments:Yojson.Safe.t ->
  declared:(unit -> bool) -> host option
(** Capture the Keeper principal before the first attempt. An unregistered
    Keeper cannot open a form. [declared] checks the original provider. *)

val bind : host -> current:(unit -> bool) -> Mcp_client_input.handler
(** Bind after any credential renewal. [current] verifies the actual
    attachment used on this attempt. *)

val visible : base_path:string -> caller:Keeper_access.caller -> Yojson.Safe.t list
(** Only callers with private mutation authority for the exact owner can
    see or answer a request. A missing item does not grant any permission. *)

type result = Recorded | Invalid | Unavailable
val answer :
  base_path:string -> caller:Keeper_access.caller -> id:string ->
  response:Yojson.Safe.t -> result
(** [Recorded] means one waiting caller received an explicit answer.
    It is not evidence that the subsequent tool request succeeded.
    [Unavailable] includes foreign, expired and already answered ids. *)
