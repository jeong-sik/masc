(* The jacks a reader may wire outside any patch, and what was read to name
   them. GraphQL [patchbay] and the person's MCP tool [masc_my_patch_jacks]
   call [load], so both name the same jacks for the same access. *)

module StringSet = Set.Make (String)
module Patch_store = Patchbay_patch_store

type out_jack_view = {
  jack : Patchbay_first_class.out_jack;
  produced : bool;
}

type tool_category =
  | Toolcat_plan
  | Toolcat_operator
  | Toolcat_runtime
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

type addon_port_view = {
  run_id : string;
  installation_id : string;
  addon_enabled : bool;
  addon_title : string;
  addon_description : string option;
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
   place the jack is in, the answer a cable from the same jack gives there.
   [utilities] are the utilities of the patch the jack is in; a jack outside
   a patch names none. *)
let offered_out_jack_view ?utilities ~rings owner port =
  let jack_val = { Patchbay_first_class.owner; port } in
  match Patchbay_first_class.validate_out_jack ?utilities jack_val with
  | Ok () ->
      Some
        {
          jack = jack_val;
          produced = rings jack_val;
        }
  | Error _ -> None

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
    Patchbay_first_class.Out_guest_message;
    Patchbay_first_class.Out_goal_phase_changed;
    Patchbay_first_class.Out_goal_executing;
    Patchbay_first_class.Out_goal_verifying;
    Patchbay_first_class.Out_goal_awaiting_confirmation;
    Patchbay_first_class.Out_goal_completed;
    Patchbay_first_class.Out_goal_blocked;
    Patchbay_first_class.Out_goal_paused;
    Patchbay_first_class.Out_goal_dropped;
    Patchbay_first_class.Out_goal_criterion_reviewed;
    Patchbay_first_class.Out_fusion_settled;
    Patchbay_first_class.Out_fusion_degraded;
    Patchbay_first_class.Out_board_post_published;
    Patchbay_first_class.Out_board_comment_published;
    Patchbay_first_class.Out_board_upvoted;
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
  | Tool_dispatch.Mod_local_runtime -> Toolcat_runtime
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
   lacks may still be installed, so the snapshot names the issues instead of
   folding them into "not installed". *)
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

let is_dynamic_webhook_package (decl : Lane_addon_config.declaration) =
  Lane_webhook_config.is_dynamic_port_package decl.package.id

(* The outputs whose commits the runtime announces: the package's outputs,
   not its exact outputs ([Lane_addon_runtime] [notify_observation_committed]).
   For the dedicated [webhook] package, declared inbound webhook ports become
   first-class Patchbay output jacks. *)
let announced_outputs (decl : Lane_addon_config.declaration) =
  let webhook_outputs = Lane_webhook_config.inbound_output_ids decl.webhooks in
  if is_dynamic_webhook_package decl then jack_names webhook_outputs
  else jack_names (List.map fst decl.package.outputs @ webhook_outputs)

let declared_outputs (decl : Lane_addon_config.declaration) =
  jack_names
    (announced_outputs decl
    @ List.map
        (fun (eo : Lane_addon_types.exact_output) -> eo.name)
        decl.package.exact_outputs)

let declared_actions (decl : Lane_addon_config.declaration) =
  let webhook_actions = Lane_webhook_config.outbound_action_ids decl.webhooks in
  if is_dynamic_webhook_package decl then jack_names webhook_actions
  else
    jack_names (Option.to_list decl.package.action_tool @ decl.package.exported_tools @ webhook_actions)

(* The declarations the reader's access lets it read, narrowed once for a
   request. The add-ons the reader is told about and the ones that ring for
   it come from the same value. *)
type visible_declarations =
  | Visible of Lane_addon_config.declaration list

let visible_declarations ~(access : Lane_addon_sources.access) declarations =
  Visible (Lane_addon_runtime.filter_visible_declarations ~access declarations)

let visible_addon_tools (Visible declarations) =
  List.concat_map
    (fun (decl : Lane_addon_config.declaration) ->
      if decl.enabled then decl.package.exported_tools else [])
    declarations

(* The add-ons the server runs that the reader may see: an enabled visible
   declaration. A disabled one has no worker and refuses its actions, so its
   jacks do not ring. Narrowing to the reader keeps a draft from asking
   whether an add-on it cannot see is installed. [outputs] are its
   [announced_outputs]. A package action tool accepts actions directly. A
   plugin without that tool (or the dedicated [webhook] package) hands its
   declared webhook ports to the host. *)
