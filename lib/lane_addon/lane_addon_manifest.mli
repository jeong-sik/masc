type error = Invalid_manifest of string | Io_failure of string
val error_to_string : error -> string

type execution_kind = Container_runtime of Lane_addon_types.runtime | Host_runtime

val execution_kind : Otoml.t -> (execution_kind, string) result
(** What a manifest's [runtime] key names. A manifest without the key runs
    in a Docker container. *)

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

val outside_workspace : string
(** The refusal text for a path [resolve_in_workspace] rejects. It names no
    path and does not say whether one exists. *)
