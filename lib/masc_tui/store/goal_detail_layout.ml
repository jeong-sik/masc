open Masc_tui_core
open Masc_tui_protocol

type hold = {
  glyph : Glyph.t;
  tone : Theme.status_token;
  label : Say.t;
}

let resume_stage = function
  | Wire_goals.Resume_executing -> 0
  | Wire_goals.Resume_verifying -> 1
  | Wire_goals.Resume_awaiting_confirmation -> 2

let stage_of_phase = function
  | Wire_goals.Executing -> (0, None)
  | Wire_goals.Verifying -> (1, None)
  | Wire_goals.Awaiting_confirmation -> (2, None)
  | Wire_goals.Completed -> (4, None)
  | Wire_goals.Dropped ->
      ( 0
      , Some
          {
            glyph = Glyph.Live_failing;
            tone = Theme.Status_historical;
            label = Say.make ~ko:"중단됨" ~en:"Dropped";
          } )
  | Wire_goals.Paused resume ->
      ( resume_stage resume
      , Some
          {
            glyph = Glyph.Live_paused;
            tone = Theme.Status_historical;
            label = Say.make ~ko:"보류됨" ~en:"Paused";
          } )
  | Wire_goals.Blocked resume ->
      ( resume_stage resume
      , Some
          {
            glyph = Glyph.Live_failing;
            tone = Theme.Status_critical;
            label = Say.make ~ko:"차단됨" ~en:"Blocked";
          } )

let stepper_rows phase =
  match stage_of_phase phase with _, Some _ -> 2 | _, None -> 1

type gauge = {
  gauge_rect : Rect.t;
  done_count : int;
  total : int;
  observed_at : Clock.Mono.t;
}

type section = {
  heading : Rect.t;
  body : Rect.t;
}

type proof =
  | Rejected of Wire_verification.verification_request
  | Submitted of Wire_verification.verification_request

type t = {
  content : Rect.t;
  title : Rect.t;
  stepper : Rect.t;
  gauge : gauge option;
  note : (Rect.t * string) option;
  warnings : Rect.t;
  criteria : section;
  criteria_markdown : string;
  proof : (proof * section) option;
  actions : Rect.t;
}

let title_band_min_height = 8

let link_warnings (m : Model.t) =
  let unattributed =
    match Observed.to_option m.work.candle_ledger with
    | Some ledger -> ledger.diagnostics.unattributed_count
    | None -> 0
  in
  (Work_store.unlinked_task_count m.work, unattributed)

let take rows rect = Rect.split_v rect ~top_h:rows
let skip rows rect = snd (take rows rect)
let row_if shown rect = take (if shown then 1 else 0) rect

let section ~headed rect =
  let heading, body = row_if headed rect in
  { heading; body }

(* A measured value or a note can itself contain Markdown. Display those
   characters literally instead of turning the observation into a link. *)
let literal text =
  let buf = Buffer.create (String.length text) in
  String.iter
    (fun ch ->
      (match ch with
       | '!' .. '/' | ':' .. '@' | '[' .. '`' | '{' .. '~' -> Buffer.add_char buf '\\'
       | _ -> ());
      Buffer.add_char buf ch)
    text;
  Buffer.contents buf

let measurement_text ~lang value =
  let say ~ko ~en = Say.resolve lang (Say.make ~ko ~en) in
  match value with
  | Wire_goals.Measurement_reported { observed_value; actor; recorded_at; evidence } ->
      Printf.sprintf "**%s** %s · %s · %s  \n**%s** %s"
        (say ~ko:"최근 측정" ~en:"Last reported value")
        (literal observed_value) (literal actor) (literal recorded_at)
        (say ~ko:"근거" ~en:"Evidence") (literal evidence)
  | Measurement_not_recorded ->
      say ~ko:"현재 기준으로 잰 기록이 없습니다."
        ~en:"No measurement for the current criterion."
  | Measurement_unavailable detail ->
      say ~ko:"측정 기록을 읽지 못했습니다." ~en:"Could not read the measurement."
      ^ " " ^ literal detail
  | Measurement_criterion_mismatch ->
      say ~ko:"현재 성공 조건과 측정 기록의 기준이 일치하지 않습니다."
        ~en:"The measurement does not match the current criterion."

