(** The packages installed under the workspace packages folder; discovery never
    starts a worker. Filesystem operations are blocking: call from a system
    thread in Eio. *)
type metadata = {
  id : string;
  title : string;
  revision : string;
  description : string option;
  ui_category : Lane_addon_category.t option;
  carried : Lane_addon_carried.id option;
      (** A candidate from {!Lane_addon_carried.same_package}. In a row
          returned by {!discover}, the path and contents have also passed
          the same installed-package check as a declaration. *)
}
(** Current manifest metadata, including its optional primary navigation
    category. Unknown declared categories remain package issues. *)

val metadata_of_package : Lane_addon_types.package -> metadata

type image_state =
  | Image_available
      (** The engine holds the image the package pins, with the label the
          installation requires: the question Attach asks again. *)
  | Image_unverified of string
      (** The engine could not confirm that image. The string is the engine's
          or the inspector's own reason, read before Attach (#57273). *)

type entry =
  | Package of {
      manifest_path : string;
      metadata : metadata;
      image : image_state option;
        (** What the engine answered when the catalog was listed. [None] is a
            package that runs no container image, or a listing that did not
            ask. *)
    }
  | Issue of { path : string; message : string }
type t = { root : string; entries : entry list }

val discover :
  base_path:string -> root:string ->
  load_package:(path:string -> (metadata, string) result) -> (t, string) result
(** Lists the immediate non-hidden children of [root], the workspace packages
    folder, and nothing else: entries whose name starts with ['.'] are skipped;
    for each folder, [lane.toml] is inspected first and [lane.host.toml] is
    inspected when [lane.toml] is absent. A folder whose manifest loads is one
    Package row carrying the package id and revision; a folder whose manifest
    cannot be read or is refused is one Issue row. Rows stay in sorted folder
    name order (packages first, issues second). Independent packages may
    share an id. A copy of a carried package is an issue when a declaration
    would resolve to another folder or reject the files. The
    catalog never enumerates workspace folders. A missing [root] is an empty
    catalog. The root must resolve inside the workspace, and manifests must
    resolve inside that root before the loader is called. This is a path check,
    not an atomic filesystem sandbox: the loader opens independently, so a
    concurrent writer can replace a checked manifest or ancestor before that
    open, as in the existing preview path. Unreadable/invalid manifests remain
    issues, not empty-success placeholders. Discovery reads manifests only;
    whether the engine holds a package's image is a separate question, answered
    by [record_images]. *)

val record_images : image_state option list -> t -> t
(** [record_images answers catalog] keeps the engine's answers on the package
    rows: one answer per package row in catalog order, none for an issue row.
    The caller asks the engine for every package row first
    ([Lane_addon_worker.inspect_image], the question Attach asks), so a
    package whose pinned image the engine lacks is listed with that reason
    instead of as an installed package that fails only at Attach. Rows keep
    their order. Raises [Invalid_argument] when the answer count is not the
    package row count. *)

val to_json : studio_arguments:string list Lazy.t -> t -> Yojson.Safe.t
(** A carried package addressed by a preset or Music Studio can suggest a run
    and arguments for its declaration. The workspace's project folder is
    requested only when the catalog includes Music Studio.
    A package row carries its answer as ["image"]: [{"state","available"}] or
    [{"state","unverified";"detail",reason}]. A row without an answer carries
    no ["image"] field, so a reader written before the question was asked
    still decodes the catalog. *)
