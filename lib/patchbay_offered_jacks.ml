(* The jacks a reader may wire outside any patch, and what was read to name
   them. GraphQL [patchbay] and the person's MCP tool [masc_my_patch_jacks]
   call [load], so both name the same jacks for the same reader. *)

module StringSet = Set.Make (String)
module Patch_store = Patchbay_patch_store

type out_jack_view = {
  jack : Patchbay_first_class.out_jack;
  produced : bool;
}

type tool_category =
  | Toolcat_plan
  | Toolcat_operator
  | Toolcat_run
  | Toolcat_agent
  | Toolcat_task
  | Toolcat_state
  | Toolcat_control
  | Toolcat_timeline
  | Toolcat_schedule
  | Toolcat_code
  | Toolcat_misc
  | Toolcat_wiki
  | Toolcat_external
  | Toolcat_inline
  | Toolcat_keeper_task
  | Toolcat_goal
  | Toolcat_board
  | Toolcat_keeper
  | Toolcat_mcp
  | Toolcat_tool
[@@deriving enumerate]

type tool_port_view = {
  tool_name : string;
  category : tool_category;
  tool_out_ports : string list;
  tool_out_jacks : out_jack_view list;
}

type module_port_view = {
  module_addr : Patchbay_first_class.module_addr;
  finished : bool;
  module_out_jacks : out_jack_view list;
}

type addon_port_view = {
  run_id : string;
  installation_id : string;
  addon_enabled : bool;
  addon_title : string;
  outputs : string list;
  actions : string list;
  input_actions : string list;
  addon_in_jacks : Patchbay_first_class.in_jack list;
  addon_in_ports : string list;
  addon_out_ports : string list;
  addon_out_jacks : out_jack_view list;
}

(* ------------------------------------------------------------------------- *)
(* Out jacks of a module                                                     *)
(* ------------------------------------------------------------------------- *)

(* An offered jack is one a saved cable may name: each is built and checked by
   the grammar the save path uses, so a module or port that grammar refuses is
   not offered. [rings] is [Patchbay_jack_rings.can_ring] applied to the
   place the jack is in, the answer a cable from the same jack gives there. *)
let offered_out_jack_view ~rings owner port =
  let jack_val = { Patchbay_first_class.owner; port } in
  match Patchbay_first_class.validate_out_jack jack_val with
  | Ok () ->
      Some
        {
          jack = jack_val;
          produced = rings jack_val;
        }
  | Error _ -> None

