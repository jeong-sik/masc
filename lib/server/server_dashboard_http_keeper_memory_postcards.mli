(** Private illustrated versions of a current ordinary or personal memory. All editions
    require private Keeper access. Generating sends only
    its claim and the Keeper's visual identity to the configured image service. *)

type target
val route : string -> target option
val keeper : target -> string

val handle_get : Mcp_server.server_state -> Http_reqd.t -> target -> unit

type renderer =
  authority:Keeper_generate_image.postcard_authority -> base_path:string -> keeper:string ->
  reserve_dispatch:(unit -> (unit, Keeper_generate_image.postcard_dispatch_error) result) ->
  read_claim:(unit -> (string, Keeper_generate_image.postcard_memory_error) result) -> unit ->
  (string * string, Keeper_generate_image.postcard_error) result

val handle_post :
  ?render:renderer -> reauthorize:((Auth_gate.authenticated -> Authz_state.t -> unit) -> unit) ->
  Mcp_server.server_state -> Http_reqd.t -> target -> string -> unit
(** Generation, including retries, names a client-generated version UUID.
    Reauthorize after the request body arrives, on admission to rendering and
    before storing a completed edition. The renderer reads the current claim
    again after reserving the edition at provider dispatch. Unknown dispatches
    keep their reservation and cannot cause another call of the same ID. *)
