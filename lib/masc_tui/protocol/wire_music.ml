open Json_decode_fields
open Wire_common

type capabilities = {
  revision : string option;
  base_path : string;
  masc_root : string;
  lanes : (string * string) list;
}

let capabilities_path = "/api/v1/music/capabilities"

let decode_capabilities json =
  let ( let* ) = Result.bind in
  let* version = required_int_field json "protocol" in
  if version <> 1 then Error "Unsupported Music Studio protocol"
  else
    let* installed = required_bool_field json "installed" in
    let* revision =
      if installed then Result.map Option.some (required_nonblank_string json "revision")
      else Ok None in
    let* workspace = required_object_field json "workspace" in
    let* base_path = required_nonblank_string workspace "base_path" in
    let* masc_root = required_nonblank_string workspace "masc_root" in
    let* rows = required_list_field json "lanes" in
    let decode row =
      let* id = required_nonblank_string row "instance_id" in
      let* incarnation = required_nonblank_string row "incarnation" in
      Ok (id, incarnation) in
    let* lanes = decode_list "lanes" decode rows in
    Ok { revision; base_path; masc_root; lanes }

let studio_instance (row : Wire_runtime.addon_instance) =
  match row.runtime_presence, row.phase with
  | Addon_live, (Addon_attached | Addon_observing)
    when String.equal row.addon_id "music-studio"
         && Option.equal String.equal row.config_declaration_id (Some "music-studio") ->
      Some row.instance_id
  | Addon_live, (Addon_attached | Addon_observing | Addon_detaching | Addon_detached
                | Addon_failed | Addon_phase_other _)
  | Addon_retained, _ -> None
