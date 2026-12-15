(** A remote MCP server a Keeper declares under
    [[keeper.tools.mcp_servers]], handed to an official client at launch next
    to the masc server.

    masc passes the name and the URL only. Signing in, and keeping the
    token, belong to the client's own account home. *)

type t

val name : t -> string
val url : t -> string

(** The name masc's own SDK server takes on every launch. *)
val masc_server_name : string

(** [declare ~name ~url] is the server, or why the pair is refused.

    [name] is ASCII letters, digits, ['_'] and ['-'] without ["__"] and
    without a leading or trailing ['_'], so it survives unchanged inside the
    client's [mcp__<server>__<tool>] names; it is not {!masc_server_name}. [url] is an absolute http or https URL with a
    host and no user info, because the value is written into the launch
    arguments. *)
val declare : name:string -> url:string -> (t, string) result
