(** Declarative installations from TOML. This module reads configuration only;
    it never starts workers, acquires observation sources or changes Keepers.
    Callers on a server fiber must offload these filesystem reads. *)
type exact_in_flight = private int
(** How many exact requests of one installation the host may run at once. It
    is at least 1 by construction. *)

val exact_in_flight : int -> exact_in_flight option
(** [None] for a count below 1. *)

val one_exact_at_a_time : exact_in_flight
(** The host waits for each exact request before it starts the next. *)

(** RFC server-carries-its-exact-worker-packages 3.2: the key that chose the
    package. [manifest_path] in {!declaration} is where either one resolved. *)
type package_source =
  | Carried of Lane_addon_carried.id
      (** [package = "<name>"]: the folder of the package this server carries. *)
  | Manifest_path  (** [manifest_path]: a package the operator placed. *)

(** RFC lane-declaration-operator-authority 3.1: whether the declaration's
    bytes carry operator authority. The save path refuses
    [operator_authority = true] from a Keeper or an unauthenticated caller, so
    only the operator's own edits and operator saves write it. *)
type authority =
  | Operator_marked  (** [operator_authority = true]. *)
  | Unmarked
      (** No such line, or [false]. Anyone allowed to save the declaration's
          visibility may have written these bytes. *)

type declaration = {
  id : string;
  enabled : bool;
  run_id : string;
  package_source : package_source;
  manifest_path : string;
  package : Lane_addon_types.package;
  binding : Yojson.Safe.t;
  webhooks : Lane_webhook_config.t list;
  (** Host-only connections, excluded from the worker input revision. The
      source editor preserves their original TOML; each resolved connection
      has its own authority revision in [Lane_webhook_binding]. *)
  revision : string;
  source_revision : Agent_core_sha256.t;
  (** SHA-256 of the exact declaration bytes, including enabled and comments.
      Matches the declaration editor's source_revision; never a worker key. *)
  source_path : string;
  max_exact_in_flight : exact_in_flight;
  (** {!one_exact_at_a_time} when the declaration has no such key. It is not a
      worker input, so it is outside [revision]. *)
  authority : authority;
  (** Outside [revision]: it changes what the worker may do, not what it runs.
      Reconcile compares a running worker's authority on its own. *)
}

type issue_kind =
  | Invalid_declaration
  | Duplicate_id
  | Unreadable
  | Reconciliation_notice
  | Container_sweep_notice
      (** An engine cleanup issue for the operator. It says nothing about
          whether any particular declaration's worker is running. *)

type issue = {
  source_path : string;
  id : string option;
  kind : issue_kind;
  message : string;
}

type snapshot = {
  declarations : declaration list;
  issues : issue list;
  paths : string list;
  complete : bool;
}

(** Resolve relative manifest and snapshot-file paths from the declaration's
    directory. The semantic revision excludes comments and the source filename,
    and UI-only [package.ui_category], but includes every other resolved package
    field, selected [tool_hooks] and [exact_outputs]
    overrides and ordered binding values. Omitted hooks use the package default;
    [] disables both optional tool-contract hooks. Omitted [exact_outputs] keeps
    every package-declared output; [] disables model-generation outputs for this
    installation. An explicit list selects only unique declared names, in the
    package's canonical order, without supplying schemas or provider settings.
    [declaration.package.exact_outputs] is the effective selection. These two
    choices are independent. [arguments] follow the package's own command, so
    an installation with its own port or path needs no copy of the package; a
    changed value is a changed revision. [enabled] is
    desired worker activity, separate from this payload revision. During the
    accepting deployment stage an absent key retains the current enabled behavior.

    A declaration names its package with exactly one of [package] or
    [manifest_path]. [package = "<name>"] names a package this server carries
    ({!Lane_addon_carried}); it resolves to {!Lane_addon_carried.folder}
    only when that folder holds exactly the carried files, and the declaration
    is refused otherwise. [packages] is [Config_dir_resolver.packages_dir] for
    the server's base path, and [workspace] is that base path: it reads the
    file as {!Declared_authority} [workspace]. *)
val load_file : packages:string -> workspace:string -> path:string -> (declaration, string) result

(** Where [manifest_path] may resolve before it is opened. *)
type manifest_scope =
  | Within_workspace of string
  (** A save from a Keeper or an unauthenticated caller: the resolved
      [manifest_path] has to stay inside this workspace
      ([Lane_addon_manifest.resolve_in_workspace]), whatever the bytes say
      about their authority. *)
  | Declared_authority of string
  (** A declaration file, or bytes the operator saves (RFC
      lane-declaration-operator-authority 6.3): [operator_authority = true]
      reads [manifest_path] where it points; without it the path has to stay
      inside this workspace, as for {!Within_workspace}. [load] and
      [load_file] read this way. *)

(** Validate edited source bytes using the same contract as [load_file].
    Relative paths resolve from the final declaration path; no declaration is
    written. Package manifest reads remain effects owned by the caller. *)
val load_source :
  packages:string -> manifest_scope:manifest_scope -> source_path:string -> source_text:string ->
  (declaration, string) result

(** Read the immediate [.toml] children in deterministic filename order.
    Missing directories are an empty complete configuration. Read failures make
    [complete] false; callers must not infer deletions from that snapshot.
    Malformed files remain in [paths]. Duplicate declared IDs are all excluded
    from [declarations] and reported, without selecting an arbitrary winner.
    Each file is read as {!Declared_authority} [workspace]. An inconsistent
    inventory provides no deployments and cannot authorize removal.
    Independent, stable declaration errors still report their source and
    preserve the valid declarations. *)
val load : packages:string -> workspace:string -> directory:string -> snapshot

val source_authority : string -> (authority, string) result
(** The [operator_authority] line of declaration text, read by the same rule
    as {!load} without resolving the package. [Error] when the text is not a
    TOML table or the line is not a boolean. *)

val source_manifest : directory:string -> string -> (string option, string) result
(** The manifest path the text names, from the folder of declarations. [None]
    when it names a package this server carries. The path is not opened. *)

type package_references = private {
  carried : Lane_addon_carried.id list;
  manifests : string list;
  unread : issue list;
  current : unit -> bool;
}

val package_references : directory:string -> package_references
(** Read every package choice once, without requiring installation. Resolve
    relative manifest paths from their declaration. Before removing an old
    package require [current ()], which also rejects unread declarations,
    linked declaration files and any change in inventory. *)

val declared_carried : directory:string -> Lane_addon_carried.id list * issue list
(** The carried packages the declarations in [directory] name with [package],
    in {!Lane_addon_carried.all} order. Each declaration's package choice is
    read by the same rule as {!load}, without resolving it, so a package
    whose folder is not installed is named too. The issues are the
    declarations whose choice cannot be read, or [directory] when it cannot
    be listed. A missing [directory] names nothing. *)

val browser_source : declaration -> Browser_lane.Backend.t option
(** The browser source [declaration]'s worker serves, [None] for an MCP tool
    package. *)

val directory : config_root:string -> string
(** The Lane directory under a resolved config root: [<config_root>/lane-addons].
    The server, the declaration editor and [masc browser-lane-setup] all read
    declarations from here. *)
