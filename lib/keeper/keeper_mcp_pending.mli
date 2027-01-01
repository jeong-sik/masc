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

val visible : base_path:string -> authorize:(keeper:string -> string option) -> Yojson.Safe.t list
(** [authorize] must recheck the requesting session's private mutation
    authority and return the authorized subject from the same snapshot.
    This check covers both visibility and submission. *)

(** The validated decision in prompt order, without any form values. *)
type decision = Stop | Resume | Actions of Mcp_protocol.Mcp_types.elicitation_action list
type result = Recorded of decision | Invalid | Unavailable
val answer :
  base_path:string -> authorize:(keeper:string -> string option) -> id:string ->
  response:Yojson.Safe.t -> result
(** [Recorded] means the waiting caller acknowledged the answer after
    its cancellable wait. Call from the answering fiber, outside the
    waiting caller's synchronous change notification. The receipt does
    not cover any subsequent tool request. [Unavailable] includes foreign,
    expired, cancelled and already answered ids. *)
