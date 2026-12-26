module FC = Patchbay_first_class
module Laws = Tool_cable_laws

type wired_keeper = { keeper : string; patch_id : string }

type law_judge = string * FC.slug

type refusal = (wired_keeper, law_judge) Laws.refusal

(* [patch_id] only says whose cable a refusal is about. The laws never read
   it. *)
let equal_wired_keeper (a : wired_keeper) (b : wired_keeper) =
  String.equal a.keeper b.keeper

let equal_law_judge ((patch_a, judge_a) : law_judge) ((patch_b, judge_b) : law_judge) =
  String.equal patch_a patch_b && FC.equal_slug judge_a judge_b

(* The jack grammar gives both ports to a Keeper only, so a jack of another
   module never holds one. *)
let keeper_of ~patch_id = function
  | FC.Mod_keeper keeper -> Some { keeper; patch_id }
  | FC.Mod_group _ | FC.Mod_goal _ | FC.Mod_tasks | FC.Mod_verifier
  | FC.Mod_fusion _ | FC.Mod_board _ | FC.Mod_schedule _ | FC.Mod_addon _
  | FC.Mod_tool _ | FC.Mod_utility _ | FC.Mod_walk _ ->
      None

let law_source ~patch_id (jack : FC.out_jack) =
  match (FC.path_source_of_port jack.port, keeper_of ~patch_id jack.owner) with
  | Some (FC.Tool_input_source judge), Some keeper ->
      Laws.From_tool_input (keeper, Option.map (fun id -> (patch_id, id)) judge)
  | Some (FC.Tool_input_source (_ : FC.slug option)), None
  | ( ( Some
          ( FC.Connector_message_source
          | FC.Connector_answer_source (_ : FC.slug option) )
      | None ),
      (Some (_ : wired_keeper) | None) ) ->
      Laws.From_elsewhere

let law_target ~patch_id (jack : FC.in_jack) =
  if FC.equal_in_port jack.port FC.In_tool_run then
    Option.fold ~none:Laws.To_elsewhere
      ~some:(fun keeper -> Laws.To_tool_run keeper)
      (keeper_of ~patch_id jack.target)
  else Laws.To_elsewhere

let law_cable ~patch_id (cable : Patchbay_signal.cable) =
  {
    Laws.cable_from = law_source ~patch_id cable.from_jack;
    cable_to = law_target ~patch_id cable.to_jack;
  }

let wired ~patch_id cables =
  List.filter_map
    (fun cable ->
      match (law_cable ~patch_id cable).Laws.cable_from with
      | Laws.From_tool_input (keeper, (_ : law_judge option)) -> Some keeper
      | Laws.From_elsewhere -> None)
    cables

let judges_asked ~patch_id cables =
  List.filter_map
    (fun cable ->
      match (law_cable ~patch_id cable).Laws.cable_from with
      | Laws.From_tool_input ((_ : wired_keeper), judge) ->
          Option.map (fun ((_ : string), id) -> id) judge
      | Laws.From_elsewhere -> None)
    cables

let check patches =
  let judges =
    List.concat_map
      (fun (patch_id, judges, (_ : Patchbay_signal.cable list)) ->
        List.map (fun (judge : Patchbay_judges.judge) -> (patch_id, judge.id)) judges)
      patches
  in
  let cables =
    List.concat_map
      (fun (patch_id, (_ : Patchbay_judges.judge list), cables) ->
        List.map (law_cable ~patch_id) cables)
      patches
  in
  Laws.check equal_wired_keeper equal_law_judge judges cables

let refused_keeper : refusal -> wired_keeper = function
  | Laws.Tool_input_elsewhere keeper
  | Laws.Tool_run_other_input keeper
  | Laws.Tool_input_unjudged keeper
  | Laws.Tool_judge_unknown (keeper, (_ : law_judge))
  | Laws.Tool_input_twice keeper ->
      keeper

let refusal_to_string (refusal : refusal) =
  let { keeper; patch_id } = refused_keeper refusal in
  let because =
    match refusal with
    | Laws.Tool_input_elsewhere (_ : wired_keeper) ->
        "out.tool_input goes only to the same Keeper's in.tool_run"
    | Laws.Tool_run_other_input (_ : wired_keeper) ->
        "in.tool_run takes only the same Keeper's out.tool_input"
    | Laws.Tool_input_unjudged (_ : wired_keeper) ->
        "a cable from out.tool_input names no judge, so every call it takes would \
         run unread"
    | Laws.Tool_judge_unknown ((_ : wired_keeper), ((_ : string), judge)) ->
        Printf.sprintf "a cable names the judge '%s', which the patch does not declare"
          (FC.slug_to_string judge)
    | Laws.Tool_input_twice (_ : wired_keeper) ->
        "out.tool_input already starts a cable in an enabled patch, and one call has \
         one judge"
  in
  Printf.sprintf "keeper:%s in patch '%s': %s" keeper patch_id because
