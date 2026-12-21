(** Content-addressed worldview export and import, and the dry-wit micro-copy
    loader.

    Prompts, Keeper personas, farm charters, constitutions, and TUI status
    humor live outside OCaml source files (TOML / Markdown / XML) and travel
    together inside a SHA-256-verified [world_bundle]. *)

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
