(** Who writes or reads patches, from the caller the gate let through.

    GraphQL and the person's MCP tools judge their request by the same
    permission, then read the caller with these two functions, so a patch
    gets the same owner and the same add-ons whichever way it is saved. *)

(** The writer of a patch. A person's account id names the patches they own:
    an operator, who holds [CanAdmin], is [Operator], everyone else
    [Person]. A service account owns none: its new patches are shared. A PAT
    never holds [CanAdmin], so a writer with a PAT is a [Person]. *)
val writer : Auth_gate.authenticated -> Patchbay_toml.caller

(** The add-ons the caller may see while reading or saving patches. An Admin
    who signed in without a PAT and holds [CanAdmin] reads the operator's
    configuration; an Admin with a PAT and a Worker read as a Keeper of
    their own; a Player reads as an unauthenticated caller. *)
val read_access : Auth_gate.authenticated -> Lane_addon_sources.access
