module FC = Patchbay_first_class
module S = Patchbay_signal
module G = Panel_seat_graph
module Part = Patchbay_panel
module Ids = Map.Make (String)
module Names = Set.Make (String)
open Result.Syntax

type utilities = (FC.slug * S.utility_spec) list

let members (utilities : utilities) =
  List.filter_map (fun (id, spec) ->
    match spec with
    | `Panel_seat part -> Some (FC.slug_to_string id, part)
    | `Gate _ | `Switch _ -> None) utilities

let presets ~utilities =
  members utilities
  |> List.map (fun (_, (part : Part.t)) -> part.preset)
  |> List.sort_uniq FC.compare_slug

let endpoint parts = function
  | FC.Mod_utility uid ->
      let id = FC.slug_to_string uid in
      Option.map (fun part -> id, part) (Ids.find_opt id parts)
  | FC.Mod_tasks | FC.Mod_verifier | FC.Mod_keeper _ | FC.Mod_group _
  | FC.Mod_board _ | FC.Mod_schedule _ | FC.Mod_goal _ | FC.Mod_tool _ | FC.Mod_addon _
  | FC.Mod_panel _ | FC.Mod_walk _ -> None

(* An incomplete patch can be saved while disabled. A second input or output
   would give an external jack two meanings even in the editor. *)
let index parts =
  let rec add by_id inputs outputs = function
    | [] -> Ok by_id
    | (id, (part : Part.t)) :: rest ->
        let preset = FC.slug_to_string part.preset in
        if Ids.mem id by_id then Error ("duplicate utility:" ^ id)
        else
          let by_id = Ids.add id part by_id in
          match part.role with
          | Input when Names.mem preset inputs -> Error ("duplicate panel_input for " ^ preset)
          | Output when Names.mem preset outputs -> Error ("duplicate panel_output for " ^ preset)
          | Input -> add by_id (Names.add preset inputs) outputs rest
          | Output -> add by_id inputs (Names.add preset outputs) rest
          | Model _ | Compare _ | Collect _ -> add by_id inputs outputs rest
  in
  add Ids.empty Names.empty Names.empty parts

let inspect ~parts ~cables ~placed =
  let* by_id = index parts in
  let declared = List.fold_left (fun names (_, (part : Part.t)) ->
    Names.add (FC.slug_to_string part.preset) names) Names.empty parts in
  let check_address = function
    | FC.Mod_panel slug when not (Names.mem (FC.slug_to_string slug) declared) ->
        Error ("the patch declares no utilities for panel:" ^ FC.slug_to_string slug)
    | FC.Mod_panel _ | FC.Mod_utility _ | FC.Mod_tasks | FC.Mod_verifier
    | FC.Mod_keeper _ | FC.Mod_group _ | FC.Mod_board _ | FC.Mod_schedule _
    | FC.Mod_goal _ | FC.Mod_tool _ | FC.Mod_addon _ | FC.Mod_walk _ -> Ok ()
  in
  let add inputs (cable : S.cable) =
    let invalid detail = Error ("panel cable " ^ cable.id ^ " " ^ detail) in
    match endpoint by_id cable.from_jack.owner, endpoint by_id cable.to_jack.target with
    | None, None ->
        let* () = check_address cable.from_jack.owner in
        let+ () = check_address cable.to_jack.target in
        inputs
    | Some _, None | None, Some _ ->
        invalid "must stay within the panel. Connect outside events to the panel module."
    | Some (source, a), Some (target, b) ->
        if not (FC.equal_slug a.preset b.preset) then invalid "crosses panels"
        else if not (FC.equal_out_port cable.from_jack.port FC.Out_utility_fire
                     && FC.equal_in_port cable.to_jack.port FC.In_utility_trigger)
        then invalid "must connect out.fire to in.trigger"
        else if cable.filter <> S.Filter_any || Option.is_some cable.gate || cable.exclude_actor
                || cable.wake <> FC.Wake_now || cable.to_members <> S.Every_member
        then invalid "cannot filter, gate or schedule the answers"
        else
          let prepend sources = Some (source :: Option.value ~default:[] sources) in
          Ok (Ids.update target prepend inputs)
  in
  let* () = List.fold_left (fun result addr ->
    Result.bind result (fun () -> check_address addr)) (Ok ()) placed in
  List.fold_left (fun result cable -> Result.bind result (fun inputs -> add inputs cable))
    (Ok Ids.empty) cables

let check ~utilities ~cables ~placed =
  let+ _ = inspect ~parts:(members utilities) ~cables ~placed in
  ()

type t = {
  preset : FC.slug;
  declarations : (Part.model G.declaration list, G.error) result;
}

let of_patch ~utilities ~cables ~preset =
  let parts = members utilities in
  let declarations =
    let+ sources = inspect ~parts ~cables ~placed:[]
      |> Result.map_error (fun why -> G.Invalid_declaration why) in
    List.filter_map (fun (id, (part : Part.t)) ->
      if not (FC.equal_slug part.preset preset) then None
      else
        let kind = match part.role with
          | Input -> G.Input
          | Model settings -> G.Model settings
          | Collect minimum -> G.Collect minimum
          | Compare settings -> G.Compare settings
          | Output -> G.Output in
        let inputs = Ids.find_opt id sources |> Option.value ~default:[] |> List.rev in
        Some { G.id; kind; inputs }) parts
  in
  { preset; declarations }

let preset t = t.preset

let compile ~default_order { preset; declarations } =
  let* declarations = declarations in
  let resolve ~id (model : Part.model) =
    let+ order =
      match model.order with
      | Some order -> Ok order
      | None ->
          let missing = Printf.sprintf "panel:%s utility:%s needs a default model order"
            (FC.slug_to_string preset) id in
          Option.to_result ~none:(G.Invalid_declaration missing) default_order
    in
    { G.order; instructions = model.instructions; web_tools = model.web_tools;
      max_output_tokens = model.max_output_tokens; timeout_s = model.timeout_s }
  in
  let+ plan = G.compile_with ~resolve declarations in
  declarations, plan

let plan ~default_order wiring = Result.map snd (compile ~default_order wiring)

let orders_asked ~default_order wiring =
  match compile ~default_order wiring with
  | Error _ -> []
  | Ok (declarations, plan) ->
      let selected = List.fold_left (List.fold_left (fun names (step : G.step) ->
        Names.add step.id names)) Names.empty plan.waves in
      List.filter_map (fun (step : Part.model G.declaration) ->
        match step.kind with
        | G.Model model | G.Compare model ->
            if Names.mem step.id selected then Some model.order else None
        | G.Input | G.Collect _ | G.Output -> None) declarations
