open Masc_tui_core
open Masc_tui_protocol

type fact =
  | Started
  | Goal_link
  | Awaiting_verification of { verification_id : string; submitted_at : string }
  | Completed of { completed_at : string; notes : string option }
  | Evidence of {
      request : Wire_verification.verification_request option;
      notice : Say.t option;
    }

type description = {
  heading : Rect.t;
  body : Rect.t;
  markdown : string;
}

type t = {
  content : Rect.t;
  title : Rect.t;
  facts : (Rect.t * fact) list;
  description : description option;
  below : Rect.t;
}

let title_band_min_height = 7

let missing_request (task : Wire_tasks.task) =
  match task.status with
  | Wire_tasks.AwaitingVerification { verification_id; _ } ->
      Some
        (Say.make
           ~ko:("검증 요청 미보고 · " ^ verification_id)
           ~en:("Verification request not reported · " ^ verification_id))
  | Wire_tasks.Todo | Wire_tasks.Claimed _ | Wire_tasks.InProgress _
  | Wire_tasks.Done _ | Wire_tasks.Cancelled _ ->
      None

let evidence (work : Work_store.t) task =
  let request = Work_store.verification_for_task ~task work in
  let notice =
    match Work_store.verification_read_notices work, request with
    | notice :: _, _ -> Some notice
    | [], None -> missing_request task
    | [], Some _ -> None
  in
  match request, notice with
  | None, None -> None
  | Some _, _ | _, Some _ -> Some (Evidence { request; notice })

let facts work (task : Wire_tasks.task) =
  let outcome =
    match task.status with
    | Wire_tasks.AwaitingVerification { verification_id; submitted_at; _ } ->
        Some (Awaiting_verification { verification_id; submitted_at })
    | Wire_tasks.Done { completed_at; notes; _ } ->
        Some (Completed { completed_at; notes })
    | Wire_tasks.Todo | Wire_tasks.Claimed _ | Wire_tasks.InProgress _
    | Wire_tasks.Cancelled _ ->
        None
  in
  Started :: Goal_link
  :: List.filter_map Fun.id [ outcome; evidence work task ]

let criteria (task : Wire_tasks.task) =
  match task.contract with
  | None | Some { completion_contract = []; required_evidence = [] } -> None
  | Some _ as contract -> contract

let has_description (task : Wire_tasks.task) =
  Option.is_some task.description || Option.is_some (criteria task)

(* Both cards scroll the original requirements together with the task text.
   Put the free-form Markdown last so an open code fence cannot hide them. *)
let description_for ~lang (task : Wire_tasks.task) (area : Rect.t) =
  let say ~ko ~en = Say.resolve lang (Say.make ~ko ~en) in
  let items label = function
    | [] -> []
    | values ->
        let bullet text = "- " ^ Text_util.sanitize_literal_line text in
        [ String.concat "\n" (("### " ^ label) :: List.map bullet values) ]
  in
  let sections =
    match criteria task with
    | None -> Option.to_list task.description
    | Some contract ->
        items (say ~ko:"완료 조건" ~en:"Completion criteria") contract.completion_contract
        @ items (say ~ko:"필요한 증거" ~en:"Required evidence") contract.required_evidence
        @ (match task.description with
           | None -> []
           | Some text -> [ "### " ^ say ~ko:"설명" ~en:"Description" ^ "\n\n" ^ text ])
  in
  match sections with
  | [] -> None
  | _ :: _ when area.h <= 0 -> None
  | _ :: _ ->
      let heading, body =
        Rect.split_v area ~top_h:(if area.h >= 3 then 1 else 0)
      in
      let markdown =
        Chat_tool_output.rewrite_masc_links_for_markdown (String.concat "\n\n" sections)
      in
      Some { heading; body; markdown }

let of_task ~lang ~bp (inner : Rect.t) (work : Work_store.t) (task : Wire_tasks.task) =
  let take rows rect = Rect.split_v rect ~top_h:rows in
  let content = Detail_text.ops_pad_content ~bp inner in
  let title, rest =
    take (if content.h >= title_band_min_height then 2 else 0) content
  in
  let _, rest = take (if content.h >= 12 then 1 else 0) rest in
  let facts, rest =
    let facts = List.take rest.h (facts work task) in
    let rows, rest = take (List.length facts) rest in
    (List.mapi (fun i fact -> ({ rows with y = rows.y + i; h = 1 }, fact)) facts, rest)
  in
  let description = description_for ~lang task rest in
  let below = match description with None -> rest | Some d -> d.body in
  { content; title; facts; description; below }

let max_scroll ~theme { description; _ } =
  match description with
  | None -> 0
  | Some { body; markdown; heading = _ } ->
      Detail_text.markdown_max_scroll ~theme ~width:body.w ~height:body.h markdown
