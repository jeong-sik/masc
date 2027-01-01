(** Saving and deleting a patch file under [<config_root>/patches/].

    GraphQL [savePatch]/[deletePatch] ({!Graphql_patchbay}) and the account
    server's MCP patch tools call {!save} and {!delete}. The caller decides
    who may call and maps the outcome to its own answer. This module decides
    what that caller may store, under the patches lock that every patch
    write takes. *)

(** The disk step a save or delete could not finish. *)
type storage_step =
  | Make_config_dir
  | Check_config_root
  | Take_patches_lock
  | Read_patch_file
  | Save_step of Patchbay_toml.storage_step
  | Remove_patch_file

(** [detail] is the system error. It can name host paths, so only the
    operator reads it. *)
type storage_failure = {
  step : storage_step;
  patch_id : string;
  detail : string;
}

val storage_failure_reason :
  via:string ->
  caller:Patchbay_toml.caller ->
  outcome:[ `Saved | `Deleted ] ->
  storage_failure ->
  string
(** The answer a writer reads. The step and the patch id make the sentence,
    e.g. ["the server could not lock the patches directory, so patch 'p' was
    not saved"]. Only an [Operator] also reads the detail. The detail goes
    to the server log once, with [via], the field or tool that wrote. *)

val config_root_of : Workspace_utils.config -> string
(** The workspace's config root, as
    {!Config_dir_resolver.resolve_for_base_path} resolves it. *)

val group_members_now :
  config:Workspace_utils.config ->
  config_root:string ->
  Patchbay_first_class.slug ->
  string list
(** Applied to [~config ~config_root], reads the groups' rosters once
    ({!Patchbay_group_rosters.load_group_members}). The function it returns names
    the Keepers of a group by those rosters, and [[]] for a group with no
    roster. *)

val is_operator_keeper : string -> bool
(** [true] when the Keeper's authorization records make it an Operator
    Keeper, as for a running turn of that Keeper. No record, a Person Keeper
    or an unreadable zone is [false]. *)

val outside_text_problems : base_path:string -> string Outside_text_laws.rule list -> string list
(** Operator settings diagnostics for enabled approval rules. Includes
    launch restrictions on direct MCP servers. They do not prevent saving
    a rule the host can enforce by withholding those connections. *)

val tool_cable_problems : base_path:string -> Patchbay_toml.patch_doc -> string list
(** One sentence for each tool cable of an enabled patch whose Keeper does not
    exist, and for each judge that such a cable names whose model order is not
    loaded. {!save} refuses such a patch. A file written by hand can hold one, and a Keeper or an
    order can leave after the save. *)

val revision : Patchbay_toml.patch_doc -> Agent_core_sha256.t
(** The SHA-256 of the document as the server writes it
    ({!Patchbay_toml.to_toml_string}). *)

val revision_of_canonical_toml : string -> Agent_core_sha256.t
(** For a view that already holds {!Patchbay_toml.to_toml_string}'s output.
    Pass the rendered document, never a submission or raw file bytes. *)

(** What the caller knows to be stored under the id. *)
type replaces =
  | Whatever_is_stored  (** Not checked. *)
  | Nothing  (** The save of a patch the editor started itself. *)
  | Revision of Agent_core_sha256.t  (** The {!revision} the caller read. *)

val replacement :
  create_only:bool -> expected_revision:Agent_core_sha256.t option -> replaces option
(** [None] when the caller asks to create a new patch and replace a known
    revision at the same time. *)

type 'a submission =
  | Saved of 'a
      (** The accepted document has its validated id and trimmed name. *)
  | Save_validation_failure of string
      (** The id or the TOML the caller sent is refused. *)
  | Save_jack_refused of string
      (** A cable of the TOML names a jack the grammar does not know, or starts
          from one that nothing rings. *)
  | Save_walk_law_failure of Patchbay_wiring.refusal list
      (** The patch is enabled and breaks the wiring laws. *)
  | Save_authority_denied of string
  | Save_already_exists of string
      (** [replaces] was [Nothing] and a file already holds the id. *)
  | Save_revision_conflict of string
      (** [replaces] was a [Revision], and the id holds another revision, a
          file that does not parse, or no file. *)
  | Save_storage_failure of storage_failure

type save_outcome = Patchbay_toml.patch_doc submission

val save :
  config:Workspace_utils.config ->
  caller:Patchbay_toml.caller ->
  replaces:replaces ->
  id:string ->
  toml:string ->
  save_outcome
(** Validates [id], creates the config root and takes the patches lock.
    Inside the lock it reads the stored file, checks [replaces] against it,
    parses [toml], checks [caller] with {!Patchbay_toml.authorize_write},
    checks approval rules, panel wiring and, of an enabled patch, the Keepers
    and the judges that its tool cables name: the Keeper must exist, and so must
    the judge's model order. It writes with {!Patchbay_toml.save_atomic}.

    If the existing patch has approval rules, a replacement must mention
    [outside_text]. An explicit empty array clears all rules. The same
    check applies when repairing a patch whose wiring cannot be read
    and the rules are present or cannot be determined.

    With [Nothing], any stored file under the id refuses the save, a file
    that does not parse included. With [Whatever_is_stored], only an
    [Operator] overwrites a stored file that does not parse. When [toml]
    fails the schema and declares walks, judges or a cable into an operator port, a
    [Person] or [Service] is refused for authority, not for the schema.

    A save that wrote the file, or may have, has the add-on requests that rang
    patch walks look at the patches again
    ({!Lane_addon_configuration_pass.routes_changed}). *)

type replacement_check =
  existing:Patchbay_toml.patch_doc -> candidate:Patchbay_toml.patch_doc -> (unit, string) result

val save_with_check :
  before_replace:replacement_check ->
  config:Workspace_utils.config ->
  caller:Patchbay_toml.caller ->
  replaces:replaces ->
  id:string ->
  toml:string ->
  save_outcome
(** Like {!save}, with one extra read-only precondition on the actual
    replacement, after the revision and authority checks under the patch
    lock. The check must not acquire that lock again. *)

val check :
  config:Workspace_utils.config ->
  caller:Patchbay_toml.caller ->
  replaces:replaces ->
  id:string ->
  toml:string ->
  save_outcome
(** What {!save} would answer, with the patch file left as it is. *)

val check_with_base :
  config:Workspace_utils.config ->
  caller:Patchbay_toml.caller ->
  replaces:replaces ->
  id:string ->
  toml:string ->
  (Patchbay_toml.patch_doc * Patchbay_toml.patch_doc option) submission
(** Like {!check}, also returning the document the edit would replace under
    that same lock. [None] means no readable predecessor. With [Revision _]
    a missing or unreadable predecessor always refuses the check. Callers
    must check read visibility before showing anything from either document. *)

type delete_outcome =
  | Deleted of string
  | Delete_not_found of string
  | Delete_revision_conflict of string
  | Delete_authority_denied of string
  | Delete_validation_failure of string
  | Delete_storage_failure of storage_failure

val delete :
  config:Workspace_utils.config ->
  caller:Patchbay_toml.caller ->
  id:string ->
  expected_revision:Agent_core_sha256.t option ->
  delete_outcome
(** Validates [id] and, under the patches lock, removes [<id>.toml] when
    {!Patchbay_toml.authorize_delete} lets [caller] delete it. A missing
    config root or file is [Delete_not_found]. Only an [Operator] deletes a
    stored file that does not parse. With [expected_revision], a different
    or unreadable document stays in place and the caller gets
    [Delete_revision_conflict] after the authority check. A delete is a change
    of the patches as a save is. *)
