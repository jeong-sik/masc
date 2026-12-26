(** Add-on package wire codecs: the installed packages and a preview of one. *)

val lane_addon_package_catalog_path : unit -> string

val lane_addon_package_preview_path : manifest_path:string -> string

(* Installed packages only: no folder rows, no parent to walk to (#56655). *)
type registration = { run_id : string; arguments : string list }
type carried_package = { name : string; registration : registration option }

type addon_catalog_entry =
  | Catalog_issue of { path : string; message : string }
  | Catalog_package of {
      manifest_path : string;
      carried : carried_package option;
      id : string;
      title : string;
      revision : string;
      description : string option;
      ui_category : string option;
    }

type addon_package_catalog = {
  root : string;
  entries : addon_catalog_entry list;
}

type image_state = Available | Unverified of string
type execution = Host_process | Container of { image : string; state : image_state }

type addon_package_preview = {
  impact : Wire_addon_impact.t;
  manifest_path : string;
  id : string;
  revision : string;
  title : string;
  ui_category : string option;
  execution : execution;
  execution_revision : string;
  command : string list;
  directory : string option;
}

val decode_addon_package_catalog :
  Yojson.Safe.t -> (addon_package_catalog, string) result

val decode_addon_package_preview :
  Yojson.Safe.t -> (addon_package_preview, string) result
