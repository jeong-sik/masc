(** [masc identity]: the outside services a workspace declares, read from
    this host. *)

val probe : base_path:string -> provider_id:string -> int
(** Ask the declared provider's MCP server, with no credential, what it would
    take to attach ({!Masc.Keeper_identity_probe}), and print the
    declaration and the verdict as [key: value] lines. The request leaves
    from this host: a Remote_ssh Keeper's endpoint may see another answer.
    Returns 0 when the server answered as a server that can be attached
    ([sign_in_needed] or [answers_without_credential]), 1 when it did not
    answer or answered something else, 2 when the declaration is missing or
    unreadable. *)

val attach : base_path:string -> port:int -> keeper:string -> provider_id:string -> int
(** Ask the running server of [base_path] to attach [keeper] to the declared
    provider, the same request the Keeper's screen sends, signed with the
    local-operator session [masc login] keeps. The server resolves the
    declaration and decides how: a provider that needs a browser sign-in
    answers with the URL to open; any other is attached by the request, and
    the lines name how many tools it has. The server takes the sign-in
    callback from the address the request came in on, and this command
    reaches it on the loopback address, so the provider sends the browser
    back to this machine: open the URL in a browser here, as with a Keeper
    screen opened on [127.0.0.1]. Returns 0 when the server attached
    it or started the sign-in; 1 when [keeper] is not a Keeper name, no server
    holds the workspace, the server refused, or its answer did not arrive or
    did not read, in which case the lines say the outcome is unknown. The
    command waits as long as the server works: the server bounds each request
    it makes to the provider. *)
