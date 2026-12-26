open Masc_tui_core
open Masc_tui_protocol
module Layout = Masc_tui_ui.Layout

type subject =
  | Goal of Wire_goals.goal
  | Task of Wire_tasks.task
  | Verification of Wire_verification.verification_request

let subject (m : Model.t) =
  match Model.active_inspector m with
  | Some (Nav.Verification_inspector req_id) ->
      List.find_opt
        (fun (request : Wire_verification.verification_request) ->
          String.equal request.request_id req_id)
        (Work_store.verifications_list m.work)
      |> Option.map (fun request -> Verification request)
  | Some
      ( Nav.Tool_inspector _ | Nav.Skill_inspector _ | Nav.Exact_run_inspector _
      | Nav.File_inspector _ ) ->
      None
  | None -> (
      match m.nav.workspace with
      | Nav.Work when Model.is_zoomed_active m -> (
          match m.work.active_tab with
          | Nav.Work_pipeline ->
              Option.map (fun goal -> Goal goal) (Work_store.selected_goal m.work)
          | Nav.Work_tasks ->
              Option.map (fun task -> Task task) (Work_store.selected_task m.work)
          | Nav.Work_schedules | Nav.Work_inbox | Nav.Work_candle_scorecard
          | Nav.Work_harness ->
              None)
      | Nav.Work | Nav.Pulse | Nav.Keepers | Nav.Knowledge | Nav.Runtime | Nav.Infra
        ->
          None)

let raw_json = function
  | Goal goal -> Work_dive_content.json_of_goal goal
  | Task task -> Work_dive_content.json_of_task task
  | Verification request -> Work_dive_content.json_of_verification request

type pane =
  | Goal_tasks of Wire_goals.goal
  | Goal_verifications of Wire_goals.goal
  | Task_description of Wire_tasks.task
  | Task_verification of Wire_tasks.task * Wire_verification.verification_request
  | Verification_card of Wire_verification.verification_request
  | Raw_json of subject

let card_panes work = function
  | Goal goal -> [ Goal_tasks goal; Goal_verifications goal ]
  | Task task -> (
      match Task_detail_layout.has_description task, Work_store.verification_for_task ~task work with
      | true, Some request ->
          [ Task_description task; Task_verification (task, request) ]
      | false, Some request -> [ Task_verification (task, request) ]
      | _, None -> [ Task_description task ])
  | Verification request -> [ Verification_card request ]

(* A screen this wide holds the raw JSON beside what it is of. *)
let raw_json_beside_min_width = 88

let panes ~width (m : Model.t) =
  match subject m with
  | None -> []
  | Some subject ->
      let card = card_panes m.work subject in
      if not m.infra.show_raw_json then card
      else if width >= raw_json_beside_min_width then
        card @ [ Raw_json subject ]
      else [ Raw_json subject ]

let cards ~bp (rect : Rect.t) (m : Model.t) =
  if Option.is_none (subject m) || not m.infra.show_raw_json then (rect, Rect.empty)
  else if rect.w < raw_json_beside_min_width then (Rect.empty, rect)
  else
    let ratio =
      Sidebar_layout.effective_split_ratio_for_width ~total_w:rect.w ~base:0.58 m
    in
    match Layout.split_h_bp bp rect [ Layout.Ratio ratio; Layout.Flex 1 ] with
    | [ card; json ] -> (card, json)
    | _ -> (rect, Rect.empty)

(* The title goes with the first part and the keys with the second. *)
let parted (card : Rect.t) (second : Rect.t) =
  if Rect.is_empty second then [ card; Rect.empty ]
  else
    let above, below = Rect.split_v card ~top_h:(second.y - card.y) in
    [ above; below ]

let card_parts ~bp card (m : Model.t) subject =
  let inner = Masc_tui_ui.Card.inner_rect card in
  match subject, card_panes m.work subject with
  | Goal goal, _ ->
      let layout = Goal_dive_layout.of_goal ~bp ~lang:m.lang inner m.work goal in
      parted card layout.verifications.verifications_heading
  | Task task, [ _; _ ] ->
      let layout = Task_dive_layout.of_task ~lang:m.lang ~bp inner m.work task in
      parted card
        (Option.fold layout.verification ~none:Rect.empty
           ~some:(fun (part : Task_dive_layout.verification) -> part.area))
  | (Task _ | Verification _), _ -> [ card ]

let in_focus_order ~bp rect (m : Model.t) =
  let card, json = cards ~bp rect m in
  let parts =
    if Rect.is_empty card then []
    else Option.fold (subject m) ~none:[] ~some:(card_parts ~bp card m)
  in
  if Rect.is_empty json then parts else parts @ [ json ]
