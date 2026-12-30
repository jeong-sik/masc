(* The opaque cell is identity only, never written. Unlike an immutable box,
   each call has a generative identity even for equal constant instance ids. *)
type installation = {
  installation_id : string;
  run_id : string;
  source_path : string;
  package_id : string;
  hooks : Lane_addon_types.tool_hook list;
  binding : Yojson.Safe.t;
  check : Lane_addon_types.replacement_check;
}
type owner = {
  owner_instance_id : string;
  owner_installation_id : string;
  owner_package_id : string;
  generation : unit ref;
  operator_owned : bool;
  read_tools : string list;
  tool_callers : Lane_addon_types.tool_callers;
  installation : installation option;
}
let create_owner ~installation_id ~package_id ~instance_id =
  { owner_instance_id = instance_id; owner_installation_id = installation_id; owner_package_id = package_id;
    generation = ref (); operator_owned = false; read_tools = [];
    tool_callers = Lane_addon_types.Any_caller; installation = None }
let naming_reads owner ~operator_owned ~read_tools = { owner with operator_owned; read_tools }
let with_tool_callers owner tool_callers = { owner with tool_callers }
let installation_id owner = owner.owner_installation_id
let package_id owner = owner.owner_package_id
let equal_owner left right = left.generation == right.generation
let configured_owner ~owner ~observation_effect ~installation_id ~run_id ~source_path
      ~(package : Lane_addon_types.package) ~binding =
  let installation = Option.bind package.replacement_check (fun check ->
    match observation_effect check.read_tool with
    | Lane_addon_call_context.May_change -> None
    | Reads_only ->
        Some { installation_id; run_id; source_path; package_id=package.id; hooks=package.tool_hooks;
               binding=Yojson.Safe.sort binding; check }) in
  {owner with installation}
let replacement_check owner = Option.map (fun i -> i.check) owner.installation
let belongs_to owner ~run_id ~installation_id ~package_id =
  match owner.installation with
  | None -> false
  | Some i ->
    String.equal i.run_id run_id && String.equal i.installation_id installation_id
    && String.equal i.package_id package_id

let equal_tool_callers left right =
  match left, right with
  | Lane_addon_types.Any_caller, Lane_addon_types.Any_caller
  | Keeper_only, Keeper_only
  | Keeper_with_mac_apps, Keeper_with_mac_apps -> true
  | Any_caller, (Keeper_only | Keeper_with_mac_apps)
  | Keeper_only, (Any_caller | Keeper_with_mac_apps)
  | Keeper_with_mac_apps, (Any_caller | Keeper_only) -> false

let same_installation left right =
  match left.installation, right.installation with
  | Some a, Some b ->
      a.installation_id = b.installation_id && a.run_id = b.run_id
      && a.source_path = b.source_path && a.package_id = b.package_id
      && a.hooks = b.hooks && Yojson.Safe.equal a.binding b.binding && a.check = b.check
      && Bool.equal left.operator_owned right.operator_owned
      && List.equal String.equal left.read_tools right.read_tools
      && equal_tool_callers left.tool_callers right.tool_callers
  | None, _ | Some _, None -> false

type t = { owner : owner; instance_id : string; tool : Mcp_protocol.Mcp_types.tool }

let effect_kind { owner; instance_id = (_ : string); tool } =
  Outside_text_laws.addon_effect owner.operator_owned
    (List.exists (String.equal tool.Mcp_protocol.Mcp_types.name) owner.read_tools)

let tool_callers { owner; instance_id = (_ : string); tool = (_ : Mcp_protocol.Mcp_types.tool) } =
  owner.tool_callers

let is_always_reviewed export = match tool_callers export with
  | Lane_addon_types.Keeper_with_mac_apps -> Outside_text_laws.outward (effect_kind export)
  | Any_caller | Keeper_only -> false

