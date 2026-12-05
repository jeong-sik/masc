(** The caller's name in the arguments of an MCP [tools/call] (RFC
    keeper-events-reach-their-readers D7, 이름).

    [inject_agent_name_into_body ~agent_name body] writes [agent_name], the
    name of the credential the request was admitted with, as the
    [_agent_name] argument of a [tools/call] body, replacing any the client
    sent: neither a judgment nor a record reads a name the client chose. A
    tool's own [agent_name] argument names a target, not the caller, and is
    kept. A body that is not a [tools/call] object, or not JSON, is returned
    as it was. HTTP (every credential) and stdio both call it. *)
val inject_agent_name_into_body : agent_name:string -> string -> string
