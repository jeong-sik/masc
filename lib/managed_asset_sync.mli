(** Managed_asset_sync — converge one runtime config subtree onto the
    binary-embedded assets (#20929, generalized from the prompt-only sync).

    The binary embeds the repo's [config/] tree ([Embedded_config]); the
    runtime copies under [<config-root>/prompts], [<config-root>/tools],
    [<config-root>/mcp], [<config-root>/identity],
    [<config-root>/identity-client-setup], and [<config-root>/themes] are
    derived distribution state: every pass converges each one onto its embedded
    asset. Prompt customization lives in [prompt_overrides.json] and identity
    customization lives in [<config-root>/identity-overrides/]; tool, MCP, and
    client-setup definitions have no runtime edit layer, and theme palettes are
    customized via [--themes-dir] (post-sync edits under [themes/] are
    preserved beside the file before reset). A runtime copy that still holds the
    bytes the previous pass wrote (the manifest records their SHA-256) is simply
    stale. One that holds other bytes was edited by an operator: before it is
    overwritten the edit becomes an override or is kept in a file beside it, and
    it is reported either way (see {!operator_edit}).
    A file in those directories that the distribution never shipped is the
    operator's and the sync leaves it alone: under [prompts/] and [identity/]
    the runtime loader reads it; under [tools/] and [mcp/] it is inert, since
    those definitions are read from the binary. The rest of the config root
    (runtime.toml, keeper manifests, …) is operator-edited in place and is
    never synced. *)

(** The closed set of embedded subtrees this sync may own. Each carries its
    asset prefix inside the embedded tree ([prompts/] / [tools/] / [mcp/] /
    [identity/] / [identity-client-setup/] / [themes/]) and the [schema] string
    written into the runtime directory's [managed-assets.json]. *)
type domain =
  | Prompts
  | Tools
  | Mcp
  | Identity
  | Identity_client_setup
  | Themes

(** How a domain's assets reach their runtime files. [Fsync_each_file]
    fsyncs every file and its directory; [Rename_only] writes a temp file
    and renames it with no fsync (#37503). *)
type asset_write =
  | Fsync_each_file
  | Rename_only

(** [Prompts], [Identity], and [Themes] keep [Fsync_each_file]: a torn file in
    a domain with an edit-preservation or override layer could otherwise look
    like an operator edit (#38741). [Tools], [Mcp], and [Identity_client_setup]
    are [Rename_only]: a torn file differs from the embedded copy and the next
    pass rewrites it. The runtime manifest is fsynced for every domain. *)
val asset_write : domain -> asset_write

(** Result of trying to promote an edited managed file into a domain's
    file-based override store (e.g. [<config-root>/identity-overrides/]). *)
type override_promotion =
  | Override_promoted of { key : string }
  | Override_already_exists of { key : string }
  | Override_not_promotable of { reason : string }

(** Where an operator's edit of a managed runtime file can go. The server
    passes [Prompt_overrides] for {!Prompts}, [File_overrides] for
    {!Identity} and {!Themes} (preserving post-sync theme edits beside the
    file before resetting), and [No_edit_layer] for {!Tools}, {!Mcp}, and
    {!Identity_client_setup}. *)
type edit_layer =
  | No_edit_layer
  | Prompt_overrides of
      (file:string -> embedded:string -> edited:string -> Prompt_registry.file_edit_promotion)
      (** Called with the runtime-relative path, the embedded copy and the
          edited bytes; typically {!Prompt_registry.promote_file_edit}. *)
  | File_overrides of
      (file:string -> embedded:string -> edited:string -> override_promotion)
      (** Called with the runtime-relative path, the embedded copy and the
          edited bytes for domains whose overrides are stored as files (such as
          [identity-overrides/<id>.toml]). *)

type operator_edit_outcome =
  | Promoted_to_override of { key : string }
      (** The edit is saved as [key]'s override and the file is reset to the
          embedded copy. *)
  | Promoted_reset_failed of
      { key : string
      ; reason : string
      }
      (** The edit is saved as [key]'s override but the file could not be
          reset; it still holds the edit, and the next pass, finding the same
          text saved, resets it. *)
  | Preserved_override_exists of
      { key : string
      ; preserved_at : string
      }
      (** [key] already has a saved override, which stays in force. The edit
          is written to [preserved_at] and the file is reset. *)
  | Preserved_not_promotable of
      { reason : string
      ; preserved_at : string
      }
      (** The edit maps to no single override (or the override file could
          not be used). The edit is written to [preserved_at] and the file is
          reset. *)
  | Preserved_retired of { preserved_at : string }
      (** The distribution no longer ships the file. The edit is written to
          [preserved_at] before the file is removed. *)
  | Discarded
      (** No edit layer: the file is overwritten with the embedded copy. *)

type operator_edit =
  { path : string  (** Embedded asset path, e.g. [prompts/librarian.md]. *)
  ; outcome : operator_edit_outcome
  }
(** A runtime file whose bytes differ from both the embedded copy and the
    digest the previous pass recorded for it. A preserved edit lives in
    [<file>.operator-edit-<first 8 hex of its SHA-256>] beside the managed
    file: the registry reads no such name as a prompt, no manifest lists it,
    and a pass that finds it already holding the same edit leaves it as it
    is. If the edit cannot be written there, the file is left as edited and
    the failure is reported in [failed]. *)

type sync_result =
  { copied : string list
  ; overwritten : string list
  ; removed : string list
  ; operator_edits : operator_edit list
  ; failed : (string * string) list
  }
(** Outcome of one sync pass. Entries are embedded asset paths (e.g.
    [prompts/keeper.md], [tools/masc_board_vote.toml]); [overwritten] holds
    stale copies and files with no recorded digest; [removed] contains
    retired distribution assets deleted from the runtime directory;
    [operator_edits] the edits the recorded digests revealed; and [failed]
    pairs the path with the error message. *)

val sync
  :  domain:domain
  -> edit_layer:edit_layer
  -> read:(string -> string option)
  -> files:string list
  -> dest_dir:string
  -> unit
  -> sync_result
(** Converge [dest_dir] onto the embedded assets of [domain]. The managed
    set is every entry under the domain's prefix in [files]; nothing else
    declares it (#31283 removed the hand-written [managed-assets.json] that
    used to list the same files a second time and drifted from them). Each
    asset is written into [dest_dir] when missing or when its content
    differs from the embedded copy; identical files are left untouched.
    A differing file whose digest does not match the one recorded for it is
    an operator edit and goes to [edit_layer] instead.
    After saving a current edit as an override or beside the file, the
    pass rereads the file before resetting it. A changed or missing file
    is reported in [failed] and left for the next pass.
    Deletion reaches only what masc owned: the runtime
    [managed-assets.json] the previous pass wrote lists the paths it placed
    there, and a listed path the embedded set no longer carries is removed.
    Removal waits until every current asset holds its embedded copy: a pass
    that leaves any of them otherwise (a failed write, or a reset that failed
    after the edit became an override) retires nothing, so text a release
    moved into another file is never deleted before the file that now holds
    it is written. A retired file whose bytes differ from its recorded digest
    was edited, and the edit is written beside it before it is removed
    ([Preserved_retired]); if that write fails the file stays, and if the
    removal fails the reported failure names where the edit is kept.
    A file that was in no manifest is the operator's and stays. The
    manifest is then rewritten from the current set plus the retired paths
    still in place ([managed_by], [schema], sorted [paths], and [sha256]
    mapping each path to the digest of the bytes this pass left there, or
    the recorded one for a retired path), as the record of what this binary
    owns there; the next pass retires what this one could not. A manifest without [sha256] still says what to retire but
    records no digest, so every differing file is treated as stale: that is
    the manifest a binary that records no digests leaves after its pass, for
    example after a rollback, and the copies it wrote are distribution
    copies, not operator edits. Without a manifest, or with one under a
    schema no domain writes, a pass deletes nothing, overwrites every
    differing file, and writes one. A manifest that does not read, or that another domain
    wrote, is reported in
    [failed] and left as it is: the pass deletes nothing and writes no
    manifest, so the same report returns every boot until the operator
    repairs or removes the file, and what it recorded is not lost. One
    entry that is not a safe relative path refuses the whole manifest the
    same way.

    An empty embedded set is refused: every domain ships assets, so an empty
    set is a lost tree, and projecting it would retire every asset the
    previous manifest lists.

    [read]/[files] are typically [Embedded_config.read] /
    [Embedded_config.file_list], passed in by the server bootstrap so this
    module stays asset-source agnostic (and unit-testable).

    Every embedded relative path is validated before scanning or mutating
    the runtime tree. An unsafe path or empty embedded set records explicit
    [failed] entries and leaves runtime assets and the manifest untouched.
    An unreadable runtime tree also prevents deletion.
    [Eio.Cancel.Cancelled] propagates; per-file [Sys_error] is recorded in
    [failed] without aborting the pass. *)

val sample_budget : int
(** How many paths either report line names before it says how many more
    there were. Each line spends this separately. *)

val distribution_line : label:string -> sync_result -> string option
(** The copies this pass made, or [None] when it made none.

    Counts only — [copied] and [overwritten] are the distribution doing its
    job, and on a version bump there are hundreds of them. *)

val removed_line : label:string -> sync_result -> string option
(** The paths this pass deleted from the runtime directory, or [None] when
    it deleted none.

    Its own line and its own {!sample_budget}, because a removal is a
    different event from a copy. A copy is the distribution converging; a
    removal is a distribution asset retiring -- a path the previous manifest
    listed and this binary does not ship -- and the name is what tells the
    operator which one went.

    Sharing one budget with the copies hid exactly that: a version bump
    copies enough assets to fill the sample, and the deleted paths never
    reach the line at all. The operator reads a count with no names.

    The caller logs this above [info]. *)

val operator_edit_lines : label:string -> sync_result -> string list
(** One line per operator edit, naming the path and what the pass did with
    it. The caller logs each above [info]. *)
