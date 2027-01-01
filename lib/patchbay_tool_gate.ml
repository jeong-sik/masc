module Laws = Tool_cable_laws
module Passage = Patchbay_passage

let closed ~base_path ~keeper_name ({ patch; cable; _ } : Patchbay_tool_path.t) =
  Patchbay_connector_gate.followed_cable_withheld
    ~config:(Workspace.default_config base_path)
    ~keeper_name patch cable

let judge ~base_path ~keeper_name ~patch_id ~judge ~call_id ~tells_place ~tells_results ~turn
    ~call =
  Patchbay_judgment.ask ~base_path ~keeper_name ~patch_id ~judge ~call_id ~tells_place
    ~tells_results ~turn ~call ()

(* The client can take its call back after the verdict too, so that one does not
   say that there was none. *)
let unjudged_ko = function
  | Patchbay_judges.Nobody_to_ask -> "심판의 판정 없음: 물을 수 있는 모델 없음"
  | Patchbay_judges.Every_model_resting ->
      "심판의 판정 없음: 모델의 계정이 모두 한도에 닿음"
  | Patchbay_judges.No_verdict -> "심판의 판정 없음: 읽을 수 있는 판정 없음"
  | Patchbay_judges.Call_withdrawn -> "부른 쪽이 기다리다 거둬들임"

(* A call that runs is named by its id. The judge's own words are left out: the
   whole workspace reads this record. *)
let outcome ~call_id (ended : Keeper_gate_cable.ended) : Passage.outcome =
  match ended with
  | Laws.Runs_judged -> Passage.Delivered { row_id = Some call_id }
  | Laws.Asks_person (_ : string) ->
      Passage.Refused { detail = "심판이 사람에게 맡기라고 함" }
  | Laws.Waits_already (Ok (_ : Keeper_approval_queue_result.pending_submission)) ->
      Passage.Refused { detail = "같은 호출에 이미 열린 승인이 있음" }
  | Laws.Waits_already (Error (_ : Keeper_approval_queue_result.storage_error)) ->
      Passage.Refused { detail = "승인 기록을 읽지 못함" }
  | Laws.Call_stops (Laws.Stop_closed reason) -> Passage.Not_delivered reason
  | Laws.Call_stops (Laws.Stop_judged (reason, (_ : string))) ->
      Passage.Refused
        { detail = "심판이 멈춤: " ^ Patchbay_event_words.walk_block_reason_ko reason }
  | Laws.Call_stops (Laws.Stop_unjudged silence) ->
      Passage.Refused { detail = unjudged_ko silence }
  | Laws.Call_stops Laws.Stop_path_changed ->
      Passage.Refused { detail = "판정하는 사이 케이블이나 심판이 바뀜" }
  | Laws.Call_stops Laws.Stop_path_unread ->
      Passage.Refused { detail = "판정한 뒤 패치를 다시 읽지 못함" }

let record ~base_path ~keeper_name ({ patch_id; patch_revision; cable_id; ends } : Keeper_gate_cable.cable)
    (envelope : Patchbay_signal.trigger_envelope) ended =
  let origin_turn_ref =
    match Dispatch_caller.current_keeper () with
    | Some current when String.equal current keeper_name ->
        Dispatch_caller.current_turn_ref ()
    | Some _ | None -> None
  in
  Patchbay_keeper_delivery.record_passage
    ~config:(Workspace.default_config base_path)
    ~now:(Time_compat.now ()) ~patch_id ~patch_revision:(Some (Lazy.Mutexed.force patch_revision))
    ~cable_id ~ends ~envelope
    ~receiver:(Passage.Tool_run { keeper = keeper_name })
    ?origin_turn_ref
    (outcome ~call_id:envelope.event_id ended);
  Workspace_dataset_event.announce Workspace_dataset_event.Patchbay

let host = { Keeper_gate_cable.closed; judge; record }
