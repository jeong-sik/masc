open Cmdliner
open Result.Syntax

module FC = Patchbay_first_class
module Patch = Patchbay_toml
module Table = Radio_station.Table

let output = Radio_store.Script_verdict.output

type refusal = Invalid_installation | Unreadable_runtime | Invalid_runtime | Runtime_lane | Unreadable_patches

let message = function
  | Invalid_installation -> "Invalid radio installation id"
  | Unreadable_runtime -> "Cannot read runtime.toml"
  | Invalid_runtime -> "Cannot read the radio lane tables in runtime.toml"
  | Runtime_lane ->
    "A runtime.addon_exact_lanes table owns this installation's " ^ output ^
    " output, even when the lane is off"
  | Unreadable_patches -> "Cannot read the Patchbay directory or a patch file"

(* The host rings a patch only when no lane is declared for the output.
   A malformed parent of the table cannot establish its absence. *)
let check_runtime ~config_root ~installation =
  let rec absent path value =
    let* table = Result.map_error (fun _ -> Invalid_runtime) (Table.table "runtime.toml" value) in
    match path with
    | [] -> Error Runtime_lane
    | name :: rest ->
      match Table.find table name with
      | None -> Ok ()
      | Some child -> absent rest child in
  let path = Filename.concat config_root "runtime.toml" in
  let read () =
    match Unix.lstat path with
    | exception Unix.Unix_error (Unix.ENOENT, _, _) -> Ok ()
    | _ ->
      if (Unix.stat path).st_kind <> Unix.S_REG then Error Unreadable_runtime
      else
        let text = In_channel.with_open_bin path In_channel.input_all in
        let* () = if String.is_valid_utf_8 text then Ok () else Error Invalid_runtime in
        let* source = Result.map_error (fun _ -> Invalid_runtime) (Otoml_strings.normalize_editor_source text) in
        let* document = Result.map_error (fun _ -> Invalid_runtime) (Otoml.Parser.from_string_result source) in
        absent [ "runtime"; "addon_exact_lanes"; installation; output ] document in
  try read () with
  | Sys_error _ | Unix.Unix_error _ -> Error Unreadable_runtime
  | Failure _ | Invalid_argument _ -> Error Invalid_runtime

(* Match Patchbay_routing.read_patches. Invalid documents are quarantined.
   An I/O failure can hide an otherwise active listener. *)
let unread (row : Patch.refused_patch) =
  match row.reason with
  | Patch.Refused_dir_error | Refused_io_error -> true
  | Refused_invalid_filename | Refused_not_regular_file | Refused_invalid_toml
  | Refused_invalid_schema | Refused_invalid_graph | Refused_walk_law | Refused_duplicate_id -> false

let routes ~source (patch : Patch.patch_doc) =
  let asks owner ~output_id = FC.equal_module_addr owner source && String.equal output_id output in
  (* The host rings every cable. A walk is eligible to answer, while
     other destinations may hear the same script without a verdict. *)
  let inputs = List.filter_map (fun (cable : Patchbay_signal.cable) ->
      match FC.exact_output_of_port cable.from_jack.port with
      | Some output_id when asks cable.from_jack.owner ~output_id ->
        Some (`String (FC.in_jack_to_string cable.to_jack))
      | Some _ | None -> None) patch.cables in
  match inputs with
  | [] -> None
  | _ :: _ ->
    let heard =
      Patchbay_loop.walks_asked
        { patch_id = patch.id; utilities = patch.utilities; cables = patch.cables } ~asks in
    let digest = Digestif.SHA256.(to_hex (digest_string (Patch.to_toml_string patch))) in
    let route id =
      List.find_map (fun (walk : Patchbay_walks.walk) ->
        if FC.equal_slug id walk.id then
          Some (`Assoc [ "walk", `String (FC.slug_to_string id); "keeper", `String walk.keeper ])
        else None) patch.walks in
    let walks = List.sort_uniq FC.compare_slug heard |> List.filter_map route in
    Some (`Assoc [ "patch", `String patch.id; "digest", `String digest;
                   "inputs", `List inputs; "walks", `List walks ])

let inspect ~config_root ~installation ~replace =
  let* installation =
    Result.map_error (fun _ -> Invalid_installation) (Radio_station.Text.slug installation) in
  let* () = if config_root = "" then Error Unreadable_patches else Ok () in
  let* () = check_runtime ~config_root ~installation in
  let scan = Patch.scan_dir ~config_root in
  if List.exists unread scan.refused_patches then Error Unreadable_patches
  else
    let source = FC.Mod_addon { run_id = installation; installation_id = installation } in
    let listeners (patch : Patch.patch_doc) =
      if patch.enabled && not (replace && String.equal installation patch.id)
      then routes ~source patch
      else None in
    Ok (`List (List.filter_map listeners scan.active_patches))

let run config_root installation replace =
  match inspect ~config_root ~installation ~replace with
  | Ok result -> print_endline (Yojson.Safe.to_string result); 0
  | Error error -> prerr_endline (message error); 1

let command =
  let required_arg name doc = Arg.(required & opt (some string) None & info [ name ] ~doc) in
  let root = required_arg "config-root" "Directory containing runtime.toml and patches/." in
  let installation = required_arg "installation" "Station id and run id." in
  let replace = Arg.(value & flag & info [ "replace-station-patch" ]
                       ~doc:"Omit the station patch that publication will replace.") in
  Cmd.v (Cmd.info "radio-patchbay-routes" ~doc:"List the patches wired to radio scripts and the walks that can answer.")
    Term.(const run $ root $ installation $ replace)

let main arguments =
  let argv = Array.of_list ("radio-patchbay-routes" :: arguments) in
  if Cmd.eval' ~argv command = 0 then 0 else 1
