(** The packages installed under the workspace packages folder; discovery never
    starts a worker. Filesystem operations are blocking: call from a system
    thread in Eio. *)
type metadata = {
  id : string;
  title : string;
  revision : string;
  description : string option;
  ui_category : Lane_addon_category.t option;
}
(** Current manifest metadata, including its optional primary navigation
    category. Unknown declared categories remain package issues. *)
type entry =
  | Package of { manifest_path : string; metadata : metadata }
  | Issue of { path : string; message : string }
type t = { root : string; entries : entry list }

val discover :
  base_path:string -> root:string ->
  load_package:(path:string -> (metadata, string) result) -> (t, string) result
(** Lists the immediate children of [root], the workspace packages folder, and
    nothing else: a folder whose lane.toml loads is one Package row carrying the
    package id and revision; a folder whose manifest cannot be read or is refused
    is one Issue row. Folders without a manifest, plain files and anything whose
    manifest resolves outside the workspace are not rows, so the catalog never
    enumerates workspace folders. A missing [root] is an empty catalog. Paths
    are canonicalized and checked inside the workspace before calling the
    loader. This is a path check, not an atomic filesystem sandbox: the loader
    opens independently, so a concurrent writer can replace a checked manifest
    or ancestor before that open, as in the existing preview path.
    Unreadable/invalid manifests remain issues, not empty-success placeholders. *)
val to_json : t -> Yojson.Safe.t
val of_json : Yojson.Safe.t -> (t, string) result
