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