let permits_principal (principal : Lane_addon_call_context.principal) = function
  | Lane_addon_types.Any_caller -> true
  | Lane_addon_types.Keeper_only | Keeper_with_mac_apps ->
      (match principal with
       | Lane_addon_call_context.Keeper _ -> true
       | Authenticated_agent _ | Host_actor _ | Operator | Anonymous -> false)

module Owner_key = struct
  type t = owner
  let equal = equal_owner
  let hash owner = Hashtbl.hash owner.owner_instance_id
end

module Tool_key = struct
  type t = Mcp_protocol.Mcp_types.tool
  let equal left right = left == right
  let hash (tool : t) = Hashtbl.hash tool.Mcp_protocol.Mcp_types.name
end

module Exports = Ephemeron.K2.Make (Owner_key) (Tool_key)
let exports : t Exports.t = Exports.create 0
let exports_mutex = Stdlib.Mutex.create ()

let create ~owner ~tool =
  Stdlib.Mutex.protect exports_mutex (fun () ->
    match Exports.find_opt exports (owner,tool) with
    | Some export -> export
    | None ->
      Exports.clean exports;
      let export = {owner;instance_id=owner.owner_instance_id;tool} in
      Exports.add exports (owner,tool) export;
      export)
;;

type conflict_reason = Reserved_host_name | Multiple_installations
type conflict = { name : string; instances : string list; reason : conflict_reason }
type snapshot = { exports : t list; conflicts : conflict list }

module Names = Map.Make (String)
module Name_set = Set.Make (String)

(* Asked for every tool list. The exports are grouped by name once and the
   host's names, several hundred of them, are gone over once, instead of both
   lists for each name. *)
let isolate ~reserved exports =
  let by_name = List.fold_right (fun (export : t) by_name ->
    Names.update export.tool.name (fun same ->
      Some (export :: Option.value same ~default:[])) by_name) exports Names.empty in
  let taken = List.fold_left (fun taken name ->
    if Names.mem name by_name then Name_set.add name taken else taken) Name_set.empty reserved in
  let conflicts = Names.filter_map (fun name same ->
    let conflict reason =
      Some {name;instances=List.map (fun (export : t) -> export.instance_id) same;reason} in
    if Name_set.mem name taken then conflict Reserved_host_name
    else match same with
      | [] | [_] -> None
      | _ :: _ :: _ -> conflict Multiple_installations) by_name in
  {exports=List.filter (fun (export : t) -> not (Names.mem export.tool.name conflicts)) exports;
   conflicts=List.map snd (Names.bindings conflicts)}
let isolate_name ~reserved ~name exports =
  match List.filter (fun (export : t) -> String.equal export.tool.name name) exports with
  | [ _ ] as only when not (List.exists (String.equal name) reserved) -> only
  | [] | [ _ ] | _ :: _ :: _ -> []
type webhook_route =
  { webhook_run : string
  ; webhook_installation : string
  ; webhook_package : string
  }
let for_webhook route ~reserved exports =
  List.filter (fun (e : t) ->
    belongs_to e.owner ~run_id:route.webhook_run ~installation_id:route.webhook_installation
      ~package_id:route.webhook_package) exports
  |> isolate ~reserved

type webhook_availability = Serving of snapshot | Unavailable | Replaced

let webhook_availability route ~reserved exports =
  let original = for_webhook route ~reserved exports in
  match original with
  | { exports = []; conflicts = [] } ->
    let replacement (export : t) =
      match export.owner.installation with
      | None -> false
      | Some i ->
        String.equal i.installation_id route.webhook_installation
        && String.equal i.package_id route.webhook_package
        && not (String.equal i.run_id route.webhook_run)
    in
    if List.exists replacement exports then Replaced else Unavailable
  | { exports = _; conflicts = _ } -> Serving original

let conflict_to_string conflict =
  Printf.sprintf "%s: %s (instances: %s)" conflict.name
    (match conflict.reason with Reserved_host_name -> "reserved host tool name"
      | Multiple_installations -> "multiple visible installations")
    (String.concat ", " conflict.instances)
