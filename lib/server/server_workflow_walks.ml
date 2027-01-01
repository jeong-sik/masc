module Engine = Patchbay_engine
module FC = Patchbay_first_class
module Patch = Patchbay_toml
module Schema = Runtime_schema
module Addon = Lane_addon_config
module Rules = Server_workflow_model_rules
open Result.Syntax

type rack =
  { config : Workspace.config
  ; declarations : (Addon.declaration list, string) result Lazy.t
  ; patches : (Patch.patch_doc list, string) result Lazy.t
  }

let read ~config ~patches =
  let declarations = lazy (
    let config_root = Patchbay_patch_store.config_root_of config in
    let snapshot = Patchbay_offered_jacks.load_addon_config
        ~base_path:config.Workspace.base_path ~config_root in
    if snapshot.complete then Ok snapshot.declarations
    else Error "일부 Add-on 선언을 읽지 못해 출력을 확인할 수 없습니다.")
  in
  { config; declarations; patches }
;;

let selected_output rack (lane : Schema.addon_lane) =
  let+ rows = Lazy.force rack.declarations in
  List.find_map (fun (d : Addon.declaration) ->
    if not (String.equal d.id lane.declaration_id) then None
    else
      List.find_map (fun (o : Lane_addon_types.exact_output) ->
        if String.equal o.name lane.output then Some (d, o.route) else None)
        d.package.exact_outputs) rows
;;

let key lane = Schema.exact_lane_key (Schema.Addon lane)
let missing lane = key lane ^ " · 설치한 Add-on에서 선택한 출력이 아닙니다."

let find_declaration rack lane =
  let+ selected = selected_output rack lane in
  Option.map fst selected
;;

type path =
  { patch_id : string
  ; walk_id : string
  ; keeper : string
  ; reviewer : string option
  }

(* A walk on disk can outlive its host's authorization. Check the hosts
   of the actual walk and its review, just as an enabled patch save does. *)
let admitted path =
  let eligible = Patchbay_patch_store.is_operator_keeper in
  eligible path.keeper && Option.fold ~none:true ~some:eligible path.reviewer
;;

let receiving ~config (lane : Schema.addon_lane) ~run_id patches gates =
  let request_id = "workflow-preview" in
  let event = Patchbay_exact_ring.envelope
      { config; run_id; installation_id = lane.declaration_id; output_id = lane.output
      ; request_id; request_digest = Server_settings_plan.digest request_id; ring = 1 } in
  Engine.step_trigger ~patches ~rosters:[] ~owner_of_subject:(fun ~subject_key:_ -> None)
    ~eval_gate:(fun ~assuming:_ _ -> gates) event
  |> List.filter_map (function
    | Engine.Trigger_patch_walk { patch_id; walk; reviewer; _ } ->
      let reviewer = match reviewer with
        | Patchbay_walks.Not_reviewed -> None
        | Reviewed_by review -> Some review.keeper in
      Some { patch_id; walk_id = FC.slug_to_string walk.id; keeper = walk.keeper; reviewer }
    | Wake_keeper _ | Withheld_from_keeper _ | Withheld_goal_links_unread _
    | Withheld_delivery_unread _ | Withheld_no_member _ | Withheld_loop _
    | Withheld_quorum_short _ | Withheld_gate_unread _ | Withheld_gate_shut _
    | Passed_on _ | Trigger_addon_refresh _ | Trigger_addon_act _ | Trigger_panel_deliberate _ -> None)
  |> List.sort_uniq Stdlib.compare
;;

let handoff rack lane ~run_id =
  let* current = find_declaration rack lane in
  let* d = Option.to_result ~none:(missing lane) current in
  if not (d.enabled && String.equal d.run_id run_id) then
    Error (key lane ^ " · 활성 Add-on의 run_id를 확인하세요.")
  else
    let* patches = Lazy.force rack.patches in
    let run = receiving ~config:rack.config lane ~run_id patches in
    let paths = run Gate_shuts in
    if paths = [] then
      Error (key lane ^ " · 활성 패치에서 추가 조건 없이 실행 절차로 이어지는 선이 필요합니다.")
    else
      let possible = List.sort_uniq Stdlib.compare (paths @ run Gate_opens) in
      let* compared = Masc_result_list.map (fun path ->
        let* () =
          if admitted path then Ok ()
          else Error (path.patch_id ^ " / " ^ path.walk_id ^
                      " · 실행 담당자와 검토자 모두 운영자 Keeper여야 합니다.") in
        let+ patch = List.find_opt (fun (p : Patch.patch_doc) -> String.equal p.id path.patch_id) patches
            |> Option.to_result ~none:"실행 절차의 패치를 찾을 수 없습니다." in
        let revision = Agent_core_sha256.to_hex (Patchbay_patch_store.revision patch) in
        `List [ `String path.patch_id; `String path.walk_id; `String revision ]) possible in
      let names = List.map (fun path ->
        let condition = if List.mem path paths then "" else " (조건부)" in
        path.patch_id ^ " / " ^ path.walk_id ^ " · " ^ path.keeper ^ condition) possible in
      Ok (key lane ^ " → " ^ String.concat ", " names,
          `List [ `String d.revision; `String (Agent_core_sha256.to_hex d.source_revision); `List compared ])
;;

let model_revision rack lane ~assigned =
  let* selected = selected_output rack lane in
  match selected with
  | Some (_, Lane_addon_types.Patch_only) ->
    Error (key lane ^ " · 패치 전용 출력입니다. 비활성 표도 전달을 막습니다. 모델 표를 빼고 patchbay_outputs로 전환하세요.")
  | Some (d, Lane_or_patch) -> Ok (Some d.revision)
  | None -> if assigned then Ok None else Error (missing lane)
;;

let preserve rack ~models ~(existing : Patch.patch_doc) ~(candidate : Patch.patch_doc) =
  if not existing.enabled || existing.walks = [] then Ok () else
  let check (cable : Patchbay_signal.cable) =
    match FC.addon_installation_id cable.from_jack.owner, FC.exact_output_of_port cable.from_jack.port with
    | None, _ | _, None -> Ok ()
    | Some declaration_id, Some output ->
      let* lane = Schema.addon_lane ~declaration_id ~output in
      let* selected = selected_output rack lane in
      match selected with
      | None -> Ok ()
      | Some (d, _) when not d.enabled -> Ok ()
      | Some (d, route) ->
        let* before = Lazy.force rack.patches in
        let after = candidate :: List.filter (fun (p : Patch.patch_doc) ->
          not (String.equal p.id existing.id)) before in
        let run = receiving ~config:rack.config lane ~run_id:d.run_id in
        let reaches patches gates = List.exists admitted (run patches gates) in
        let loses gates = reaches before gates && not (reaches after gates) in
        if not (loses Gate_shuts || loses Gate_opens) then Ok () else
        match route with
        | Lane_addon_types.Patch_only ->
          Error (key lane ^ " · 패치 전용 출력의 마지막 실행 절차가 사라집니다. 다른 선을 먼저 저장하세요.")
        | Lane_or_patch ->
          let* rules = Lazy.force models in
          if List.exists (fun (rule : Rules.t) -> Schema.equal_addon_lane rule.lane lane) rules then Ok ()
          else Error (key lane ^ " · 받을 실행 절차가 사라집니다. 다른 선이나 모델 배정을 먼저 저장하세요.")
  in
  Masc_result_list.iter check existing.cables
;;