let installed_addons (Visible declarations) :
    Patchbay_jack_rings.installed_addon list =
  declarations
  |> List.filter_map (fun (decl : Lane_addon_config.declaration) ->
         if decl.enabled then
           Some
             {
               Patchbay_jack_rings.run_id = decl.run_id;
               installation_id = decl.id;
               outputs = announced_outputs decl;
               actions =
                 if is_dynamic_webhook_package decl then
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

let addon_port_views ~rings (Visible declarations) : addon_port_view list =
  declarations
  |> List.map (fun (decl : Lane_addon_config.declaration) ->
         let outputs = declared_outputs decl in
         let actions = declared_actions decl in
         let owner =
           Patchbay_first_class.Mod_addon
             { run_id = decl.run_id; installation_id = decl.id }
         in
         let input_actions =
           if is_dynamic_webhook_package decl then actions
           else
             match decl.package.action_tool with
             | Some _ -> actions
             | None -> jack_names (Lane_webhook_config.outbound_action_ids decl.webhooks)
         in
         let refresh_port =
           if is_dynamic_webhook_package decl then []
           else [ Patchbay_first_class.In_addon_refresh ]
         in
         let addon_in_jacks =
           List.filter_map (offered_in_jack owner)
             (refresh_port
             @ List.map
                 (fun action_id -> Patchbay_first_class.In_addon_act action_id)
                 input_actions)
         in
         let addon_out_jacks =
           List.filter_map
             (offered_out_jack_view ~rings owner)
             (List.map
                (fun output_id -> Patchbay_first_class.Out_addon_output output_id)
                outputs
             @ List.map
                 (fun action_id ->
                   Patchbay_first_class.Out_addon_action_completed action_id)
                 actions
             @ [ Patchbay_first_class.Out_all ])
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
           addon_description = decl.package.presentation.description;
           outputs;
           actions;
           input_actions;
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
(* Fusion                                                                    *)
(* ------------------------------------------------------------------------- *)

let operator_fusion_policy ~base_path (access : Lane_addon_sources.access) =
  match access with
  | Lane_addon_sources.Operator_configuration -> Fusion_config_loader.load ~base_path
  | Lane_addon_sources.Keeper _ | Lane_addon_sources.Unauthenticated ->
      Ok Fusion_config.disabled

let fusion_profiles = function
  | Ok (policy : Fusion_policy.t) when policy.enabled ->
      policy.presets |> List.filter_map (fun p ->
        Result.to_option (Patchbay_fusion_wiring.profile_address (Fusion_policy.Validated_preset.preset p).name))
  | Ok _ | Error _ -> []

(* ------------------------------------------------------------------------- *)
(* One reading                                                               *)
(* ------------------------------------------------------------------------- *)

type t = {
  addon_config : Lane_addon_config.snapshot;
  visible : visible_declarations;
  installed : Patchbay_jack_rings.installed_addon list;
  keeper_profiles : Keeper_types_profile.keeper_profile_snapshot;
  configured_keepers : string list;
  group_scan : Keeper_group_config.directory_scan;
  groups : Keeper_group_config.t list;
  goals : Goal_store.goal list;
  fusion_policy : (Fusion_policy.t, string) result;
  modules : Patchbay_first_class.module_addr list;
  tools : tool_port_view list;
  addons : addon_port_view list;
  out_jacks : out_jack_view list;
}

let load ~(config : Workspace_utils.config) ~(access : Lane_addon_sources.access) : t =
  let base_path = config.base_path in
  let config_root = Patch_store.config_root_of config in
  let addon_config = load_addon_config ~base_path ~config_root in
  let visible = visible_declarations ~access addon_config.declarations in
  let installed = installed_addons visible in
  let rings = rings_outside_patch ~installed in
  let keeper_profiles = Keeper_types_profile.read_keeper_profile_snapshot ~base_path in
  let configured_keepers =
    Keeper_types_profile.snapshot_configured_keeper_names keeper_profiles
  in
  let group_scan = Keeper_group_config.scan_dir ~config_root in
  let groups =
    List.filter_map
      (fun ((_ : Patchbay_first_class.slug), read) -> Result.to_option read)
      group_scan.groups
  in
  let goals =
    match Goal_store.list_goals_result config () with
    | Error _ -> []
    | Ok goals -> goals
  in
  let fusion_policy = operator_fusion_policy ~base_path access in
  let modules =
    [
      Patchbay_first_class.Mod_tasks;
      Patchbay_first_class.Mod_goal Patchbay_first_class.All_goals;
      Patchbay_first_class.Mod_verifier;
      Patchbay_first_class.Mod_board Patchbay_first_class.All_boards;
    ]
    @ List.map (fun slug -> Patchbay_first_class.Mod_fusion slug) (fusion_profiles fusion_policy)
    @ List.filter_map
        (fun name ->
          match Patchbay_first_class.parse_module_addr ("keeper:" ^ name) with
          | Ok addr -> Some addr
          | Error _ -> None)
        configured_keepers
    @ List.map
        (fun (g : Keeper_group_config.t) -> Patchbay_first_class.Mod_group g.id)
        groups
    @ List.filter_map
        (fun (g : Goal_store.goal) ->
          match Patchbay_first_class.parse_module_addr ("goal:" ^ g.id) with
          | Ok addr -> Some addr
          | Error _ -> None)
        goals
  in
  let tools = load_available_tools ~rings ~addon_names:(visible_addon_tools visible) in
  let addons = addon_port_views ~rings visible in
  let out_jacks =
    List.concat_map (offered_out_jacks_of_owner ~rings) modules
    @ List.concat_map (fun (t : tool_port_view) -> t.tool_out_jacks) tools
    @ List.concat_map (fun (a : addon_port_view) -> a.addon_out_jacks) addons
  in
  {
    addon_config;
    visible;
    installed;
    keeper_profiles;
    configured_keepers;
    group_scan;
    groups;
    goals;
    fusion_policy;
    modules;
    tools;
    addons;
    out_jacks;
  }

(* ------------------------------------------------------------------------- *)
(* In jacks                                                                  *)
(* ------------------------------------------------------------------------- *)

type in_jack_view = {
  in_jack : Patchbay_first_class.in_jack;
  operator_only : bool;
}

type in_jack_form = Group_quorum of Patchbay_first_class.module_addr

(* What the offer outside a patch does with an in port. *)
type in_port_offer =
  | Tried_at_each_module of Patchbay_first_class.in_port
      (* The port takes no parameter: the grammar is asked at every module. *)
  | Listed_by_addon
      (* refresh and act:<action>: the add-on view lists the ones its package
         takes. The grammar takes refresh at every add-on, and the dedicated
         webhook package has none. *)
  | Quorum_form
      (* quorum:<k>: the writer picks k, so a module that takes it gets a
         form. *)

(* One step of a walk over the constructors of [in_port] in the order they are
   declared: what the offer does with the constructor, and the constructor
   after it. The walk from [In_keeper_inbox] meets each constructor once. A
   constructor with a parameter holds a stand-in the step does not read.

   The match names every constructor and has no wildcard, so a constructor
   added to [in_port] stops this module from compiling until it gets a step.
   The new step names the constructor after it, and the step before it names
   the new one. A hand-written list of ports would compile without the new
   constructor and never offer it. *)
let in_port_step :
    Patchbay_first_class.in_port ->
    in_port_offer * Patchbay_first_class.in_port option = function
  | Patchbay_first_class.In_keeper_inbox ->
      ( Tried_at_each_module Patchbay_first_class.In_keeper_inbox,
        Some Patchbay_first_class.In_group_dispatch_one )
  | Patchbay_first_class.In_group_dispatch_one ->
      ( Tried_at_each_module Patchbay_first_class.In_group_dispatch_one,
        Some Patchbay_first_class.In_group_route_owner )
  | Patchbay_first_class.In_group_route_owner ->
      ( Tried_at_each_module Patchbay_first_class.In_group_route_owner,
        Some Patchbay_first_class.In_group_broadcast )
  | Patchbay_first_class.In_group_broadcast ->
      ( Tried_at_each_module Patchbay_first_class.In_group_broadcast,
        Some (Patchbay_first_class.In_group_quorum 1) )
  | Patchbay_first_class.In_group_quorum _ ->
      (Quorum_form, Some Patchbay_first_class.In_fusion_deliberate)
  | Patchbay_first_class.In_fusion_deliberate ->
      ( Tried_at_each_module Patchbay_first_class.In_fusion_deliberate,
        Some Patchbay_first_class.In_addon_refresh )
  | Patchbay_first_class.In_addon_refresh ->
      (Listed_by_addon, Some (Patchbay_first_class.In_addon_act ""))
  | Patchbay_first_class.In_addon_act _ ->
      (Listed_by_addon, Some Patchbay_first_class.In_utility_trigger)
  | Patchbay_first_class.In_utility_trigger ->
      ( Tried_at_each_module Patchbay_first_class.In_utility_trigger,
        Some Patchbay_first_class.In_walk_run )
  | Patchbay_first_class.In_walk_run ->
      ( Tried_at_each_module Patchbay_first_class.In_walk_run,
        Some Patchbay_first_class.In_guest_reply )
  | Patchbay_first_class.In_guest_reply ->
      (Tried_at_each_module Patchbay_first_class.In_guest_reply, None)

let in_port_offers =
  let rec walk acc port =
    let offer, next = in_port_step port in
    match next with
    | None -> List.rev (offer :: acc)
    | Some port -> walk (offer :: acc) port
  in
  walk [] Patchbay_first_class.In_keeper_inbox

(* The smallest quorum the grammar takes: the form is offered where it is. *)
let least_quorum = Patchbay_first_class.In_group_quorum 1

let in_jack_view (in_jack : Patchbay_first_class.in_jack) =
  {
    in_jack;
    operator_only =
      Patchbay_first_class.requires_operator_authority_in_port in_jack.port;
  }

(* No utility and no walk is declared outside a patch, so the grammar is
   asked with neither. *)
let in_jacks_at target =
  List.filter_map
    (function
      | Tried_at_each_module port ->
          Option.map in_jack_view (offered_in_jack target port)
      | Listed_by_addon | Quorum_form -> None)
    in_port_offers

let in_jack_forms_at target =
  List.filter_map
    (function
      | Quorum_form ->
          Option.map
            (fun (_ : Patchbay_first_class.in_jack) -> Group_quorum target)
            (offered_in_jack target least_quorum)
      | Tried_at_each_module _ | Listed_by_addon -> None)
    in_port_offers

let tool_modules (t : t) =
  List.map
    (fun (tool : tool_port_view) -> Patchbay_first_class.Mod_tool tool.tool_name)
    t.tools

let addon_module (addon : addon_port_view) =
  Patchbay_first_class.Mod_addon
    { run_id = addon.run_id; installation_id = addon.installation_id }

let in_jacks_of_addon (addon : addon_port_view) =
  in_jacks_at (addon_module addon) @ List.map in_jack_view addon.addon_in_jacks

(* [Patchbay_first_class.in_jack_to_string] spells a quorum jack
   [<module>.in.quorum:<k>]; test_graphql_api reads the form back through
   [Patchbay_first_class.parse_in_jack] with a number in place of <k>. *)
let in_jack_form_to_string (Group_quorum target) =
  Patchbay_first_class.module_addr_to_string target ^ ".in.quorum:<k>"

let in_jack_form_operator_only (Group_quorum (_ : Patchbay_first_class.module_addr)) =
  Patchbay_first_class.requires_operator_authority_in_port least_quorum

(* ------------------------------------------------------------------------- *)
(* The jacks of one module, or of every module but the tools                 *)
(* ------------------------------------------------------------------------- *)

type jacks = {
  out_jacks : out_jack_view list;
  in_jacks : in_jack_view list;
  in_jack_forms : in_jack_form list;
}

let is_tool_module : Patchbay_first_class.module_addr -> bool = function
  | Patchbay_first_class.Mod_tool _ -> true
  | Patchbay_first_class.Mod_keeper _
  | Patchbay_first_class.Mod_group _
  | Patchbay_first_class.Mod_goal _
  | Patchbay_first_class.Mod_tasks
  | Patchbay_first_class.Mod_verifier
  | Patchbay_first_class.Mod_fusion _
  | Patchbay_first_class.Mod_board _
  | Patchbay_first_class.Mod_schedule _
  | Patchbay_first_class.Mod_addon _
  | Patchbay_first_class.Mod_utility _
  | Patchbay_first_class.Mod_walk _ ->
      false

let jacks_except_tools (t : t) =
  {
    out_jacks =
      List.filter
        (fun (view : out_jack_view) -> not (is_tool_module view.jack.owner))
        t.out_jacks;
    in_jacks =
      List.concat_map in_jacks_at t.modules
      @ List.concat_map in_jacks_of_addon t.addons;
    in_jack_forms =
      List.concat_map in_jack_forms_at
        (t.modules @ List.map addon_module t.addons);
  }

let tool_names (t : t) =
  List.map (fun (tool : tool_port_view) -> tool.tool_name) t.tools

let jacks_at (t : t) target =
  let same = Patchbay_first_class.equal_module_addr target in
  let in_jacks =
    match List.find_opt (fun addon -> same (addon_module addon)) t.addons with
    | Some addon -> Some (in_jacks_of_addon addon)
    | None ->
        if List.exists same t.modules || List.exists same (tool_modules t) then
          Some (in_jacks_at target)
        else None
  in
  Option.map
    (fun in_jacks ->
      {
        out_jacks =
          List.filter
            (fun (view : out_jack_view) -> same view.jack.owner)
            t.out_jacks;
        in_jacks;
        in_jack_forms = in_jack_forms_at target;
      })
    in_jacks
