module C = Machine_controller_contract
module Export = Lane_addon_tool_export
module Mcp = Mcp_protocol.Mcp_types
open Result.Syntax

type t =
  | Load
  | Eject
  | Screen
  | Press
  | Step
  | Save
  | Restore
  | Delete
  | Peek
  | Meta
  | Inventory
  | Click
  | Pass
  | Change_disk
  | Export_disk
  | Checkpoint_info
  | Ram_diff
  | Step_until_change
[@@deriving enumerate]

let name = function
  | Load -> "masc_machine_load"
  | Eject -> "masc_machine_eject"
  | Screen -> "masc_machine_screen"
  | Press -> "masc_machine_press"
  | Step -> "masc_machine_step"
  | Save -> "masc_machine_save"
  | Restore -> "masc_machine_restore"
  | Delete -> "masc_machine_delete"
  | Peek -> "masc_machine_peek"
  | Meta -> "masc_machine_meta"
  | Inventory -> "masc_machine_inventory"
  | Click -> "masc_machine_click"
  | Pass -> "masc_machine_pass"
  | Change_disk -> "masc_machine_change_disk"
  | Export_disk -> "masc_machine_export_disk"
  | Checkpoint_info -> "masc_machine_checkpoint_info"
  | Ram_diff -> "masc_machine_ram_diff"
  | Step_until_change -> "masc_machine_step_until_change"
;;

let of_name value = List.find_opt (fun tool -> String.equal (name tool) value) all
let names = List.map name all

type worker =
  | Dos of C.dos_tool
  | Msx of Msx_tool.t

let worker_name = function
  | Dos tool -> C.dos_tool_name tool
  | Msx tool -> Msx_tool.name tool
;;

let worker_of_name value =
  match C.dos_tool_of_name value with
  | Some tool -> Some (Dos tool)
  | None -> Option.map (fun tool -> Msx tool) (Msx_tool.of_name value)
;;

(* Every pair is written out, so a new machine or a new tool says here what it
   means. *)
let workers tool (machine : Machine_lane.t) =
  match tool, machine with
  | Load, Dos -> [ Dos C.Dos_load ]
  | Load, Msx -> [ Msx Msx_tool.Load ]
  | Eject, Dos -> [ Dos C.Dos_eject ]
  | Eject, Msx -> [ Msx Msx_tool.Eject ]
  | Screen, Dos -> [ Dos C.Dos_screen ]
  | Screen, Msx -> [ Msx Msx_tool.Screen ]
  (* keys and text *)
  | Press, Dos -> [ Dos C.Dos_press; Dos C.Dos_type ]
  | Press, Msx -> [ Msx Msx_tool.Press ]
  | Step, Dos -> [ Dos C.Dos_step ]
  | Step, Msx -> [ Msx Msx_tool.Step ]
  | Save, Dos -> [ Dos C.Dos_save ]
  | Save, Msx -> [ Msx Msx_tool.Save ]
  | Restore, Dos -> [ Dos C.Dos_restore ]
  | Restore, Msx -> [ Msx Msx_tool.Restore ]
  | Delete, Dos -> [ Dos C.Dos_delete ]
  | Delete, Msx -> [ Msx Msx_tool.Delete ]
  | Peek, Dos -> [ Dos C.Dos_peek ]
  | Peek, Msx -> [ Msx Msx_tool.Peek ]
  | Meta, Dos -> [ Dos C.Dos_meta ]
  | Meta, Msx -> [ Msx Msx_tool.Meta ]
  | Inventory, Dos -> [ Dos C.Dos_inventory ]
  | Inventory, Msx -> [ Msx Msx_tool.Meta ]
  | Click, Dos -> [ Dos C.Dos_click ]
  | Click, Msx -> []
  | Pass, Dos -> [ Dos C.Dos_pass ]
  | Pass, Msx -> []
  | Change_disk, Dos -> []
  | Change_disk, Msx -> [ Msx Msx_tool.Change_disk ]
  | Export_disk, Dos -> []
  | Export_disk, Msx -> [ Msx Msx_tool.Export_disk ]
  | Checkpoint_info, Dos -> []
  | Checkpoint_info, Msx -> [ Msx Msx_tool.Checkpoint_info ]
  | Ram_diff, Dos -> []
  | Ram_diff, Msx -> [ Msx Msx_tool.Ram_diff ]
  | Step_until_change, Dos -> []
  | Step_until_change, Msx -> [ Msx Msx_tool.Step_until_change ]
