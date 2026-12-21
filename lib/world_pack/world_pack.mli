(** Content-Addressed Worldview Export/Import Packager, `<base-path>` Sync
    Planner, and Externalized Dry-Wit Micro-Copy Loader.

    Guarantees:
    1. Prompts, Keeper personas, farm charters, constitutions, and TUI status
       humor live strictly outside OCaml source files (TOML / Markdown / XML)
       and travel together inside a SHA-256-verified `world_bundle`.
    2. `<base-path>` backups and cross-machine sync plans compute minimal
       content-addressed deltas while excluding secret keys, sockets, and
       ephemeral temp files. *)

type asset_kind =
  | Asset_constitution_xml
  | Asset_charter_toml
  | Asset_keeper_persona_toml
  | Asset_prompt_markdown
  | Asset_wit_catalog_toml

type bundle_asset = {
  logical_path : string;
  kind : asset_kind;
  sha256 : string;
  content : string;
}

type world_bundle = {
  format_version : int;
  world_id : string;
  title : string;
  bundle_sha256 : string;
  assets : bundle_asset list;
}

val export_world_bundle :
  world_id:string ->
  title:string ->
  raw_assets:(string * asset_kind * string) list ->
  (world_bundle, string) result

val bundle_to_yojson : world_bundle -> Yojson.Safe.t

val encode_bundle_json : world_bundle -> string

val import_bundle_json : string -> (world_bundle, string) result

type file_record = {
  rel_path : string;
  byte_size : int;
  sha256 : string;
}

type sync_op =
  | Sync_upload_new of file_record
  | Sync_upload_modified of {
      local : file_record;
      remote_sha256 : string;
    }
  | Sync_retain_identical of string
  | Sync_prune_remote_orphan of string
  | Sync_excluded_sensitive_or_ephemeral of {
      rel_path : string;
      reason : string;
    }

val plan_base_path_sync :
  local_files:file_record list ->
  remote_files:file_record list ->
  sync_op list

type locale =
  | Locale_ko
  | Locale_en

type wit_entry = {
  key : string;
  ko : string;
  en : string;
}

type wit_catalog

val parse_wit_catalog_toml : string -> (wit_catalog, string) result

val lookup_wit :
  wit_catalog ->
  locale:locale ->
  key:string ->
  string option

val sync_op_to_yojson : sync_op -> Yojson.Safe.t
