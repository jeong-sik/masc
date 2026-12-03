(** Private illustrated versions of a current ordinary or personal memory. All editions
    require private Keeper access. Generating sends only
    its claim and the Keeper's visual identity to the configured image service. *)

type target
val route : string -> target option
val keeper : target -> string

val handle_get : Mcp_server.server_state -> Http_reqd.t -> target -> unit

type claim_refusal =
  | Keeper_access_refused of Server_auth_gate_wrappers.keeper_access_refusal
  | Current_memory_refused of Keeper_generate_image.postcard_memory_error

type renderer =
  authority:Keeper_generate_image.postcard_authority -> base_path:string -> keeper:string ->
  reserve_dispatch:(unit -> (unit, Keeper_generate_image.postcard_dispatch_error) result) ->
  read_claim:(unit -> (string, claim_refusal) result) -> unit ->
  (string * string, claim_refusal Keeper_generate_image.postcard_error) result

val handle_post :
  ?render:renderer ->
  reauthorize:(unit ->
    (Auth_gate.authenticated * Authz_state.t, Server_auth_gate_wrappers.keeper_access_refusal) result) ->
  Mcp_server.server_state -> Http_reqd.t -> target -> string -> unit
(** Generation, including retries, names a client-generated version UUID.
    Reauthorize after the request body arrives, on admission to rendering and
    before storing a completed edition. The final read checks the original
    request both before and after reading the claim at provider dispatch.
    Unknown dispatches keep their reservation and cannot cause another call
    of the same ID. *)
