open Masc_tui_core
open Masc_tui_protocol

type links = {
  goal : Wire_goals.goal option;
  tasks : Wire_tasks.task list;
  verifications : Wire_verification.verification_request list;
}

let links_of goal work =
  let of_goal linked =
    Option.fold goal ~none:[]
      ~some:(fun (goal : Wire_goals.goal) -> linked ~goal_id:goal.id work)
  in
  {
    goal;
    tasks = of_goal Work_store.goal_linked_tasks;
    verifications = of_goal Work_store.goal_linked_verifications;
  }

type tasks =
  | Linked of {
      rows : Rect.t;
      tasks : Wire_tasks.task list;
    }
  | None_linked of {
      notice : Rect.t;
      heading : Rect.t;
      rows : Rect.t;
      candidates : Wire_tasks.task list;
    }
  | Unsaid

type body =
  | No_goal of Rect.t
  | No_verifications of Rect.t
  | Links of {
      tasks : tasks;
      heading : Rect.t;
      rows : Rect.t;
      requests : Wire_verification.verification_request list;
    }

type t = {
  notices : Rect.t;
  body : body;
  backlog : Rect.t;
}

let backlog_height = 3
let backlog_min_height = 5
let take rows rect = Rect.split_v rect ~top_h:rows

let tasks_are_current (work : Work_store.t) =
  match work.planning with
  | Observed.Value { freshness = Observed.Fresh; _ } -> true
  | Observed.Value { freshness = Observed.Stale; _ }
  | Observed.Failed _ | Observed.Loading _ | Observed.Unreported | Observed.Absent ->
      false

(* The rows the verifications leave above them. Where both fit, these take up to
   half. With the focus they are what the keys act on, so one always shows. *)
let rows_for_tasks (rect : Rect.t) ~focused ~both_fit_from ~at_least requests =
  match requests with
  | [] -> rect.h
  | _ :: _ ->
      let taken =
        if rect.h >= both_fit_from then
          Int.min (List.length requests + 1) (Int.max at_least (rect.h / 2))
        else 0
      in
      let taken = if focused then Int.max 2 taken else taken in
      Int.max 0 (rect.h - taken)

let candidates ~count work =
  List.to_seq (Work_store.tasks work)
  |> Seq.filter (fun (task : Wire_tasks.task) ->
         match task.goal_link with
         | Wire_tasks.Unlinked -> Wire_tasks.is_active task.status
         | Wire_tasks.Linked _ -> false)
  |> Seq.take (Int.max 0 count)
  |> List.of_seq

let linked ~focused rect requests tasks =
  let room = rows_for_tasks rect ~focused ~both_fit_from:3 ~at_least:3 requests in
  let rows, rest = take (Int.min room (List.length tasks)) rect in
  (Linked { rows; tasks }, rest)

let none_linked ~focused rect requests work =
  let room = rows_for_tasks rect ~focused ~both_fit_from:4 ~at_least:2 requests in
  let notice, rest = take (Int.min 1 room) rect in
  (* Under the notice and a heading of their own. *)
  let candidates = candidates ~count:(room - 2) work in
  let heading, rest = take (Int.min 1 (List.length candidates)) rest in
  let rows, rest = take (List.length candidates) rest in
  (None_linked { notice; heading; rows; candidates }, rest)

let of_links ~bp ~focused inner (m : Model.t) { goal; tasks; verifications } =
  let content = Detail_text.ops_pad_content ~bp inner in
  let above, backlog =
    let unlinked, unattributed = Goal_detail_layout.link_warnings m in
    let shown =
      (unlinked > 0 || unattributed > 0) && content.h >= backlog_min_height
    in
    take (if shown then content.h - backlog_height else content.h) content
  in
  let requests =
    if focused || Option.is_none goal then Work_store.filtered_verifications m.work
    else verifications
  in
  let notices, rest =
    let max_rows =
      match requests with
      | [] -> above.h
      | _ :: _ -> Int.min above.h (Int.max 1 (above.h - 2))
    in
    take (Work_store.verification_notice_rows ~max_rows m.work) above
  in
  let above_verifications (tasks, (rest : Rect.t)) =
    let heading, rows =
      match requests with
      | _ :: _ when rest.h >= 2 -> take 1 rest
      | _ :: _ | [] -> (Rect.empty, Rect.empty)
    in
    Links { tasks; heading; rows; requests }
  in
  let body =
    match requests, goal, tasks with
    | [], _, _ when focused -> No_verifications rest
    | [], None, _ -> No_goal rest
    | _ :: _, None, _ -> above_verifications (Unsaid, rest)
    | _, Some _, _ :: _ -> above_verifications (linked ~focused rest requests tasks)
    | _, Some _, [] when tasks_are_current m.work ->
        above_verifications (none_linked ~focused rest requests m.work)
    | _, Some _, [] -> above_verifications (Unsaid, rest)
  in
  { notices; body; backlog }

let request_rows ~bp card (m : Model.t) =
  let links = links_of (Work_store.selected_goal m.work) m.work in
  match (of_links ~bp ~focused:true (Masc_tui_ui.Card.inner_rect card) m links).body with
  | Links { rows; _ } -> rows.h
  | No_goal _ | No_verifications _ -> 0
