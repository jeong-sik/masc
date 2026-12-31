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

type progress =
  | Counted of gauge
  | Uncounted of {
      row : Rect.t;
      reason : string;
    }

type section = {
  heading : Rect.t;
  body : Rect.t;
}

type proof =
  | Rejected of Wire_verification.verification_request
  | Submitted of Wire_verification.verification_request

type criteria_content = {
  target : string;
  observation : string list;
  procedure : string;
}

type t = {
  content : Rect.t;
  title : Rect.t;
  stepper : Rect.t;
  progress : progress option;
  note : (Rect.t * string) option;
  warnings : Rect.t;
  criteria : section;
  criteria_content : criteria_content;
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

let criteria_content ~lang ~headed (g : Wire_goals.goal) =
  let say ~ko ~en = Say.resolve lang (Say.make ~ko ~en) in
  let field ~ko ~en text =
    let linked = Chat_tool_output.rewrite_masc_links_for_markdown text in
    if headed then Printf.sprintf "**%s** %s" (say ~ko ~en) linked else linked
  in
  let observation =
    match g.measurement with
    | Measurement_reported { observed_value; actor; recorded_at; evidence } ->
        [ Printf.sprintf "%s · %s" (say ~ko:"최근 측정" ~en:"Last reported value") observed_value
        ; actor ^ " · " ^ recorded_at
        ; Printf.sprintf "%s · %s" (say ~ko:"근거" ~en:"Evidence") evidence ]
    | Measurement_not_recorded ->
        [ say ~ko:"현재 기준으로 잰 기록이 없습니다." ~en:"No measurement for the current criterion." ]
    | Measurement_unavailable detail ->
        [ say ~ko:"측정 기록을 읽지 못했습니다." ~en:"Could not read the measurement." ^ " " ^ detail ]
    | Measurement_criterion_mismatch ->
        [ say ~ko:"현재 성공 조건과 측정 기록의 기준이 일치하지 않습니다."
            ~en:"The measurement does not match the current criterion." ]
  in
  { target = field ~ko:"성공 조건" ~en:"Success measure" g.measure
  ; observation
  ; procedure = field ~ko:"측정 절차" ~en:"Procedure" g.procedure
  }

let criteria_lines ~theme ~(area : Rect.t) { target; observation; procedure } =
  let open Masc_tui_ui in
  if Rect.is_empty area then []
  else
    let width = area.w in
    let literal = Markdown_line.literal ~width ~base_style:(Typography.primary theme) in
    Markdown.render_lines ~width ~theme target
    @ List.concat_map literal observation
    @ Markdown.render_lines ~width ~theme procedure

let criteria_max_scroll ~theme ~area content =
  Detail_text.rows_max_scroll area (List.length (criteria_lines ~theme ~area content))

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

let of_goal ~bp ~warn_links ~verifications (inner : Rect.t) (m : Model.t)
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
  let progress, rest =
    match Work_store.goal_task_counts_failure m.work with
    | Some reason when rest.h > 0 ->
        let row, rest = take 1 rest in
        (Some (Uncounted { row; reason }), rest)
    | Some _ | None -> (
        match
          ( Work_store.goal_task_counts ~goal_id:g.id m.work
          , Observed.observed_at m.work.planning )
        with
        | Some { Wire_tasks.total; done_count }, Some observed_at
          when total > 0 && rest.h >= 5 ->
            let gauge_rect, rest = take 2 rest in
            (Some (Counted { gauge_rect; done_count; total; observed_at }), rest)
        | Some _, (Some _ | None) | None, (Some _ | None) -> (None, rest))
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
    progress;
    note;
    warnings;
    criteria = section ~headed criteria;
    criteria_content = criteria_content ~lang:m.lang ~headed g;
    proof = Option.map (fun (proof, _) -> (proof, section ~headed:true below)) proof;
    actions;
  }

let max_scroll ~theme ~lang { criteria; criteria_content; proof; _ } =
  let criteria_end = criteria_max_scroll ~theme ~area:criteria.body criteria_content in
  match proof with
  | Some (Rejected request, { body; _ }) ->
      Int.max criteria_end
        (Work_dive_content.rejection_diff_row_count ~lang request - body.h)
  | Some (Submitted _, _) | None -> criteria_end
