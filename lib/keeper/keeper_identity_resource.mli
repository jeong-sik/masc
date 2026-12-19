(** [keeper_identity_resource]: the documents an attached work service
    publishes beside its tools, read by the Keeper that attached it.

    A service's tool often says to load a document first and names its
    address: Figma's create_new_file says MUST and points at a
    skill:// address. masc is the MCP client, so the Keeper reads it through
    masc.

    A read is not a tool call. It changes nothing on the service, so it asks
    for no approval, as keeper_surface_read and keeper_artifact_read ask for
    none. The service and the account are named by the model, so they are
    admitted when the call is made, on the terms on which the turn offers the
    service's tools ({!Keeper_identity_tools.read_admission}): a Keeper reads
    only a service whose tools it is offered now.

    The document reaches the model the way a tool answer does
    ({!Keeper_identity_tools.tool_result_of_read}). Only failures differ, and
    none of them speaks of an effect. Design:
    docs/rfc/RFC-a-keeper-uses-any-mcp-server-through-masc.md, L5b. *)

val handle :
  config:Workspace.config ->
  keeper_name:string ->
  ?transports:Keeper_identity_tools.transports ->
  ?clock:float Eio.Time.clock_ty Eio.Resource.t ->
  inline_ceiling_bytes:(unit -> int) ->
  args:Yojson.Safe.t ->
  unit ->
  Keeper_tool_execution.t
(** A call that names a service this Keeper cannot read, an account it does
    not hold, or an argument this tool does not take is refused before any
    session opens, and says which services can be read. A read that answers
    returns the document in the execution's blocks. Every failure is recorded
    as proving no effect. *)
