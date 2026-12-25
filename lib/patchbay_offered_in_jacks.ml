(* The in jacks a reader may wire outside any patch, the jacks of one module,
   and the ports of every module but the tools and the add-ons, from one
   [Patchbay_offered_jacks.load]. *)

module F = Patchbay_first_class
module Offered = Patchbay_offered_jacks

type in_jack_view = {
  in_jack : F.in_jack;
  authority : F.port_authority;
}

type in_jack_form = Group_quorum of F.module_addr

type in_port_kind =
  | Kind_keeper_inbox
  | Kind_group_dispatch_one
  | Kind_group_route_owner
  | Kind_group_broadcast
  | Kind_group_quorum
  | Kind_fusion_deliberate
  | Kind_addon_refresh
  | Kind_addon_act
  | Kind_utility_trigger
  | Kind_walk_run
  | Kind_connector_turn
  | Kind_connector_reply
  | Kind_tool_run
[@@deriving enumerate]

let kind_of_in_port : F.in_port -> in_port_kind = function
  | F.In_keeper_inbox -> Kind_keeper_inbox
  | F.In_group_dispatch_one -> Kind_group_dispatch_one
  | F.In_group_route_owner -> Kind_group_route_owner
  | F.In_group_broadcast -> Kind_group_broadcast
  | F.In_group_quorum (_ : int) -> Kind_group_quorum
  | F.In_fusion_deliberate -> Kind_fusion_deliberate
  | F.In_addon_refresh -> Kind_addon_refresh
  | F.In_addon_act (_ : string) -> Kind_addon_act
  | F.In_utility_trigger -> Kind_utility_trigger
  | F.In_walk_run -> Kind_walk_run
  | F.In_connector_turn -> Kind_connector_turn
  | F.In_connector_reply -> Kind_connector_reply
  | F.In_tool_run -> Kind_tool_run

(* What the offer outside a patch does with a kind of in port. *)
type in_port_offer =
  | Tried_at_each_module of F.in_port
      (* The port takes no parameter: the grammar is asked at every module. *)
  | Listed_by_addon
      (* refresh and act:<action>: the add-on view lists the ones its package
         takes. The grammar takes refresh at every add-on, and the dedicated
         webhook package has none. *)
  | Quorum_form
      (* quorum:<k>: the writer picks k, so a module that takes it gets a
         form. *)

let offer_of_kind = function
  | Kind_keeper_inbox -> Tried_at_each_module F.In_keeper_inbox
  | Kind_group_dispatch_one -> Tried_at_each_module F.In_group_dispatch_one
  | Kind_group_route_owner -> Tried_at_each_module F.In_group_route_owner
  | Kind_group_broadcast -> Tried_at_each_module F.In_group_broadcast
  | Kind_group_quorum -> Quorum_form
  | Kind_fusion_deliberate -> Tried_at_each_module F.In_fusion_deliberate
  | Kind_addon_refresh | Kind_addon_act -> Listed_by_addon
  | Kind_utility_trigger -> Tried_at_each_module F.In_utility_trigger
  | Kind_walk_run -> Tried_at_each_module F.In_walk_run
  | Kind_connector_turn -> Tried_at_each_module F.In_connector_turn
  | Kind_connector_reply -> Tried_at_each_module F.In_connector_reply
  | Kind_tool_run -> Tried_at_each_module F.In_tool_run

(* ppx_enumerate makes no promise about the order of [all_of_in_port_kind],
   so nothing an answer shows follows it: the ports tried at each module are
   sorted by [F.compare_in_port], and a module has at most one form. *)
let in_port_offers = List.map offer_of_kind all_of_in_port_kind

let tried_ports =
  List.filter_map
    (function
      | Tried_at_each_module port -> Some port
      | Listed_by_addon | Quorum_form -> None)
    in_port_offers
  |> List.sort F.compare_in_port

(* The smallest quorum the grammar takes: the form is offered where it is. *)
let least_quorum = F.In_group_quorum 1

let in_jack_view (in_jack : F.in_jack) =
  { in_jack; authority = F.port_authority in_jack.port }

let in_jacks_at target =
  List.filter_map
    (fun port -> Option.map in_jack_view (Offered.offered_in_jack target port))
    tried_ports

let in_jack_forms_at target =
  List.filter_map
    (function
      | Quorum_form ->
          Option.map
            (fun (_ : F.in_jack) -> Group_quorum target)
            (Offered.offered_in_jack target least_quorum)
      | Tried_at_each_module _ | Listed_by_addon -> None)
    in_port_offers

(* [F.out_jack_to_string] and [F.in_jack_to_string] write a jack
   [<module>.out.<port>] and [<module>.in.<port>] in one format each, with no
   function for the part after the module. test_server_login_http makes the
   jacks of every module from these ports and compares them with the jacks
   the grammar writes for that module. *)