;;

let all_workers tool = List.concat_map (workers tool) Machine_lane.all

let names_reaching exported =
  List.filter_map (fun tool ->
    if List.exists (fun worker -> List.mem (worker_name worker) exported) (all_workers tool)
    then Some (name tool) else None) all
;;

let machine_field = "machine"

type call = { worker : worker; arguments : Yojson.Safe.t }

(* ---------- arguments ---------- *)

let given fields key = List.mem_assoc key fields

(* [taken] are the arguments the worker knows by the same name. *)
let send worker ~taken fields =
  match List.find_opt (fun (key, _) -> not (List.mem key taken)) fields with
  | None -> Ok { worker; arguments = `Assoc fields }
  | Some (key, _) ->
    let beside = match taken with
      | [] -> "takes no other argument"
      | _ :: _ -> "takes " ^ String.concat ", " taken in
    Error (Printf.sprintf "%s is not an argument of this call: for this machine it %s" key beside)
;;

let renamed ~from ~into fields =
  List.map (fun (key, value) -> (if String.equal key from then into else key), value) fields
;;

(* How long a key is down when only the length of the call is said. *)
let tap_frames = Tool_defaults.Masc_msx_press.hold_frames.default

(* An MSX has no tool that types. Each character is the tap of its key, and a
   capital is two keys at once, which a row of taps cannot hold. *)
let msx_keys_of_text text =
  let key = function
    | ' ' -> Ok "space"
    | '\n' -> Ok "return"
    | 'A' .. 'Z' as capital ->
      Error
        (Printf.sprintf
           "text on msx taps one key at a time, so it has no capital %C: press keys [\"shift\", %S] \
            together for one" capital (String.make 1 (Char.lowercase_ascii capital)))
    | character when Char.code character < 128 -> Ok (String.make 1 character)
    | _ -> Error "text on msx takes ASCII characters only"
  in
  String.fold_right
    (fun character keys ->
      let* keys = keys in
      let+ key = key character in
      key :: keys)
    text (Ok [])
;;

let press machine fields =
  match (machine : Machine_lane.t), List.assoc_opt "keys" fields, List.assoc_opt "text" fields with
  | _, Some _, Some _ -> Error "give keys or text, not both"
  | _, None, None -> Error "give keys or text"
  | Dos, Some _, None ->
    let one_by_one = List.assoc_opt "sequence" fields = Some (`Bool true) in
    let fields =
      if given fields "hold_frames" then fields
      else if given fields "frames" || one_by_one then fields @ [ "hold_frames", `Int tap_frames ]
      (* Without a length it says nothing that the worker does not do anyway. *)
      else List.filter (fun field -> field <> ("sequence", `Bool false)) fields in
    send (Dos C.Dos_press) fields
      ~taken:[ "keys"; "hold_frames"; "frames"; "sequence"; "include_frame" ]
  (* It waits for the program between characters, so it has no length to say. *)
  | Dos, None, Some _ -> send (Dos C.Dos_type) fields ~taken:[ "text"; "include_frame" ]
  | Msx, Some _, None ->
    send (Msx Msx_tool.Press) fields ~taken:[ "keys"; "hold_frames"; "frames"; "sequence" ]
  | Msx, None, Some (`String text) ->
    let* keys = msx_keys_of_text text in
    let* { worker; arguments = (_ : Yojson.Safe.t) } =
      send (Msx Msx_tool.Press) fields ~taken:[ "text"; "hold_frames"; "frames" ] in
    let rest = List.remove_assoc "text" fields in
    Ok { worker
       ; arguments = `Assoc
           (("keys", `List (List.map (fun key -> `String key) keys)) :: ("sequence", `Bool true) :: rest) }
  | Msx, None, Some (`Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `Assoc _ | `List _) ->
    Error "text must be one string"
;;

