type error = Invalid_manifest of string | Io_failure of string
val error_to_string : error -> string

type observation = private {
  manifest_path : string;
  files : Lane_addon_package_files.t list;
  package : Lane_addon_types.package;
}

val observe : path:string -> (observation, error) result
(** Returns the approved manifest name and the actual inputs used to build
    the package. A reader composing a larger transaction can check the full
    set again before returning it, independently of cache residency. *)

type refusal = { error : error; inputs : Lane_addon_package_files.t list }

val observe_with :
  inputs:Lane_addon_package_files.t list -> path:string -> (observation, refusal) result
(** A rejection can change which worker is stopped. Preserve the manifest,
    schemas and caller's inputs on either outcome for a larger observation. *)

val load : path:string -> (Lane_addon_types.package, error) result
(** A package is runtime data. Its canonical manifest directory owns relative
    package files; no embedded configuration or domain dispatch is required. *)

val with_arguments : Lane_addon_types.package -> string list -> (Lane_addon_types.package, string) result
(** The package with these words after its own command. The whole command has
    to pass the checks that a manifest's command passes. *)

val observe_in_workspace :
  workspace:string -> string -> string option * Lane_addon_package_files.t list
(** Resolve with the same confinement as {!resolve_in_workspace} and retain
    just the resolution facts needed to confirm the decision. *)

val resolve_in_workspace : workspace:string -> string -> string option
(** [Some resolved] when [path] names an existing entry inside [workspace]. A
    relative name is read against [workspace]. The whole path resolves the way
    the kernel opens it, a link before the [..] that follows it, so a link
    inside the workspace cannot point out of it and [resolved] is the file the
    path opens. A path that does not exist is [None]. Callers check a manifest
    path a request named with this before [load] opens it, so a refusal never
    depends on what sits at a path outside the workspace. *)

val resolve_for_preview :
  access:Lane_addon_sources.access -> confidential:(string -> bool) ->
  base_path:string -> workspace:string -> string -> string option
(** The file a package preview opens for [path]. A preview quotes that file,
    also when it is no manifest, so the reader decides which files there are:
    - an installed package of [base_path], for every reader;
    - any file inside [workspace], for the operator;
    - for another reader a file that the workspace file route serves. It is
      named relative to [workspace], and [confidential], that route's refusal of
      one path component, refuses no component of [path] or of the file [path]
      opens. It refuses [.masc], where the folders of the Keepers stand.

    [None] does not say whether a refused path exists. *)

val outside_workspace : string
(** The refusal text for a path that {!resolve_in_workspace} or
    {!resolve_for_preview} rejects. It names no path and does not say whether
    one exists. *)