let out_port_to_string port = "out." ^ F.out_port_to_string port
let in_port_to_string port = "in." ^ F.in_port_to_string port

(* A quorum port is [quorum:<k>]. Its printer ("quorum:%d") and the parser's
   prefix ("quorum:") are two literals, with no name to build the form from,
   so the form is spelled here; test_graphql_api fills in <k> and reads the
   form back through [F.parse_in_jack]. *)
let in_port_form_to_string (Group_quorum (_ : F.module_addr)) = "in.quorum:<k>"

let in_jack_form_to_string (Group_quorum target as form) =
  F.module_addr_to_string target ^ "." ^ in_port_form_to_string form

let in_jack_form_authority (Group_quorum (_ : F.module_addr)) =
  F.port_authority least_quorum

(* ------------------------------------------------------------------------- *)
(* The jacks of one module                                                   *)
(* ------------------------------------------------------------------------- *)

type jacks = {
  out_jacks : Offered.out_jack_view list;
  in_jacks : in_jack_view list;
  in_jack_forms : in_jack_form list;
}

let addon_module (addon : Offered.addon_port_view) =
  F.Mod_addon { run_id = addon.run_id; installation_id = addon.installation_id }

(* The jacks of [target], which sends on [out_jacks]. [listed_in_jacks] are
   the in jacks its view lists, for the ports the grammar is not asked
   about. *)
let jacks_of target ~out_jacks ~listed_in_jacks =
  {
    out_jacks;
    in_jacks = in_jacks_at target @ List.map in_jack_view listed_in_jacks;
    in_jack_forms = in_jack_forms_at target;
  }

let jacks_of_module (view : Offered.module_port_view) =
  jacks_of view.module_addr ~out_jacks:view.module_out_jacks ~listed_in_jacks:[]

let jacks_at (offer : Offered.t) target =
  let same = F.equal_module_addr target in
  let of_module (view : Offered.module_port_view) =
    if same view.module_addr then Some (jacks_of_module view) else None
  in
  let of_addon (addon : Offered.addon_port_view) =
    if same (addon_module addon) then
      Some
        (jacks_of target ~out_jacks:addon.addon_out_jacks
           ~listed_in_jacks:addon.addon_in_jacks)
    else None
  in
  let of_tool (tool : Offered.tool_port_view) =
    if same (F.Mod_tool tool.tool_name) then
      Some (jacks_of target ~out_jacks:tool.tool_out_jacks ~listed_in_jacks:[])
    else None
  in
  match List.find_map of_module offer.modules with
  | Some _ as jacks -> jacks
  | None -> (
      match List.find_map of_addon offer.addons with
      | Some _ as jacks -> jacks
      | None -> List.find_map of_tool offer.tools)

(* ------------------------------------------------------------------------- *)
(* The modules, by the ports they have                                       *)
(* ------------------------------------------------------------------------- *)

type module_group = {
  modules : F.module_addr list;
  jacks_of_first : jacks;
}

let same_ports a b =
  List.equal
    (fun (x : Offered.out_jack_view) (y : Offered.out_jack_view) ->
      F.equal_out_port x.jack.port y.jack.port && Bool.equal x.produced y.produced)
    a.out_jacks b.out_jacks
  && List.equal
       (fun x y -> F.equal_in_port x.in_jack.port y.in_jack.port)
       a.in_jacks b.in_jacks
  && List.equal
       (fun (Group_quorum (_ : F.module_addr)) (Group_quorum (_ : F.module_addr)) -> true)
       a.in_jack_forms b.in_jack_forms

(* A module goes to the group whose ports it has. No kind of module is
   assumed to share its ports: the two lists are compared. *)
let module_groups (offer : Offered.t) =
  let rec place (view : Offered.module_port_view) jacks = function
    | [] -> [ { modules = [ view.module_addr ]; jacks_of_first = jacks } ]
    | group :: rest ->
        if same_ports group.jacks_of_first jacks then
          { group with modules = view.module_addr :: group.modules } :: rest
        else group :: place view jacks rest
  in
  List.fold_left
    (fun groups (view : Offered.module_port_view) ->
      if view.finished then groups else place view (jacks_of_module view) groups)
    [] offer.modules
  |> List.map (fun group -> { group with modules = List.rev group.modules })

let finished_goals (offer : Offered.t) =
  List.filter_map
    (fun (view : Offered.module_port_view) ->
      if view.finished then Some view.module_addr else None)
    offer.modules

let addon_modules (offer : Offered.t) = List.map addon_module offer.addons

let tool_names (offer : Offered.t) =
  List.map (fun (tool : Offered.tool_port_view) -> tool.tool_name) offer.tools
