type requirement = Runtime_check_required | Sandbox_check_required | Declaration_invalid

type group = Group_unread | Group_declared of string option

type t = { name : Keeper_id.Keeper_name.t; group : group; requirements : requirement list }

let requirement_code = function
  | Runtime_check_required -> "runtime_check_required"
  | Sandbox_check_required -> "sandbox_check_required"
  | Declaration_invalid -> "declaration_invalid"

let missing ~base_path ~persisted_names =
  let snapshot = Keeper_types_profile.read_keeper_profile_snapshot ~base_path in
  Keeper_types_profile.snapshot_configured_keeper_names snapshot
  |> List.filter (fun name -> not (List.mem (Keeper_id.Keeper_name.to_string name) persisted_names))
  |> List.map (fun name ->
    let invalid = [ Declaration_invalid; Runtime_check_required; Sandbox_check_required ] in
    match Keeper_types_profile.snapshot_keeper_declaration snapshot (Keeper_id.Keeper_name.to_string name) with
    | Ok { Keeper_types_profile.declared_group; profile_defaults = Ok _ } ->
      { name
      ; group = Group_declared declared_group
      ; requirements = [ Runtime_check_required; Sandbox_check_required ]
      }
    | Ok { Keeper_types_profile.declared_group; profile_defaults = Error _ } ->
      { name; group = Group_declared declared_group; requirements = invalid }
    | Error _ -> { name; group = Group_unread; requirements = invalid })

let declaration_only_key = "declaration_only"

type row_kind = Declaration_row | Runtime_row

(* A keeper list mixes the rows [to_json] builds with the runtime rows built
   from persisted metadata. Only [to_json] writes [declaration_only], always
   [true]; a runtime row does not carry the key. [false] says the same thing as
   the key being absent. *)
let row_kind_of_json json =
  match Json_util.assoc_member_opt declaration_only_key json with
  | None | Some (`Bool false) -> Ok Runtime_row
  | Some (`Bool true) -> Ok Declaration_row
  | Some other ->
    Error
      (Printf.sprintf
         "keeper row %s is not a boolean: %s"
         declaration_only_key
         (Yojson.Safe.to_string other))

(* A runtime row says [group] the same way: null for a declaration that names
   no group, and no key when the group could not be read. *)
let group_fields = function
  | Group_unread -> []
  | Group_declared group -> [ "group", Json_util.string_opt_to_json group ]

let runtime_class = "keeper"
let status = "unbooted"
let phase = Keeper_state_machine.Offline

(* Never started, so nothing has failed: the verdict every runtime row
   carries says the same here. *)
let attention = Keeper_status_bridge_blocker.Attention_clear

let fields row =
  [ "name", `String (Keeper_id.Keeper_name.to_string row.name)
  ; "runtime_class", `String runtime_class
  ; "status", `String status
  ; "phase", `String (Keeper_state_machine.phase_to_string phase)
  ; "registered", `Bool false
  ; "keepalive_running", `Bool false
  ; declaration_only_key, `Bool true
  ; "attention", Keeper_status_bridge_blocker.attention_to_yojson attention
  ; "preparation_requirements", `List (List.map (fun requirement ->
      `String (requirement_code requirement)) row.requirements)
  ]
  @ group_fields row.group

let to_json row = `Assoc (fields row)