let arguments_of tool (machine : Machine_lane.t) fields =
  let no_such_tool () =
    Error (Printf.sprintf "%s is not for %s" (name tool) (Machine_lane.to_wire machine)) in
  match tool, machine with
  | Load, (Dos | Msx) when not (given fields "program") ->
    Error ("program is required: " ^ name Inventory ^ " lists the names")
  | Load, Dos ->
    send (Dos C.Dos_load) fields ~taken:[ "program"; "boot"; "discard_previous_autosave" ]
  | Load, Msx ->
    let+ { worker; arguments = (_ : Yojson.Safe.t) } =
      send (Msx Msx_tool.Load) fields ~taken:[ "program"; "roms_dir"; "sound_cartridge" ] in
    { worker; arguments = `Assoc (renamed ~from:"program" ~into:"cart" fields) }
  | Eject, Dos -> send (Dos C.Dos_eject) fields ~taken:[]
  | Eject, Msx -> send (Msx Msx_tool.Eject) fields ~taken:[]
  | Screen, Dos ->
    send (Dos C.Dos_screen) fields
      ~taken:[ "include_frame"; "include_pad"; "include_files"; "include_ints" ]
  | Screen, Msx -> send (Msx Msx_tool.Screen) fields ~taken:[ "sprites" ]
  | Press, (Dos | Msx) -> press machine fields
  | Step, Dos -> send (Dos C.Dos_step) fields ~taken:[ "frames"; "include_frame" ]
  (* The worker's own [include_frame] answers raw pixels for the spectator. *)
  | Step, Msx -> send (Msx Msx_tool.Step) fields ~taken:[ "frames" ]
  | Save, Dos -> send (Dos C.Dos_save) fields ~taken:[ "slot" ]
  | Save, Msx -> send (Msx Msx_tool.Save) fields ~taken:[ "slot" ]
  | Restore, Dos ->
    send (Dos C.Dos_restore) fields
      ~taken:[ "slot"; "limit"; "cursor"; "discard_previous_autosave" ]
  | Restore, Msx -> send (Msx Msx_tool.Restore) fields ~taken:[ "slot"; "limit"; "cursor" ]
  | Delete, Dos -> send (Dos C.Dos_delete) fields ~taken:[ "slot" ]
  | Delete, Msx -> send (Msx Msx_tool.Delete) fields ~taken:[ "slot" ]
  | Peek, Dos -> send (Dos C.Dos_peek) fields ~taken:[ "address"; "length" ]
  | Peek, Msx -> send (Msx Msx_tool.Peek) fields ~taken:[ "address"; "length" ]
  | Meta, Dos -> send (Dos C.Dos_meta) fields ~taken:[]
  | Meta, Msx -> send (Msx Msx_tool.Meta) fields ~taken:[]
  | Inventory, Dos -> send (Dos C.Dos_inventory) fields ~taken:[]
  | Inventory, Msx ->
    let+ { worker; arguments = (_ : Yojson.Safe.t) } = send (Msx Msx_tool.Meta) fields ~taken:[] in
    { worker; arguments = `Assoc [ "include_inventory", `Bool true ] }
  | Click, Dos ->
    send (Dos C.Dos_click) fields ~taken:[ "x"; "y"; "buttons"; "include_frame" ]
  | Pass, Dos -> send (Dos C.Dos_pass) fields ~taken:[ "to" ]
  | Change_disk, Msx -> send (Msx Msx_tool.Change_disk) fields ~taken:[ "disk" ]
  | Export_disk, Msx -> send (Msx Msx_tool.Export_disk) fields ~taken:[ "filename" ]
  | Checkpoint_info, Msx -> send (Msx Msx_tool.Checkpoint_info) fields ~taken:[ "slot" ]
  | Ram_diff, Msx -> send (Msx Msx_tool.Ram_diff) fields ~taken:[]
  | Step_until_change, Msx ->
    send (Msx Msx_tool.Step_until_change) fields
      ~taken:[ "max_frames"; "sample_interval_frames"; "stable_samples"; "cell_threshold" ]
  | (Click | Pass), Msx
  | (Change_disk | Export_disk | Checkpoint_info | Ram_diff | Step_until_change), Dos ->
    no_such_tool ()
;;

let machine_of fields =
  let known () = String.concat " or " (List.map Machine_lane.to_wire Machine_lane.all) in
  match List.assoc_opt machine_field fields with
  | Some (`String raw) ->
    Option.to_result (Machine_lane.of_wire raw)
      ~none:(Printf.sprintf "there is no machine %S: give %s" raw (known ()))
  | None | Some (`Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `Assoc _ | `List _) ->
    Error ("machine is required: " ^ known ())
;;

let call tool (arguments : Yojson.Safe.t) =
  match arguments with
  | `Assoc fields ->
    (* A null says the same as an argument left out. *)
    let fields = List.filter (fun (_, value) -> value <> `Null) fields in
    let* machine = machine_of fields in
    arguments_of tool machine (List.remove_assoc machine_field fields)
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
    Error "arguments must be an object"
;;

(* ---------- one caller's tools ---------- *)

type served =
  { tool : t
  ; definition : Mcp.tool
  ; exports : (worker * Export.t) list
  }

let served_name served = served.definition.Mcp.name
let arguments_schema served =
  (Tool_definition_embedded.schema (name served.tool)).Masc_domain.input_schema
;;

let served_exports served = List.map snd served.exports

(* A package that asks for a narrower caller, or a person's answer to every
   call, keeps its own tools: merged, they would lose that. *)
let worker_of (export : Export.t) =
  match Export.tool_callers export with
  | Lane_addon_types.Any_caller -> worker_of_name export.tool.Mcp.name
  | Keeper_only | Keeper_with_mac_apps -> None
;;

let merges export = Option.is_some (worker_of export)

let replace_field key change = function
  | `Assoc fields ->
    `Assoc (List.map (fun (name, value) ->
      name, if String.equal name key then change value else value) fields)
  | (`Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _) as other -> other
;;

let with_machines machines schema =
  let wire = `List (List.map (fun machine -> `String (Machine_lane.to_wire machine)) machines) in
  replace_field "properties" (replace_field machine_field (replace_field "enum" (fun _ -> wire))) schema
