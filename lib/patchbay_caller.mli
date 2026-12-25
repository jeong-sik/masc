(** Who writes patches, from the caller the gate let through.

    GraphQL and the person's MCP tools judge their request by the same
    permission, then read the caller with this function, so a patch gets the
    same owner whichever way it is saved. Who sees which add-ons while they
    read or save one is {!Lane_addon_visibility.reader_of_request}. *)

(** The writer of a patch. A person's account id names the patches they own:
    an operator, who holds [CanAdmin], is [Operator], everyone else
    [Person]. A service account owns none: its new patches are shared. A PAT
    never holds [CanAdmin], so a writer with a PAT is a [Person]. *)
val writer : Auth_gate.authenticated -> Patchbay_toml.caller
