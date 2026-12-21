(* The in jacks a reader may wire outside any patch, and the jacks of one
   module or of every module but the tools, from one
   [Patchbay_offered_jacks.load]. *)

module F = Patchbay_first_class
module Offered = Patchbay_offered_jacks

type in_jack_view = {
  in_jack : F.in_jack;
  operator_only : bool;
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
  | Kind_guest_reply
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
  | F.In_guest_reply -> Kind_guest_reply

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
  | Kind_guest_reply -> Tried_at_each_module F.In_guest_reply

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
  { in_jack; operator_only = F.requires_operator_authority_in_port in_jack.port }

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

(* [F.in_jack_to_string] spells a quorum jack [<module>.in.quorum:<k>]. Its
   printer ("quorum:%d") and the parser's prefix ("quorum:") are two
   literals, with no name to build the form from, so the form is spelled
   here; test_graphql_api fills in <k> and reads the form back through
   [F.parse_in_jack]. *)
let in_jack_form_to_string (Group_quorum target) =
  F.module_addr_to_string target ^ ".in.quorum:<k>"

let in_jack_form_operator_only (Group_quorum (_ : F.module_addr)) =
  F.requires_operator_authority_in_port least_quorum

(* ------------------------------------------------------------------------- *)
(* The jacks of one module, or of every module but the tools                 *)
(* ------------------------------------------------------------------------- *)

type jacks = {
  out_jacks : Offered.out_jack_view list;
  in_jacks : in_jack_view list;
  in_jack_forms : in_jack_form list;
}

let tool_modules (offer : Offered.t) =
  List.map
    (fun (tool : Offered.tool_port_view) -> F.Mod_tool tool.tool_name)
    offer.tools

let addon_module (addon : Offered.addon_port_view) =
  F.Mod_addon { run_id = addon.run_id; installation_id = addon.installation_id }

let in_jacks_of_addon (addon : Offered.addon_port_view) =
  in_jacks_at (addon_module addon) @ List.map in_jack_view addon.addon_in_jacks

let is_tool_module : F.module_addr -> bool = function
  | F.Mod_tool _ -> true
  | F.Mod_keeper _
  | F.Mod_group _
  | F.Mod_goal _
  | F.Mod_tasks
  | F.Mod_verifier
  | F.Mod_fusion _
  | F.Mod_board _
  | F.Mod_schedule _
  | F.Mod_addon _
  | F.Mod_utility _
  | F.Mod_walk _ ->
      false

let jacks_except_tools (offer : Offered.t) =
  {
    out_jacks =
      List.filter
        (fun (view : Offered.out_jack_view) -> not (is_tool_module view.jack.owner))
        offer.out_jacks;
    in_jacks =
      List.concat_map in_jacks_at offer.modules
      @ List.concat_map in_jacks_of_addon offer.addons;
    in_jack_forms =
      List.concat_map in_jack_forms_at
        (offer.modules @ List.map addon_module offer.addons);
  }

let tool_names (offer : Offered.t) =
  List.map (fun (tool : Offered.tool_port_view) -> tool.tool_name) offer.tools

let jacks_at (offer : Offered.t) target =
  let same = F.equal_module_addr target in
  let in_jacks =
    match List.find_opt (fun addon -> same (addon_module addon)) offer.addons with
    | Some addon -> Some (in_jacks_of_addon addon)
    | None ->
        if List.exists same offer.modules || List.exists same (tool_modules offer)
        then Some (in_jacks_at target)
        else None
  in
  Option.map
    (fun in_jacks ->
      {
        out_jacks =
          List.filter
            (fun (view : Offered.out_jack_view) -> same view.jack.owner)
            offer.out_jacks;
        in_jacks;
        in_jack_forms = in_jack_forms_at target;
      })
    in_jacks