(* The wiring laws ([Patchbay_wiring]) let [out.connector_message] go only to the
   same Keeper's [in.connector_turn], and [out.connector_answer] only to its
   [in.connector_reply]. A patch holds both cables or neither. [out.tool_input]
   goes only to the same Keeper's [in.tool_run]. *)
let out_jack_authority jack =
  match Patchbay_jack_rings.source jack with
  | Patchbay_jack_rings.Connector_path ->
      Patchbay_first_class.port_authority Patchbay_first_class.In_connector_turn
  | Patchbay_jack_rings.Tool_input ->
      Patchbay_first_class.port_authority Patchbay_first_class.In_tool_run
  | Patchbay_jack_rings.Owner_mention -> Patchbay_first_class.Operator_patch
  | Patchbay_jack_rings.Observer
  | Patchbay_jack_rings.Utility_output
  | Patchbay_jack_rings.Addon_output (_ : string)
  | Patchbay_jack_rings.Addon_exact (_ : string)
  | Patchbay_jack_rings.Addon_action (_ : string)
  | Patchbay_jack_rings.Addon_any ->
      Patchbay_first_class.Any_patch

(* How a jack outside any patch rings, for the add-ons in [installed]. *)
let rings_outside_patch ~installed =
  Patchbay_jack_rings.can_ring ~installed Patchbay_jack_rings.Outside_patch

let static_out_ports =
  [
    Patchbay_first_class.Out_turn_closed;
    Patchbay_first_class.Out_approval_requested;
    Patchbay_first_class.Out_approval_approved;
    Patchbay_first_class.Out_approval_rejected;
    Patchbay_first_class.Out_task_submitted;
    Patchbay_first_class.Out_task_created;
    Patchbay_first_class.Out_task_claimed;
    Patchbay_first_class.Out_task_started;
    Patchbay_first_class.Out_task_done;
    Patchbay_first_class.Out_task_cancelled;
    Patchbay_first_class.Out_verdict_approved;
    Patchbay_first_class.Out_verdict_rejected;
    Patchbay_first_class.Out_verdict_stopped;
    Patchbay_first_class.Out_group_all_idle;
    Patchbay_first_class.Out_check_passed;
    Patchbay_first_class.Out_check_failed;
    Patchbay_first_class.Out_check_stopped;
    Patchbay_first_class.Out_check_invalid;
    Patchbay_first_class.Out_connector_message;
    Patchbay_first_class.Out_owner_mention;
    Patchbay_first_class.Out_connector_answer { review = None };
    Patchbay_first_class.Out_tool_input { judge = None };
    Patchbay_first_class.Out_goal_phase_changed;
    Patchbay_first_class.Out_goal_executing;
    Patchbay_first_class.Out_goal_verifying;
    Patchbay_first_class.Out_goal_awaiting_confirmation;
    Patchbay_first_class.Out_goal_completed;
    Patchbay_first_class.Out_goal_blocked;
    Patchbay_first_class.Out_goal_paused;
    Patchbay_first_class.Out_goal_dropped;
    Patchbay_first_class.Out_goal_measured;
    Patchbay_first_class.Out_goal_criterion_reviewed;
    Patchbay_first_class.Out_panel_settled;
    Patchbay_first_class.Out_panel_degraded;
    Patchbay_first_class.Out_board_post_published;
    Patchbay_first_class.Out_board_comment_published;
    Patchbay_first_class.Out_board_upvoted;
    Patchbay_first_class.Out_schedule_tick;
    Patchbay_first_class.Out_tool_called;
    Patchbay_first_class.Out_tool_succeeded;
    Patchbay_first_class.Out_tool_failed;
    Patchbay_first_class.Out_utility_fire;
    Patchbay_first_class.Out_all;
  ]

let offered_out_jacks_of_owner ~rings owner =
  List.filter_map
    (offered_out_jack_view ~rings owner)
    static_out_ports

(* ------------------------------------------------------------------------- *)
(* Tools                                                                     *)
(* ------------------------------------------------------------------------- *)

let category_of_module_tag = function
  | Tool_dispatch.Mod_plan -> Toolcat_plan
  | Tool_dispatch.Mod_operator -> Toolcat_operator
  | Tool_dispatch.Mod_run -> Toolcat_run
  | Tool_dispatch.Mod_agent -> Toolcat_agent
  | Tool_dispatch.Mod_task -> Toolcat_task
  | Tool_dispatch.Mod_state -> Toolcat_state
  | Tool_dispatch.Mod_control -> Toolcat_control
  | Tool_dispatch.Mod_agent_timeline -> Toolcat_timeline
  | Tool_dispatch.Mod_schedule -> Toolcat_schedule
  | Tool_dispatch.Mod_code_query -> Toolcat_code
  | Tool_dispatch.Mod_misc -> Toolcat_misc
  | Tool_dispatch.Mod_wiki -> Toolcat_wiki
  | Tool_dispatch.Mod_external -> Toolcat_external
  | Tool_dispatch.Mod_inline -> Toolcat_inline
  | Tool_dispatch.Mod_keeper_task -> Toolcat_keeper_task

module Tool_inventory = Tool_dispatch.Snapshot

let category_of_tool_name inventory name =
  if Option.is_some (Tool_name.Task_name.of_string name) then Toolcat_task
  else if Option.is_some (Tool_name.Goal_name.of_string name) then Toolcat_goal
  else if Option.is_some (Tool_name.Board_name.of_string name) then Toolcat_board
  else if Option.is_some (Tool_name.Operator_name.of_string name) then
    Toolcat_operator
  else
    match Tool_inventory.lookup_tag inventory name with
    | Some tag -> category_of_module_tag tag
    | None -> (
        match Tool_catalog.keeper_column name with
        | Some _ -> Toolcat_keeper
        | None -> if Tool_catalog.is_public_mcp name then Toolcat_mcp else Toolcat_tool)

let offered_in_jack target port =
  let jack = { Patchbay_first_class.target; port } in
  match Patchbay_first_class.validate_in_jack jack with
  | Ok () -> Some jack
  | Error _ -> None

(* Every tool jack outside a patch has an observer independently of
   installed add-ons. Reuse the registered tools for the life of their
   publication. Compare the complete list of reader-visible exports before
   reusing a merged view. Keep only the last list alive. Other readers can
   reuse an earlier view while its selection survives garbage collection. *)
module Selections = Ephemeron.K1.Make (struct
  type t = string list
  let equal = List.equal String.equal
  let hash = Hashtbl.hash
end)

type registered_tool_views = {
  inventory : Tool_inventory.t;
  names : StringSet.t;
  tools : tool_port_view list;
  last_selection : (string list * tool_port_view list) option Atomic.t;
  selections : tool_port_view list Selections.t;
  lock : Stdlib.Mutex.t;
}

let registered_tool_views : registered_tool_views option Atomic.t = Atomic.make None

let tool_port_view ~inventory ~rings tool_name =
  let owner = Patchbay_first_class.Mod_tool tool_name in
  let tool_out_jacks =
    List.filter_map (offered_out_jack_view ~rings owner)
      [ Patchbay_first_class.Out_tool_called
      ; Patchbay_first_class.Out_tool_succeeded
      ; Patchbay_first_class.Out_tool_failed
      ; Patchbay_first_class.Out_all ] in
  match tool_out_jacks with
  | [] -> None
  | _ :: _ ->
    let tool_out_ports = List.map (fun (v : out_jack_view) ->
      Patchbay_first_class.out_jack_to_string v.jack) tool_out_jacks in
    Some { tool_name; category = category_of_tool_name inventory tool_name;
           tool_out_ports; tool_out_jacks }

let add_tool_name names name =
  if String.equal (String.trim name) "" then names else StringSet.add name names

let read_registered_tools ~inventory ~rings =
  let prior = Atomic.get registered_tool_views in
  match prior with
  | Some view when Tool_inventory.same view.inventory inventory -> view
  | Some _ | None ->
    let names =
      List.fold_left add_tool_name StringSet.empty
        (Config.all_tool_names () @ Tool_inventory.registered_names inventory) in
    let tools = List.filter_map (tool_port_view ~inventory ~rings) (StringSet.elements names) in
    let view =
      { inventory; names; tools; last_selection = Atomic.make None;
        selections = Selections.create 0; lock = Stdlib.Mutex.create () } in
    if Tool_inventory.initialized inventory && Tool_inventory.same (Tool_inventory.current ()) inventory
    then ignore (Atomic.compare_and_set registered_tool_views prior (Some view));
    view

let with_exports ~rings (base : registered_tool_views) addon_names =
  let additions =
    List.fold_left (fun acc name ->
      if StringSet.mem name base.names then acc else add_tool_name acc name)
      StringSet.empty addon_names in
  if StringSet.is_empty additions then base.tools
  else
    let extra = List.filter_map (tool_port_view ~inventory:base.inventory ~rings)
        (StringSet.elements additions) in
    List.merge (fun (a : tool_port_view) b -> String.compare a.tool_name b.tool_name)
      base.tools extra

let load_available_tools ~rings ~addon_names =
  let inventory = Tool_inventory.current () in
  let base = read_registered_tools ~inventory ~rings in
  match addon_names with
  | [] -> base.tools
  | _ :: _ ->
    match Atomic.get base.last_selection with
    | Some (names, tools) when List.equal String.equal names addon_names -> tools
    | Some _ | None ->
      let tools =
        match Stdlib.Mutex.protect base.lock (fun () ->
            Selections.find_opt base.selections addon_names) with
        | Some tools -> tools
        | None ->
          let tools = with_exports ~rings base addon_names in
          Stdlib.Mutex.protect base.lock (fun () ->
            Selections.replace base.selections addon_names tools);
          tools in
      Atomic.set base.last_selection (Some (addon_names, tools));
      tools

(* ------------------------------------------------------------------------- *)
(* Add-ons                                                                   *)
(* ------------------------------------------------------------------------- *)

(* The declaration directory as the runtime reads it. A load with an
   [Unreadable] issue is incomplete ([Lane_addon_config.load]): an add-on it
   lacks may still be installed, so [refused_addons] names the issues instead
   of folding them into "not installed". *)
let load_addon_config ~base_path ~config_root =
  let packages = Config_dir_resolver.packages_dir ~base_path in
  let directory = Lane_addon_config.directory ~config_root in
  Lane_addon_config.load ~packages ~workspace:base_path ~directory

(* A package's names as a jack names them: blank ones dropped, each once,
   sorted. *)
let jack_names names =
  names
  |> List.filter (fun name -> not (String.equal (String.trim name) ""))
  |> List.sort_uniq String.compare

(* The outputs whose commits the runtime announces: the package's outputs,
   not its exact outputs ([Lane_addon_runtime] [notify_observation_committed]).
   Packages with dynamic ports use their inbound webhook bindings. *)
let announced_outputs (package : Lane_addon_types.package) webhooks =
  let webhook_outputs = Lane_webhook_config.inbound_output_ids webhooks in
  if Lane_webhook_config.is_dynamic_port_package package.id then jack_names webhook_outputs
  else jack_names (List.map fst package.outputs @ webhook_outputs)

type addon_ports = {
  output_names : string list;
  action_names : string list;
  input_action_names : string list;
  in_ports : Patchbay_first_class.in_port list;
  out_ports : Patchbay_first_class.out_port list;
}

(* The catalog asks with no installation bindings. A declared name may
   describe a tool or output that the cable grammar cannot address. *)
let addon_ports (package : Lane_addon_types.package) webhooks =
  let module F = Patchbay_first_class in
  let dynamic = Lane_webhook_config.is_dynamic_port_package package.id in
  let output_names = announced_outputs package webhooks in
  let exact_names =
    jack_names
      (List.map (fun (eo : Lane_addon_types.exact_output) -> eo.name) package.exact_outputs)
  in
  let webhook_actions = Lane_webhook_config.outbound_action_ids webhooks in
  let action_names =
    if dynamic then jack_names webhook_actions
    else jack_names (Option.to_list package.action_tool @ package.exported_tools @ webhook_actions)
  in
  let input_action_names =
    if dynamic || Option.is_some package.action_tool then action_names
    else jack_names webhook_actions
  in
  let in_ports =
    (if dynamic then [] else [F.In_addon_refresh])
    @ List.filter_map (fun id -> Option.map fst (F.addon_action_ports id)) input_action_names
  in
  let out_ports =
    List.filter_map F.addon_output_port output_names
    @ List.filter_map F.addon_exact_port exact_names
    @ List.filter_map (fun id -> Option.map snd (F.addon_action_ports id)) action_names
    @ [F.Out_all]
  in
  { output_names; action_names; input_action_names; in_ports; out_ports }

let package_ports package =
  let ports = addon_ports package [] in
  ports.in_ports, ports.out_ports

(* The declarations the reader may read, narrowed once for a
   request. The add-ons the reader is told about and the ones that ring for
   it come from the same value. *)
type visible_declarations = {
  visible_rows : Lane_addon_config.declaration list;
  operator : bool;
}

let visible_declarations ~(reader : Lane_addon_visibility.reader) declarations =
  let operator = match reader.access with
    | Lane_addon_sources.Operator_configuration -> true
    | Keeper _ | Unauthenticated -> false in
  { visible_rows = Lane_addon_binding_visibility.filter_visible_declarations ~reader declarations;
    operator }

let visible_addon_tools { visible_rows = declarations; _ } =
  List.concat_map
    (fun (decl : Lane_addon_config.declaration) ->
      if decl.enabled then decl.package.exported_tools else [])
    declarations

(* The exact outputs of [decl] the host sends to the Patchbay: it asks the
   registry the same question ([Server_lane_addon_exact.resolve]). While no
   registry can be read it sends nothing. *)
let walk_exact_outputs (decl : Lane_addon_config.declaration) =
  match Runtime_exact_output_registry.read () with
  | Error (Runtime_exact_output_registry.Not_published | Being_replaced) -> []
  | Ok registry ->
      List.filter_map
        (fun (exact : Lane_addon_types.exact_output) ->
          match Runtime_schema.addon_lane ~declaration_id:decl.id ~output:exact.name with
          | Error (_ : string) -> None
          | Ok lane ->
              let lane_id = Runtime_schema.exact_lane_key (Runtime_schema.Addon lane) in
              (match Runtime_exact_output_registry.resolve_lane registry ~lane_id with
               | Error (Runtime_exact_output_registry.Exact_lane_unconfigured _) -> Some exact.name
               | Error (Exact_lane_off _ | No_admitted_lane_slots _) | Ok _ -> None))
        decl.package.exact_outputs

(* The add-ons the server runs that the reader may see: an enabled visible
   declaration. A disabled one has no worker and refuses its actions, so its
   jacks do not ring. Narrowing to the reader keeps a draft from asking
   whether an add-on it cannot see is installed. [outputs] are its
   [announced_outputs]. A package action tool accepts actions directly. A
   plugin without that tool (or the dedicated [webhook] package) hands its
   declared webhook ports to the host. *)
let installed_addons { visible_rows = declarations; _ } :
    Patchbay_jack_rings.installed_addon list =
  declarations
  |> List.filter_map (fun (decl : Lane_addon_config.declaration) ->
         if decl.enabled then
           Some
             {
               Patchbay_jack_rings.run_id = decl.run_id;
               installation_id = decl.id;
               outputs = announced_outputs decl.package decl.webhooks;
               walk_exact = walk_exact_outputs decl;
               actions =
                 if Lane_webhook_config.is_dynamic_port_package decl.package.id then
                   Patchbay_jack_rings.Webhook_actions
                     (Lane_webhook_config.outbound_action_ids decl.webhooks)
                 else
                   (match decl.package.action_tool with
                    | Some _ -> Patchbay_jack_rings.Package_actions
                    | None ->
                        Webhook_actions
                          (Lane_webhook_config.outbound_action_ids decl.webhooks));
             }
         else None)

let addon_port_views ~rings { visible_rows = declarations; _ } : addon_port_view list =
  declarations
  |> List.map (fun (decl : Lane_addon_config.declaration) ->
         let ports = addon_ports decl.package decl.webhooks in
         let owner =
           Patchbay_first_class.Mod_addon
             { run_id = decl.run_id; installation_id = decl.id }
         in
         let addon_in_jacks =
           List.filter_map (offered_in_jack owner) ports.in_ports
         in
         let addon_out_jacks =
           List.filter_map (offered_out_jack_view ~rings owner) ports.out_ports
         in
         let addon_out_ports =
           List.map
             (fun (v : out_jack_view) ->
               Patchbay_first_class.out_jack_to_string v.jack)
             addon_out_jacks
         in
         {
           run_id = decl.run_id;
           installation_id = decl.id;
           addon_enabled = decl.enabled;
           addon_title = decl.package.title;
           outputs = ports.output_names;
           actions = ports.action_names;
           input_actions = ports.input_action_names;
           addon_in_jacks;
           addon_in_ports =
             List.map Patchbay_first_class.in_jack_to_string addon_in_jacks;
           addon_out_ports;
           addon_out_jacks;
         })
  |> List.sort (fun (a : addon_port_view) (b : addon_port_view) ->
         let cmp = String.compare a.run_id b.run_id in
         if cmp <> 0 then cmp
         else String.compare a.installation_id b.installation_id)

(* ------------------------------------------------------------------------- *)
(* Goals, sub-boards and schedules                                           *)
(* ------------------------------------------------------------------------- *)

let is_finished (goal : Goal_store.goal) =
  match goal.phase with
  | Goal_phase.Completed | Goal_phase.Dropped -> true
  | Goal_phase.Executing | Goal_phase.Verifying | Goal_phase.Awaiting_confirmation
  | Goal_phase.Paused (_ : Goal_phase.resumable)
  | Goal_phase.Blocked (_ : Goal_phase.resumable) ->
      false

(* The sub-boards [base_path] stores, read from their file as the Board of the
   server loads them. The store made here is not that Board: no post is read
   and nothing else uses it. A sub-board says who may post on it and hides
   its name from no one ([Board.sub_board_access]), so every reader gets the
   same list. *)
let sub_board_slugs ~base_path =
  let store = Board.create_store ~base_path () in
  Result.map
    (fun (_ : int) ->
      List.map
        (fun (board : Board.sub_board) -> board.slug)
        (Board.list_sub_boards store))
    (Board.reload_sub_boards store)

let schedule_targets config ~reader =
  let open Result.Syntax in
  let* state =
    Schedule_store.read_state_result config
    |> Result.map_error Schedule_store.read_error_to_string
  in
  let* readable =
    List.filter
      (fun (row : Schedule_domain.schedule_request) ->
        (not (Schedule_domain.is_terminal row.status))
        &&
        match Schedule_payload_projection.delivery_of_payload
                (Schedule_domain.payload_to_yojson row.payload) with
        | Ok Schedule_supported_kinds.Keeper_wake_to_patchbay -> true
        | Ok (Schedule_supported_kinds.Keeper_wake_to_queue
             | Schedule_supported_kinds.Keeper_wake_to_receipt)
        | Error _ -> false)
      state.schedules
    |> Tool_schedule.readable_schedules ~config ~caller:reader
  in
  Ok
    (List.map
       (fun (row : Schedule_domain.schedule_request) ->
         (row.schedule_id, Schedule_payload_projection.wake_keeper_name row))
       readable
    |> List.sort (fun (left, _) (right, _) -> String.compare left right))

let patchbay_schedules config ~reader =
  Result.map (List.map fst) (schedule_targets config ~reader)

(* ------------------------------------------------------------------------- *)
(* One reading                                                               *)
(* ------------------------------------------------------------------------- *)

type unread_store =
  | Goals
  | Schedules
  | Sub_boards

let unread_store_to_string = function
  | Goals -> "goals"
  | Schedules -> "schedules"
  | Sub_boards -> "sub_boards"

(* What a store holds, or nothing and the store by name. *)
let read_or_name store = function
  | Ok rows -> (rows, [])
  | Error _ -> ([], [ store ])

type t = {
  addon_config : Lane_addon_config.snapshot;
  installed : Patchbay_jack_rings.installed_addon list;
  keeper_profiles : Keeper_types_profile.keeper_profile_snapshot;
  configured_keepers : string list;
  schedules : (string * string option) list;
  group_scan : Keeper_group_config.directory_scan;
  groups : Keeper_group_config.t list;
  unread_stores : unread_store list;
  modules : module_port_view list;
  tools : tool_port_view list;
  addons : addon_port_view list;
  out_jacks : out_jack_view list;
}

let load ~(config : Workspace_utils.config) ~(reader : Lane_addon_visibility.reader) : t =
  let base_path = config.base_path in
  let config_root = Patch_store.config_root_of config in
  let addon_config = load_addon_config ~base_path ~config_root in
  let visible = visible_declarations ~reader addon_config.declarations in
  let installed = installed_addons visible in
  let rings = rings_outside_patch ~installed in
  let keeper_profiles = Keeper_types_profile.read_keeper_profile_snapshot ~base_path in
  let configured_keepers =
    (Keeper_types_profile.snapshot_configured_keeper_names keeper_profiles :> string list)
  in
  let group_scan = Keeper_group_config.scan_dir ~config_root in
  let groups =
    List.filter_map
      (fun ((_ : Patchbay_first_class.slug), read) -> Result.to_option read)
      group_scan.groups
  in
  let goals, unread_goals = read_or_name Goals (Goal_store.list_goals_result config ()) in
  let sub_boards, unread_sub_boards = read_or_name Sub_boards (sub_board_slugs ~base_path) in
  let schedules, unread_schedules =
    read_or_name Schedules (schedule_targets config ~reader:reader.keeper_caller)
  in
  let port_view ~finished module_addr =
    {
      module_addr;
      finished;
      module_out_jacks = offered_out_jacks_of_owner ~rings module_addr;
    }
  in
  let modules =
    List.map (port_view ~finished:false)
      ([
         Patchbay_first_class.Mod_tasks;
         Patchbay_first_class.Mod_goal Patchbay_first_class.All_goals;
         Patchbay_first_class.Mod_verifier;
         Patchbay_first_class.Mod_board Patchbay_first_class.All_boards;
       ]
      @ List.filter_map
          (fun name ->
            match Patchbay_first_class.parse_module_addr ("keeper:" ^ name) with
            | Ok addr -> Some addr
            | Error _ -> None)
          configured_keepers
      @ List.map
          (fun (g : Keeper_group_config.t) -> Patchbay_first_class.Mod_group g.id)
          groups)
    @ List.filter_map
        (fun (g : Goal_store.goal) ->
          match Patchbay_first_class.parse_module_addr ("goal:" ^ g.id) with
          | Ok addr -> Some (port_view ~finished:(is_finished g) addr)
          | Error _ -> None)
        goals
    @ List.map (port_view ~finished:false)
        (List.filter_map
           (fun slug ->
             match Patchbay_first_class.validate_slug slug with
             | Ok slug -> Some (Patchbay_first_class.Mod_board (Patchbay_first_class.Sub_board slug))
             | Error _ -> None)
           sub_boards
        @ List.map (fun (id, _) -> Patchbay_first_class.Mod_schedule id) schedules)
  in
  let tools = load_available_tools ~rings ~addon_names:(visible_addon_tools visible) in
  let addons = addon_port_views ~rings visible in
  let out_jacks =
    List.concat_map (fun (m : module_port_view) -> m.module_out_jacks) modules
    @ List.concat_map (fun (t : tool_port_view) -> t.tool_out_jacks) tools
    @ List.concat_map (fun (a : addon_port_view) -> a.addon_out_jacks) addons
  in
  {
    addon_config;
    installed;
    keeper_profiles;
    configured_keepers;
    schedules;
    group_scan;
    groups;
    unread_stores = unread_goals @ unread_schedules @ unread_sub_boards;
    modules;
    tools;
    addons;
    out_jacks;
  }

(* ------------------------------------------------------------------------- *)
(* Files the reading refused                                                 *)
(* ------------------------------------------------------------------------- *)

type refused_file = {
  id_or_file : string;
  reason : Patchbay_toml.refused_reason;
  detail : string;
}

let group_read_error_reason = function
  | Keeper_group_config.Io_error _ -> Patchbay_toml.Refused_io_error
  | Keeper_group_config.Invalid_toml _ -> Patchbay_toml.Refused_invalid_toml
  | Keeper_group_config.Invalid_schema _ -> Patchbay_toml.Refused_invalid_schema

let refused_groups ~config_root (scan : Keeper_group_config.directory_scan) =
  (match scan.dir_error with
  | None -> []
  | Some detail ->
      [
        {
          id_or_file = Keeper_group_config.groups_dir ~config_root;
          reason = Patchbay_toml.Refused_dir_error;
          detail;
        };
      ])
  @ List.map
      (fun (filename, detail) ->
        { id_or_file = filename; reason = Patchbay_toml.Refused_invalid_filename; detail })
      scan.invalid_files
  @ List.filter_map
      (fun (gid, read) ->
        match read with
        | Ok (_ : Keeper_group_config.t) -> None
        | Error err ->
            Some
              {
                id_or_file = Patchbay_first_class.slug_to_string gid;
                reason = group_read_error_reason err;
                detail = Keeper_group_config.read_error_to_string err;
              })
      scan.groups

type refused_addon = {
  addon_issue : Lane_addon_config.issue;
  addon_reason : Patchbay_toml.refused_reason;
}

(* A load issue as a refused file. A reconciliation notice is not one: the
   load never makes it, and it names no file the load refused. *)
let addon_issue_reason :
    Lane_addon_config.issue_kind -> Patchbay_toml.refused_reason option =
  function
  | Lane_addon_config.Unreadable -> Some Patchbay_toml.Refused_io_error
  | Lane_addon_config.Invalid_declaration ->
      Some Patchbay_toml.Refused_invalid_schema
  | Lane_addon_config.Duplicate_id -> Some Patchbay_toml.Refused_duplicate_id
  | Lane_addon_config.Reconciliation_notice | Lane_addon_config.Container_sweep_notice -> None

(* The operator reads every issue. Another reader is not told about an
   invalid or duplicate file: which add-on it would have been cannot be
   checked against what the reader may see. It reads the read failures, the
   issues that leave the load incomplete and so change what [produced] means
   for every reader. *)
let refused_addons ~(access : Lane_addon_sources.access)
    (load : Lane_addon_config.snapshot) =
  let reads_every_issue =
    match access with
    | Lane_addon_sources.Operator_configuration -> true
    | Lane_addon_sources.Keeper _ | Lane_addon_sources.Unauthenticated -> false
  in
  load.issues
  |> List.filter (fun (issue : Lane_addon_config.issue) ->
         reads_every_issue
         ||
         match issue.kind with
         | Lane_addon_config.Unreadable -> true
         | Lane_addon_config.Invalid_declaration
         | Lane_addon_config.Duplicate_id
         | Lane_addon_config.Reconciliation_notice
         | Lane_addon_config.Container_sweep_notice ->
             false)
  |> List.filter_map (fun (issue : Lane_addon_config.issue) ->
         Option.map
           (fun addon_reason -> { addon_issue = issue; addon_reason })
           (addon_issue_reason issue.kind))