let criteria_text ~lang ~headed (g : Wire_goals.goal) =
  let linked = Chat_tool_output.rewrite_masc_links_for_markdown in
  let field ~ko ~en text =
    if headed then Printf.sprintf "**%s** %s" (Say.resolve lang (Say.make ~ko ~en)) (linked text)
    else linked text
  in
  let target = field ~ko:"성공 조건" ~en:"Success measure" g.measure in
  let procedure = field ~ko:"측정 절차" ~en:"Procedure" g.procedure in
  let observation = measurement_text ~lang g.measurement in
  match g.measurement with
  | Measurement_not_recorded ->
      target ^ (if headed then "\n\n" else " · ") ^ procedure ^ "\n\n" ^ observation
  | Measurement_reported _ | Measurement_unavailable _ | Measurement_criterion_mismatch ->
      String.concat (if headed then "\n\n" else "  \n") [target; observation; procedure]

(* A rejection takes the room of the evidence: its rows hold the evidence
   already, against what was asked for. *)
let proof_with_rows ~rows verifications =
  let rejected =
    List.find_opt
      (fun v ->
        match Wire_verification.verification_outcome v with
        | Verification_rejected -> true
        | Verification_passed | Verification_pending | Verification_without_verdict
        | Verification_superseded ->
            false)
      verifications
  in
  match rejected, verifications with
  | Some request, _ when rows >= 10 -> Some (Rejected request, Int.min 6 (rows / 3))
  | None, request :: _ when rows >= 9 -> Some (Submitted request, Int.min 4 (rows / 3))
  | (Some _ | None), _ -> None

let of_goal ~bp ~warn_links ~linked ~verifications (inner : Rect.t) (m : Model.t)
    (g : Wire_goals.goal) =
  let content = Detail_text.ops_pad_content ~bp inner in
  let title, rest =
    take (if content.h >= title_band_min_height then 2 else 1) content
  in
  let rest = skip (if content.h >= 16 then 1 else 0) rest in
  let rest, actions =
    let action_rows = if rest.h >= 4 then 2 else if rest.h >= 2 then 1 else 0 in
    take (rest.h - action_rows) rest
  in
  let stepper, below = take (stepper_rows g.phase) rest in
  let rest = skip (if rest.h >= 12 then 1 else 0) below in
  let gauge, rest =
    match
      ( Work_store.linked_task_completion m.work linked
      , Observed.observed_at m.work.planning )
    with
    | Some (done_count, total), Some observed_at when rest.h >= 5 ->
        let gauge_rect, rest = take 2 rest in
        (Some { gauge_rect; done_count; total; observed_at }, rest)
    | Some _, (Some _ | None) | None, (Some _ | None) -> (None, rest)
  in
  let note, rest =
    match Wire_goals.review_text g with
    | Some text when rest.h > 0 && not (String.equal (String.trim text) "") ->
        let row, rest = take 1 rest in
        (Some (row, text), rest)
    | Some _ | None -> (None, rest)
  in
  let warnings, rest =
    let unlinked, unattributed = link_warnings m in
    row_if (warn_links && (unlinked > 0 || unattributed > 0)) rest
  in
  let proof = proof_with_rows ~rows:rest.h verifications in
  let proof_rows = match proof with Some (_, rows) -> rows | None -> 0 in
  let criteria, below = take (rest.h - proof_rows) rest in
  let headed = criteria.h >= 3 in
  {
    content;
    title;
    stepper;
    gauge;
    note;
    warnings;
    criteria = section ~headed criteria;
    criteria_markdown = criteria_text ~lang:m.lang ~headed g;
    proof = Option.map (fun (proof, _) -> (proof, section ~headed:true below)) proof;
    actions;
  }

let max_scroll ~theme ~lang { criteria; criteria_markdown; proof; _ } =
  let criteria_end =
    Detail_text.markdown_max_scroll ~theme ~width:criteria.body.w
      ~height:criteria.body.h criteria_markdown
  in
  match proof with
  | Some (Rejected request, { body; _ }) ->
      Int.max criteria_end
        (Work_dive_content.rejection_diff_row_count ~lang request - body.h)
  | Some (Submitted _, _) | None -> criteria_end
