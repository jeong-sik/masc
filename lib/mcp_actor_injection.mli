(** The caller's name in the arguments of an MCP [tools/call] (RFC
    keeper-events-reach-their-readers D7, 이름). *)

(** The argument key the caller's name travels under, from the door to the
    executor. *)
val caller_key : string

(** [name_arguments ~agent_name arguments] is an argument object with
    [agent_name] under {!caller_key}, replacing any there. Arguments that are
    not an object are returned as they are. The Managed_agent profile puts
    the door's name back with it on the arguments a projection rebuilt. *)
val name_arguments : agent_name:string -> Yojson.Safe.t -> Yojson.Safe.t

(** [inject_agent_name_into_body ~agent_name body] writes [agent_name], the
    name of the credential the request was admitted with, under
    {!caller_key} in the arguments of a [tools/call] body, replacing any the
    client sent: neither a judgment nor a record reads a name the client
    chose. A call without arguments gets an argument object holding only the
    name. A tool's own [agent_name] argument names a target, not the caller,
    and is kept. A body that is not a [tools/call] object, or not JSON, is
    returned as it was. HTTP (every credential) and stdio both call it. *)
val inject_agent_name_into_body : agent_name:string -> Mcp_request_body.t -> Mcp_request_body.t
