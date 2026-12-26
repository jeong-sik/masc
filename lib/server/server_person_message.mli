(** A text message a person sends to a Keeper from the dashboard, as the chat
    operation the Keeper's turn takes up.

    The AG-UI run and the answer to an add-on's question both send one. The
    message is on the Dashboard surface with no connector, as chat/stream
    builds for a body with only a message, and it names the principal the
    route's gate verified as the one who wrote it
    ({!Server_keeper_chat_operation_input.dashboard_person}). *)

val submit :
  state:Mcp_server.server_state ->
  keeper_name:string ->
  principal:Authz_types.Principal.t ->
  pat_binding:Authz_types.Pat_binding.t ->
  operation_id:Keeper_chat_operation.Operation_id.t ->
  text:string ->
  ( Keeper_operation_inventory.operation_acceptance
  , [> `Input of string
    | `Owner of Keeper_owner_registry.command_error
    | `Caller of Runtime_account_access.refusal
    | `Not_started ] )
  result
(** [Ok] once the Keeper's durable chat queue holds the operation. The same
    [operation_id] with the same message is the operation already there. The
    caller has judged that the principal may write to this Keeper;
    {!Server_routes_http_keeper_stream.submit_refusal} puts a refusal into
    words for the person. *)
