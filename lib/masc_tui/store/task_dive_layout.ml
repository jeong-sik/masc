open Masc_tui_core
open Masc_tui_protocol
module Layout = Masc_tui_ui.Layout

type verification = {
  request : Wire_verification.verification_request;
  area : Rect.t;
  notices : Rect.t;
  heading : Rect.t;
  checklist : Rect.t;
  diff : Rect.t;
}

type t = {
  title : Rect.t;
  stepper : Rect.t;
  assignee : Rect.t;
  started : Rect.t;
  goal : Rect.t;
  description : Task_detail_layout.description option;
  verification : verification option;
  notices : Rect.t;
  keys : Rect.t;
}

let notices_max_rows = 2
let take rows rect = Rect.split_v rect ~top_h:rows

let notice_rows work ~room =
  Work_store.verification_notice_rows ~max_rows:(Int.min notices_max_rows room) work

(* The task card already shows its creation requirements. Keep any additional
   verification requirements and every submitted reference, even when a
   reference has the same name as one of the requested artifacts. Opening
   the verification still reads its original request from Work_store. *)
let verification_for_display (task : Wire_tasks.task)
    (request : Wire_verification.verification_request) =
  match task.contract with
  | None -> request
  | Some criteria ->
      let additional shown items =
        let requested = Work_store.String_set.of_list shown in
        List.filter (fun item -> not (Work_store.String_set.mem item requested)) items
      in
      { request with
        completion_contract = additional criteria.completion_contract request.completion_contract;
        required_artifacts = additional criteria.required_evidence request.required_artifacts;
      }

(* The heading comes before the notices when there is no room for both. *)
let verification_in work (area : Rect.t) request =
  let notices, rest = take (notice_rows work ~room:(area.h - 1)) area in
  let heading, rest = take 1 rest in
  let checklist, diff =
    match Layout.split_v rest [ Layout.Ratio 0.45; Layout.Flex 1 ] with
    | [ checklist; diff ] -> (checklist, diff)
    | _ -> (rest, Rect.empty)
  in
  { request; area; notices; heading; checklist; diff }

let of_task ~lang ~bp inner work (task : Wire_tasks.task) =
  let has_subtitle = Option.is_some (Wire_tasks.assignee task.status) in
  let { Dive_frame.title; body; keys } =
    Dive_frame.make ~bp ~spaced:true ~title_rows:(if has_subtitle then 2 else 1) inner
  in
  let stepper, rest = take 1 body in
  let assignee, rest = take 1 rest in
  let started, rest = take 1 rest in
  let goal, rest = take 1 rest in
  let request = Work_store.verification_for_task ~task work in
  let described, below =
    take
      (match Task_detail_layout.has_description task, request with
      | false, _ -> 0
      | true, Some _ -> Int.max 1 (rest.h / 2)
      | true, None -> rest.h - notice_rows work ~room:rest.h)
      rest
  in
  let verification =
    match request with
    | Some v when below.h > 0 ->
        Some (verification_in work below (verification_for_display task v))
    | Some _ | None -> None
  in
  {
    title;
    stepper;
    assignee;
    started;
    goal;
    description = Task_detail_layout.description_for ~lang task described;
    verification;
    notices =
      (match request with
      | Some _ -> Rect.empty
      | None -> fst (take (notice_rows work ~room:below.h) below));
    keys;
  }

let description_max_scroll ~theme { description; _ } =
  Option.fold description ~none:0
    ~some:(fun ({ heading = _; body; markdown } : Task_detail_layout.description) ->
      Detail_text.markdown_max_scroll ~theme ~width:body.w ~height:body.h markdown)

let verification_max_scroll ~lang { verification; _ } =
  Option.fold verification ~none:0 ~some:(fun { request; checklist; diff; _ } ->
      Int.max
        (Detail_text.rows_max_scroll checklist
           (Work_dive_content.evidence_checklist_row_count request))
        (Detail_text.rows_max_scroll diff
           (Work_dive_content.rejection_diff_row_count ~lang request)))
