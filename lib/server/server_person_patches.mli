(** The person's patch tools: [masc_my_patches], [masc_my_patch_jacks],
    [masc_my_patch_save] and [masc_my_patch_delete]. Each takes the caller
    the gate let through ({!Auth_preview.patch_reader},
    {!Auth_preview.patch_writer}) and answers as a route does, so
    {!Server_person_mcp} turns the answer into a tool result.

    A save and a deletion go through {!Patchbay_patch_store}, as GraphQL's
    [savePatch] and [deletePatch] do, with the writer {!Patchbay_caller}
    reads from the caller. Each leaves its audit row
    ({!Patchbay_patch_audit}). *)

(** The stored patches that parse and pass {!Patchbay_caller.can_read}.
    Only an operator session sees patches with model seats.
    Each visible patch names whose it is, whether the caller
    may save it back unchanged, the cables that would deliver nothing to
    their Keeper with the patch enabled and why
    ({!Patchbay_keeper_delivery.undelivered_cables}, over the records in [trusted]),
    its revision ({!Patchbay_patch_store.revision}) and its document.
    Refused files are reported separately by id or file name and reason.
    [trusted] is the snapshot that judged the caller. *)
val list :
  base_path:string ->
  trusted:Authz_zone.trusted ->
  Auth_gate.authenticated ->
  Login_routes.answer

(** Saves [toml] as patch [patch_id] and answers the stored patch as {!list}
    gives it: a cable that would deliver nothing is saved, and the answer
    names it. With [expected_revision], the save replaces only the patch at
    that revision. A refusal answers 400 for a document the grammar or the
    walk laws refuse, naming [masc_my_patch_jacks] when a jack of it is why,
    and for [create_only] with an [expected_revision], 403
    for a patch the caller may not write, 409 when [create_only] and the id
    is taken or when the patch is not at [expected_revision], and 500 when
    the disk refused. *)
val save :
  base_path:string ->
  trusted:Authz_zone.trusted ->
  Auth_gate.authenticated ->
  patch_id:string ->
  toml:string ->
  create_only:bool ->
  expected_revision:Agent_core_sha256.t option ->
  Login_routes.answer

(** Deletes patch [patch_id] and answers its id. A refusal answers 404 for a
    patch that is not stored, 403 for one the caller may not delete, 400 for
    an id the grammar refuses, 409 for a different or unreadable revision
    when [expected_revision] was supplied, and 500 when the disk refused. *)
val delete :
  base_path:string ->
  Auth_gate.authenticated ->
  patch_id:string ->
  expected_revision:Agent_core_sha256.t option ->
  Login_routes.answer

(** The jacks a cable may name outside a patch, as GraphQL [patchbay] offers
    them to the same caller ({!Lane_addon_visibility.reader_of_request},
    {!Patchbay_offered_jacks}, {!Patchbay_offered_in_jacks}): each out jack
    with whether something sends on it, each jack with whether only a patch
    with operator authority may name it and whether a person's patch may name
    it only at that person's own Keeper, and each in port that takes a number
    as a form.

    Without [module_], the modules in groups that have the same ports, with
    those ports once ({!Patchbay_offered_in_jacks.module_groups}), so another
    Keeper or Goal adds its address and no port; the finished Goals, the
    add-ons and the tools by address or name, for [module_] to ask about; the
    stores the reading could not read
    ({!Patchbay_offered_jacks.type-unread_store}); and the group and add-on
    files it refused for that access, by id or file name and reason, without
    the detail.

    With [module_], the jacks of that module. A refusal answers 400 for an
    address the grammar refuses and 404 for a module the reading does not
    offer. *)
val jacks : base_path:string -> Auth_gate.authenticated -> module_:string option -> Login_routes.answer

(** Load the same per-request visibility used by GraphQL. Called inside the IO job. *)
val offered :
  config:Workspace_utils.config ->
  Auth_gate.authenticated ->
  Lane_addon_sources.access * Patchbay_offered_jacks.t

(** Same catalogue projection for a person's MCP client and the two tools of
    a planning turn. The caller supplies the reading taken for that person. *)
val catalog_fields :
  config:Workspace_utils.config ->
  access:Lane_addon_sources.access ->
  Patchbay_offered_jacks.t ->
  (string * Yojson.Safe.t) list

val jacks_fields : Patchbay_offered_in_jacks.jacks -> (string * Yojson.Safe.t) list
