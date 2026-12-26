open Masc_tui_core
open Masc_tui_protocol
module Layout = Masc_tui_ui.Layout

type tasks = {
  tasks_heading : Rect.t;
  task_rows : Rect.t;
}

type verifications = {
  verifications_heading : Rect.t;
  notices : Rect.t;
  verification_rows : Rect.t;
  checklist : Rect.t;
  diff : Rect.t;
}

type t = {
  title : Rect.t;
  subtitle : string option;
  stepper : Rect.t;
  criteria : Rect.t;
  criteria_markdown : string;
  tasks : tasks;
  verifications : verifications;
  keys : Rect.t;
}

let criteria_max_rows = 7
let take rows rect = Rect.split_v rect ~top_h:rows

let share ratio rect =
  match Layout.split_v rect [ Layout.Ratio ratio; Layout.Flex 1 ] with
  | [ above; below ] -> (above, below)
  | _ -> (rect, Rect.empty)

let subtitle (g : Wire_goals.goal) =
  match Wire_goals.review_text g with
  | Some text when not (String.equal (String.trim text) "") -> Some text
  | Some _ | None -> g.criterion_revision

let criteria_text ~lang (g : Wire_goals.goal) =
  let linked = Chat_tool_output.rewrite_masc_links_for_markdown in
  Printf.sprintf "**%s:** %s\n\n**%s:** %s"
    (Say.resolve lang (Say.make ~ko:"성공 조건" ~en:"Measure"))
    (linked g.measure)
    (Say.resolve lang (Say.make ~ko:"측정 절차" ~en:"Procedure"))
    (linked g.procedure)

let verifications_in area ~count work =
  let verifications_heading, rest = take 1 area in
  let notices, rest =
    take (Work_store.verification_notice_rows ~max_rows:(Int.min 3 rest.h) work) rest
  in
  let verification_rows, selected =
    take
      (if count = 0 || rest.h <= 3 then rest.h
       else Int.min (Int.max 2 count) (rest.h / 2))
      rest
  in
  let checklist, diff = share 0.50 selected in
  { verifications_heading; notices; verification_rows; checklist; diff }

let of_goal ~bp ~lang inner work (g : Wire_goals.goal) =
  let subtitle = subtitle g in
  let { Dive_frame.title; body; keys } =
    Dive_frame.make ~bp ~spaced:true
      ~title_rows:(if Option.is_some subtitle then 2 else 1)
      inner
  in
  let stepper, rest = take (Goal_detail_layout.stepper_rows g.phase) body in
  let criteria, rest =
    take (Int.min criteria_max_rows (Int.max 2 (rest.h / 3))) rest
  in
  let tasks_area, verifications_area = share 0.42 rest in
  let tasks_heading, task_rows = take 1 tasks_area in
  let count =
    List.length (Work_store.goal_linked_verifications ~goal_id:g.id work)
  in
  {
    title;
    subtitle;
    stepper;
    criteria;
    criteria_markdown = criteria_text ~lang g;
    tasks = { tasks_heading; task_rows };
    verifications = verifications_in verifications_area ~count work;
    keys;
  }

let criteria_max_scroll ~theme { criteria; criteria_markdown; _ } =
  Detail_text.markdown_max_scroll ~theme ~width:criteria.w ~height:criteria.h
    criteria_markdown
