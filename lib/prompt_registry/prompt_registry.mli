(** Prompt_registry — versioned prompt template store
    with file overrides and runtime resolution.

    Three resolution sources, in priority order:
    - {b Override}: in-memory key→string set via
      {!set_override} (validated against [meta_tbl]).
    - {b File}: markdown file at
      [<markdown_dir>/<key>.md] (frontmatter stripped via
      [parse_frontmatter]).
    - {b Default}: the template registered when the pin
      ({!set_markdown_dir}, or the dune fallback behind
      {!get_markdown_dir}) parsed the prompt's markdown
      frontmatter. There is no in-code default
      registration API — prompts are added as files.

    Persistence: {!write_override} and the other
    persisted mutations write a versioned,
    contract-bound envelope to [.masc/prompt_overrides.json]
    over what it holds ({!persisted_entries}), and refuse
    when it does not read;
    {!restore_overrides} reapplies it through the same
    validation as {!set_override} — including the
    [{{ident}}] placeholder check, which applies even to
    prompts with no declared [template_variables] (see
    [unexpected_template_variables]) — so manually-edited
    or stale entries are dropped with an error log and a
    fallback to the file value instead of silently
    accepted.

    Concurrency: override and prompt-contract mutations first take the
    dedicated mutation mutex, then use [with_mutex] around
    {!Prompt_registry_store.t.mutex} for the in-memory commit.  Persistence I/O
    holds only the mutation mutex, so readers keep observing the previous
    complete table until commit.  A directory scan ({!set_markdown_dir},
    {!load_prompts_from_directory}) reads disk before taking either lock
    and commits under both; the dune fallback commits under the registry
    mutex only, because override validation reaches it while the mutation
    mutex is held.  Other file reads
    ({!resolve_prompt}, {!validate_prompt_templates}) snapshot under the lock,
    release it, then read disk so concurrent readers do
    not serialize on I/O.

    Internal helpers stay private at this boundary
    ([parse_frontmatter],
    [extract_variables], [store],
    [version_index], [meta_tbl], [prompts_dir],
    [markdown_dir], [is_valid_prompt_key],
    [prompt_markdown_path], [read_file_if_exists],
    [replace_substring_all], [render_template],
    [build_resolved_from_snapshot], [listed_prompt_of],
    [unexpected_template_variables],
    [registrations_of_file], [scan_prompt_directory],
    [commit_registrations], [pin_dune_sourceroot_markdown_dir],
    [validated_override] and the [registration] type).

    Prompts are added by dropping a markdown file into the
    pinned directory. *)

(** {1 Type re-exports} *)

type prompt_meta = Prompt_registry_types.prompt_meta = {
  description : string;
  category : string;
  operator_surface : Prompt_registry_types.operator_surface;
  authoring_issues : Prompt_registry_types.authoring_issue list;
  required_file : bool;
  template_variables : string list;
}

type prompt_source = Prompt_registry_types.prompt_source =
  | Override
  | File
  | Missing
(** Where a prompt's effective text came from. Override, then file, then
    neither: these three are the whole answer, and the word the HTTP
    surfaces send is {!prompt_source_to_string} of one of them. *)

val prompt_source_to_string : prompt_source -> string
(** ["override"] / ["file"] / ["missing"], unchanged from what these
    surfaces have always sent. *)

type prompt_resolution = Prompt_registry_types.prompt_resolution = {
  effective : string;
  source : prompt_source;
  file_value : string option;
  override_value : string option;
  file_path : string option;
  file_exists : bool;
  has_override : bool;
}

val prompt_resolution_to_yojson : prompt_resolution -> Yojson.Safe.t
(** The object a captured prompt is stored as, see
    {!Prompt_registry_types.prompt_resolution_to_yojson}. *)

val prompt_resolution_of_yojson :
  Yojson.Safe.t -> (prompt_resolution, string) result
(** Reads what {!prompt_resolution_to_yojson} writes, see
    {!Prompt_registry_types.prompt_resolution_of_yojson}. *)

type persisted_mutation_error =
  | Validation_error of string
  | Persistence_error of string

(** {1 Markdown directory} *)

