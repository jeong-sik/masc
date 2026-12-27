module FC = Patchbay_first_class
module S = Patchbay_signal
module G = Fusion_seat_graph
module P = Fusion_policy
module Seat = Patchbay_panel
module Ids = Map.Make (String)
open Result.Syntax

type utilities = (FC.slug * S.utility_spec) list

let members (utilities : utilities) =
  List.filter_map (fun (id, spec) ->
    match spec with
    | `Fusion_seat stage -> Some (FC.slug_to_string id, stage)
    | `Gate _ | `Switch _ -> None) utilities

let presets ~utilities =
  members utilities
  |> List.map (fun (_, (stage : Seat.t)) -> stage.preset)
  |> List.sort_uniq FC.compare_slug

let endpoint stages = function
  | FC.Mod_utility id -> Ids.find_opt (FC.slug_to_string id) stages
  | FC.Mod_tasks | FC.Mod_verifier | FC.Mod_keeper _ | FC.Mod_group _
  | FC.Mod_board _ | FC.Mod_schedule _ | FC.Mod_goal _ | FC.Mod_tool _ | FC.Mod_addon _
  | FC.Mod_fusion _ | FC.Mod_walk _ -> None

let endpoints stages (cable : S.cable) =
  endpoint stages cable.from_jack.owner, endpoint stages cable.to_jack.target

(* A cable identifies the seat, not the order. Changing the order must not
   disconnect the seat or let a second seat take its name. *)
let key : Seat.role -> G.node = function
  | Input -> Input
  | Output -> Output
  | Panel (label, _) -> Seat (Panel_seat label)
  | First_judge (label, _) -> Seat (Judge_seat (First label))
  | Final_judge _ -> Seat (Judge_seat Single)

let check ~utilities ~cables ~placed =
  let seats = members utilities in
  let stages = Ids.of_seq (List.to_seq seats) in
  let declared = presets ~utilities in
  let rec unique seen = function
    | [] -> Ok ()
    | (id, (stage : Seat.t)) :: rest ->
        let id_key = stage.preset, key stage.role in
        if List.mem id_key seen then Error ("duplicate panel seat at utility:" ^ id)
        else unique (id_key :: seen) rest
  in
  let check_address = function
    | FC.Mod_fusion slug when not (List.exists (FC.equal_slug slug) declared) ->
        Error ("the patch declares no seats for fusion:" ^ FC.slug_to_string slug)
    | FC.Mod_fusion _ | FC.Mod_utility _ | FC.Mod_tasks | FC.Mod_verifier
    | FC.Mod_keeper _ | FC.Mod_group _ | FC.Mod_board _ | FC.Mod_schedule _
    | FC.Mod_goal _ | FC.Mod_tool _ | FC.Mod_addon _ | FC.Mod_walk _ -> Ok ()
  in
  let check_cable (cable : S.cable) =
    let invalid detail = Error ("panel cable " ^ cable.id ^ " " ^ detail) in
    match endpoints stages cable with
    | None, None ->
        let* () = check_address cable.from_jack.owner in
        check_address cable.to_jack.target
    | Some _, None | None, Some _ ->
        invalid "must join two seats. Connect outside events to the panel module."
    | Some a, Some b ->
        if not (FC.equal_slug a.preset b.preset) then invalid "crosses panels"
        else if not (FC.equal_out_port cable.from_jack.port FC.Out_utility_fire
                     && FC.equal_in_port cable.to_jack.port FC.In_utility_trigger)
        then invalid "must connect out.fire to in.trigger"
        else if cable.filter <> S.Filter_any || Option.is_some cable.gate || cable.exclude_actor
                || cable.wake <> FC.Wake_now
        then invalid "cannot filter, gate or schedule the answers"
        else Ok ()
  in
  let check_boundaries preset =
    let has node = List.exists (fun (_, (stage : Seat.t)) ->
      FC.equal_slug stage.preset preset && G.equal_node (key stage.role) node) seats in
    if has G.Input && has G.Output && has (Seat (Judge_seat Single)) then Ok ()
    else Error ("fusion:" ^ FC.slug_to_string preset ^ " needs an input, a final judge and an output")
  in
  let check_all f = List.fold_left (fun result x -> Result.bind result (fun () -> f x)) (Ok ()) in
  let* () = unique [] seats in
  let* () = check_all check_address placed in
  let* () = check_all check_cable cables in
  check_all check_boundaries declared

type t = {
  preset : FC.slug;
  seats : (string * Seat.role) list;
  cables : S.cable list;
}

let of_patch ~utilities ~cables ~preset =
  let seats =
    members utilities
    |> List.filter_map (fun (id, (seat : Seat.t)) ->
        if FC.equal_slug seat.preset preset then Some (id, seat.role) else None)
  in
  { preset; seats; cables }

let preset t = t.preset

let plan ~default_order { preset; seats; cables } =
  let name = FC.slug_to_string preset in
  let invalid detail = G.Invalid_declaration ("fusion:" ^ name ^ " " ^ detail) in
  let order (model : Seat.model) =
    match model.order with
    | Some order -> Ok order
    | None -> Option.to_result ~none:(invalid "needs a default model order") default_order
  in
  let judge label (model : Seat.model) =
    let+ jmodel = order model in
    { P.jmodel; jlabel = label; jsystem_prompt = model.instructions;
      jweb_tools = model.web_tools; jmax_output_tokens = model.max_output_tokens;
      jtimeout_s = model.timeout_s }
  in
  (* Panel answers identify their author by label and resolved order. Build
     the endpoints and the model arguments together so they agree even
     when two participants use the same order. *)
  let rec collect nodes panels judges final = function
    | [] ->
        let* judge, min_answered =
          Option.to_result ~none:(invalid "has no final judge") final in
        let raw : P.preset =
          { name; panels = List.rev panels; judges = List.rev judges; judge; min_answered } in
        let* validated = P.Validated_preset.of_preset raw
          |> Result.map_error (fun error -> invalid (P.Validated_preset.invalid_to_string error)) in
        let graph = List.filter_map (fun cable ->
          match endpoints nodes cable with
          | Some source, Some target -> Some {G.source; target}
          | None, None | Some _, None | None, Some _ -> None) cables in
        G.validate_preset validated graph
    | (id, (role : Seat.role)) :: rest ->
        let add node = Ids.add id node nodes in
        match role with
        | Input | Output -> collect (add (key role)) panels judges final rest
        | Panel (label, model) ->
            let* route = order model in
            let who = P.panelist_id ~label ~model:route in
            let group : P.panel_group =
              { models = [route]; label; system_prompt = model.instructions;
                web_tools = model.web_tools; max_output_tokens = model.max_output_tokens;
                timeout_s = model.timeout_s } in
            collect (add (G.Seat (Panel_seat who))) (group :: panels) judges final rest
        | First_judge (label, model) ->
            let* spec = judge label model in
            let who = P.panelist_id ~label ~model:spec.jmodel in
            collect (add (G.Seat (Judge_seat (First who)))) panels (spec :: judges) final rest
        | Final_judge (model, minimum) ->
            let* spec = judge "single" model in
            collect (add (key role)) panels judges (Some (spec, minimum)) rest
  in
  collect Ids.empty [] [] None seats

let orders_asked ~default_order wiring =
  match plan ~default_order wiring with
  | Error (_ : G.error) -> []
  | Ok { panels; judge_waves; _ } ->
      let panel_is_asked label =
        List.exists (fun (group : P.panel_group) -> String.equal group.label label) panels in
      let judge_is_asked label =
        List.exists
          (List.exists (fun (step : G.judge_step) -> String.equal step.spec.jlabel label))
          judge_waves in
      let asked ((_ : string), (role : Seat.role)) =
        match role with
        | Input | Output -> None
        | Panel (label, model) -> if panel_is_asked label then Some model.order else None
        | First_judge (label, model) -> if judge_is_asked label then Some model.order else None
        | Final_judge (model, (_ : int)) -> Some model.order in
      List.filter_map asked wiring.seats
