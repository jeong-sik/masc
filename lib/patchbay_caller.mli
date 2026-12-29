(** Who can read or write a patch, and whom the patch acts as.
    GraphQL and the person's MCP tools both use
    {!Lane_addon_visibility.reader_of_request} to identify the reader. *)

(** The Patchbay catalog and the person's patch list omit whole documents
    with model seats or Slack member lists unless the reader has operator
    access, including when the patch is disabled. *)
val can_read : access:Lane_addon_sources.access -> Patchbay_toml.patch_doc -> bool

(** The writer of a patch. A person's account id names the patches they own:
    an operator, who holds [CanAdmin], is [Operator], everyone else
    [Person]. A service account owns none: its new patches are shared. A PAT
    never holds [CanAdmin], so a writer with a PAT is a [Person]. *)
val writer : Auth_gate.authenticated -> Patchbay_toml.caller

(** Whom an add-on judges when a patch's cable asks it for something. An
    operator's patch asks as the turn of an Operator Keeper does. A person's
    own patch asks as that person, by what they may do when the event comes. A
    shared patch speaks for nobody, so it reaches only the add-ons that are
    everyone's. *)
val acts_as : Patchbay_toml.authority -> Keeper_access.caller