val set_markdown_dir : string -> unit
(** Pins the directory the file-based resolution path looks under for
    [<key>.md] and loads it: every [*.md] with a [description] in its
    frontmatter registers under its file key, and each [### marker]
    paragraph under [<key>.<marker>], so a slot key such as
    [judge.effect] resolves against [judge.md]. The scan reads disk
    before taking any lock; the pin and its registrations commit in one
    mutex section. A pin does not unload what an earlier directory
    registered; {!clear} does. *)

val get_markdown_dir : unit -> string option
(** Returns the effective markdown dir: the {!set_markdown_dir} pin when
    one exists, else — only when DUNE_SOURCEROOT is set (dune build/test
    context, never production) and [<root>/config/prompts] exists — that
    directory, which the first such call pins and loads exactly as
    {!set_markdown_dir} would. [None] otherwise. {!clear} unpins, and
    the next call pins and loads again. Tests that need true prompt
    absence pin an explicit empty directory instead of relying on the
    unset state. *)

val load_prompts_from_directory : string -> unit
(** Re-scans [dir] into the registry without touching the pin: the same
    registrations {!set_markdown_dir} makes. Files without frontmatter
    (or without a [description]) are skipped. *)

(** {1 Resolution} *)

val resolve_prompt : string -> prompt_resolution
(** Reads the markdown file (outside the mutex) then
    looks up override / default under the lock and
    returns the full {!prompt_resolution} record.  Used
    by the dashboard HTTP route to surface every source's
    contribution side-by-side. *)

val get_prompt : string -> string
(** Convenience accessor for [(resolve_prompt key).effective].
    Returns the empty string when [key] is missing from
    every source. *)

val prompt_source : string -> prompt_source
(** [(resolve_prompt key).source]. Typed rather than the wire word, so a
    caller that wants the word asks {!prompt_source_to_string} for it at the
    boundary where the JSON is built, like the two other sites that send it. *)

(** {1 Rendering} *)

val resolution_references_variable : prompt_resolution -> variable:string -> bool
(** Whether the captured template references the exact variable according to
    the same placeholder parser used by rendering. This performs no lookup. *)

val render_prompt_template :
  string -> (string * string) list -> (string, string) result
(** Renders the prompt at [key] with the variable
    substitutions from the assoc list.  Errors when the
    prompt is missing (empty after trim) or when the
    template references an unresolved variable not in the
    assoc list. [Sys_error] or [Unix.Unix_error] raised while locating or
    reading the source is returned as an error; cancellation and other
    exceptions still propagate. *)

val resolve_and_render_prompt_template :
  ?required_variables:string list
  -> string
  -> (string * string) list
  -> (prompt_resolution * string, string) result
(** Resolve the effective template once, then render that exact snapshot.
    Observation planes use the returned resolution to record which file or
    override supplied the bytes sent to the model. This avoids reporting a
    newer override beside a render produced from an older one. Source lookup
    and read errors are handled as in {!render_prompt_template}.
    [required_variables] requires those placeholders in the effective template,
    including an override. By default no placeholder is required. *)

val render_resolved_prompt_template
  :  ?required_variables:string list
  -> string -> prompt_resolution -> (string * string) list -> (string, string) result
(** Render a previously resolved snapshot, for callers that must measure
    several candidate prompts against the very same template bytes. This is
    pure: it reads no registry or file and may run in a system thread while
    runtime mutex guards are enabled. Metadata drift is observed when resolving
    the prompt, never while replaying a captured template.
    [required_variables] has the same meaning as in
    {!resolve_and_render_prompt_template}. Whether the result is [Error], and
    what it says, depends on the template, [required_variables] and the names
    in the values, never on the values themselves, so a caller can settle from
    the names alone whether a template renders. *)

(** {1 Override lifecycle} *)

val saved_override_text : string -> string -> (string, string) result
(** The text {!write_override} would keep for this key and value, or why it
    would refuse them. Writes nothing. *)

val set_override : string -> string -> (unit, string) result
(** Validates and installs an override.  Rejects invalid
    keys, empty values, and
    unexpected template variables (a variable in the
    template that the registered [meta_tbl] entry does
    not declare). *)

val clear_prompt_override : string -> unit
(** Removes the override for [key] (no-op when absent).
    Falls back to file → default on next resolution. *)

type override_write =
  | Written
  | Moved
      (** The saved text or the default is not what the caller read. Nothing
          was written. *)

val write_override :
  base_path:string ->
  revision:string ->
  string ->
  string option ->
  (override_write, persisted_mutation_error) result
(** What an operator saves for a key now; [None] drops what is saved, in force
    or held back.  [revision] is the one a listing gave with the texts the
    operator read ({!listed_prompt}, {!saved_override}), and the write happens
    only while it still names them.  A text is validated, bound to the default
    it replaces, atomically persisted with the other {!persisted_entries},
    then committed to memory.  When those do not read, nothing is written.  A
    persistence failure leaves the live table unchanged. *)

val set_override_persisted_if_current :
  base_path:string ->
  expected:string option ->
  string ->
  string ->
  (bool, persisted_mutation_error) result
(** Compare the saved text and commit under the same lock as an ordinary edit.
    [Ok false] means the saved text changed and nothing was written. *)

val restore_persisted_entry :
  base_path:string ->
  Prompt_override_persistence.entry ->
  (unit, persisted_mutation_error) result
(** The same commit for an entry the operator saved earlier (a preset).  The
    entry keeps the binding it was written with; it is admitted under the
    same rule as the boot-time restore, and refused as a validation error
    only when it does not render under the prompt's current contract. *)

val clear_prompt_override_persisted :
  base_path:string -> string -> (unit, string) result
(** Atomically persist the {!persisted_entries} without [key], then commit it
    to memory, whatever is saved for the key.  Restoring a preset puts every
    override back as the preset holds it.  When the entries do not read,
    nothing is written.  A persistence failure leaves the live table
    unchanged. *)

val override_entries : unit -> Prompt_override_persistence.entry list
(** The overrides in force. *)

val persisted_entries :
  base_path:string -> (Prompt_override_persistence.entry list, string) result
(** Everything the operator saved, applied or not:
    [<base_path>/.masc/prompt_overrides.json] as it is, or without that file
    what this process holds of it. [Error] names a file that is there and does
    not read.

    An override the restore holds back is still theirs, so this is what the
    file is rewritten from and what a snapshot has to capture. *)

val with_override_snapshot : (unit -> 'a) -> 'a
(** Read a durable override snapshot while cooperating in-process override
    mutations are excluded. The callback must not mutate overrides or acquire
    a Runtime configuration lock. A combined configuration reader acquires
    its Runtime lock before this scope. This is not a cross-process file
    lock and does not exclude direct filesystem edits. *)

val quarantined_entries : unit -> Prompt_override_persistence.entry list
(** The saved overrides this process is not applying. *)

val restore_overrides : string -> unit
(** Reads [<base_path>/.masc/prompt_overrides.json] and reapplies every
    entry that still renders under its prompt's current contract, keeping
    the binding each was written with.  A default body that changed since the
    override was written does not refuse it: the override applies and the
    catalog reports the default as moved.  The admitted candidate set
    replaces the live table in one mutex transaction, so refused entries
    cannot leave stale live overrides behind.  Other envelope versions,
    malformed entries, and entries naming template variables the prompt no
    longer declares are refused with an observable error and fall back to
    file content. *)

type file_edit_promotion =
  | Promoted of { key : string }
      (** The edited body is saved as [key]'s override. *)
  | Override_exists of { key : string }
      (** [key] already has a saved override; nothing was written. *)
  | Not_promotable of { reason : string }
      (** The edit maps to no single override, or the override file could not
          be read or written; nothing was written. *)

val promote_file_edit :
  base_path:string ->
  file:string ->
  embedded:string ->
  edited:string ->
  file_edit_promotion
(** Save an operator's edit of the runtime prompt file [file] (relative to
    the prompt directory) as a prompt override in
    [<base_path>/.masc/prompt_overrides.json], so the file can be reset to
    the distribution copy [embedded] without losing the edit. The file maps
    to one key only when [embedded] and [edited] each yield exactly that
    key's registration and no slot — the registrations the directory scan
    makes — and the edit left the frontmatter unchanged; the override is
    bound to [embedded]'s body and must use only the variables it declares.
    A key whose saved override already holds this text is [Promoted]; a key
    with a different saved override is left alone. Reads
    and writes the file, not the live table: it runs at boot before
    {!restore_overrides}. *)

val set_restore_failure_observer : (unit -> unit) -> unit
(** Installs the process-local observer called whenever override
    restore rejects an entry or cannot parse the persisted override
    file. The default observer is a no-op so this sub-library stays
    independent of the runtime metrics implementation. Called after the
    candidate and quarantine commit, outside both registry locks; it may
    invoke a public mutation. An observer exception propagates without
    reverting the committed restore or poisoning the mutation mutex. *)

(** {1 Listing} *)

type saved_override = {
  entry : Prompt_override_persistence.entry;
  held_back : string option;
      (** Why this process does not apply it; [None] when it is in force. *)
  default_moved : bool;
      (** The default body or the declared variables are not the ones it was
          written over. It still applies. *)
  revision : string;
      (** The {!listed_prompt} revision of its key, there for a key no prompt
          has. *)
}
(** What an operator saved for one key. *)

type listed_prompt = {
  key : string;
  meta : prompt_meta;
  resolution : prompt_resolution;
  saved : saved_override option;
  revision : string;
      (** Names the saved text and the default under it, for
          {!write_override}. *)
}
(** One registered prompt as a listing shows it. *)

type catalog = {
  prompts : listed_prompt list;  (** One per registered prompt. *)
  held_back : saved_override list;
      (** The saved texts this process does not apply, those of a key no
          prompt has included. *)
}

val catalog : unit -> catalog
(** Both lists sorted by key, from one snapshot. It is taken under the mutex,
    and the markdown files are read after its release, so concurrent callers
    do not serialize on disk I/O. *)

val list_prompt_items : unit -> listed_prompt list
(** The prompts of {!catalog}. *)

val find_prompt : string -> listed_prompt option
(** The prompt of a key, as {!catalog} lists it. *)

val find_saved_override : string -> saved_override option
(** What is saved for a key, whether or not a prompt has it. *)

val default_revisions : unit -> (string * string) list
(** SHA-256 revisions of registered default prompt bodies, excluding overrides.
    Prompts without a readable default body contribute no entry. *)

(** {1 Validation} *)

val validate_prompt_templates : unit -> (string * string) list
(** Returns [(key, variable)] pairs for every template
    that references a variable not declared in the
    registered [meta_tbl] entry's [template_variables]
    list.  Empty / missing prompts are skipped (only
    rendered prompts can have unexpected variables). *)

(** {1 Test isolation} *)

val clear : unit -> unit
(** Drops every entry from the registry / version index /
    override table / meta table / slot table, unsets the
    persisted directory and unpins the markdown dir — under
    dune the next resolution pins and loads the fallback
    again.  Pinned at this boundary because
    [test/test_prompt_registry_defaults.ml] calls it
    between cases for isolation; production code paths
    do not need it. *)