;;

let annotations exports =
  let reads_only (export : Export.t) =
    match export.tool.Mcp.annotations with
    | Some { Mcp.read_only_hint = Some reads; _ } -> reads
    | Some { Mcp.read_only_hint = None; _ } | None -> false in
  { Mcp.title = None
  ; read_only_hint = Some (List.for_all reads_only exports)
  ; destructive_hint = None
  ; idempotent_hint = None
  ; open_world_hint = None
  }
;;

let serve tool held =
  let reach = all_workers tool in
  match List.filter (fun (worker, _) -> List.mem worker reach) held with
  | [] -> None
  | exports ->
    let machines = List.filter (fun machine ->
      List.exists (fun worker -> List.mem_assoc worker exports) (workers tool machine))
      Machine_lane.all in
    let schema : Masc_domain.tool_schema = Tool_definition_embedded.schema (name tool) in
    Some
      { tool
      ; exports
      ; definition =
          { Mcp.name = schema.name
          ; description = Some schema.description
          ; input_schema = with_machines machines schema.input_schema
          ; output_schema = None
          ; title = None
          ; annotations = Some (annotations (List.map snd exports))
          ; icon = None
          ; execution = None
          }
      }
;;

let merge exports =
  let held = List.filter_map (fun export ->
    Option.map (fun worker -> worker, export) (worker_of export)) exports in
  List.filter_map (fun tool -> serve tool held) all
;;

let effect_kind served =
  match List.sort_uniq Stdlib.compare (List.map Export.effect_kind (served_exports served)) with
  | [ kind ] -> kind
  | [] | _ :: _ :: _ -> Outside_text_laws.Writes_outside
;;

type refusal =
  | Invalid of string
  | Not_served of { machine : Machine_lane.t; worker : string }

let machine_of_worker = function
  | Dos (_ : C.dos_tool) -> Machine_lane.Dos
  | Msx (_ : Msx_tool.t) -> Machine_lane.Msx
;;

let route served arguments =
  let* { worker; arguments } =
    Result.map_error (fun message -> Invalid message) (call served.tool arguments) in
  match List.assoc_opt worker served.exports with
  | Some export -> Ok (export, arguments)
  | None -> Error (Not_served { machine = machine_of_worker worker; worker = worker_name worker })
;;

let not_serving ~conflicts ~unready asked =
  let workers = match of_name asked with
    | Some tool -> List.map worker_name (all_workers tool)
    | None -> [ asked ] in
  let conflict = List.find_opt (fun (conflict : Export.conflict) ->
    List.mem conflict.name workers) conflicts in
  match conflict with
  | Some conflict -> Some (Export.conflict_to_string conflict)
  | None ->
    Lane_addon_unready.summary
      (List.filter (fun (unready : Lane_addon_unready.t) ->
         List.exists (fun worker -> List.mem worker unready.declared_tools) workers) unready)
;;

let refusal_message ~conflicts ~unready served = function
  | Invalid message -> message
  | Not_served { machine; worker } ->
    let why = Option.value (not_serving ~conflicts ~unready worker)
        ~default:"this caller has no such tool there" in
    Printf.sprintf "%s does not reach %s: %s" (served_name served) (Machine_lane.to_wire machine) why
;;
