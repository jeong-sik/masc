open Masc_tui_core
open Masc_tui_protocol

type keeper_banner_row = {
  tone : Theme.status_token;
  glyph : Glyph.t;
  text : string;
}

let standing ~name (m : Model.t) =
  match Fleet_state.find_keeper ~name m.Model.fleet with
  | Some keeper -> Fleet_roster.standing keeper
  (* Not in the roster yet: nothing says that it stopped or fails. *)
  | None -> Fleet_roster.Running

(* The diagnostics of a keeper the roster says is failing. The server sends
   [failing_since] and [turn_failure_streak] only while a Running keeper has
   a failure observation, which is when its health reads failing. The roster
   health decides as the banner's "최근 실패" does, so a reading left over
   from a keeper that is paused or healthy again names nothing. *)
let failing_keeper_diagnostics ~name (m : Model.t) =
  match standing ~name m with
  | Fleet_roster.Failing -> Fleet_roster.diagnostics_for ~keeper:name m.Model.fleet
  | Fleet_roster.Stopped | Fleet_roster.Running -> None

let keeper_failing_since ~name (m : Model.t) =
  Option.bind (failing_keeper_diagnostics ~name m)
    (fun (d : Wire_keeper_diagnostics.keeper_diagnostics) -> d.failing_since_unix)

(* The run of failed turns, read under the rule of [keeper_failing_since]. *)
let keeper_turn_failure_streak ~name (m : Model.t) =
  Option.bind (failing_keeper_diagnostics ~name m)
    (fun (d : Wire_keeper_diagnostics.keeper_diagnostics) -> d.turn_failure_streak)

(* What the parts of a row are written with. *)
type words = {
  lang : Say.lang;
  now_unix : float;
}

let say words ~ko ~en = Say.resolve words.lang (Say.make ~ko ~en)
let ago words ts = Format_val.format_ago ~now_unix:words.now_unix ts ~lang:words.lang
let due words ts = Format_val.format_due ~now_unix:words.now_unix ts ~lang:words.lang

let row ~tone ~glyph parts =
  match List.filter_map Fun.id parts with
  | [] -> None
  | parts -> Some { tone; glyph; text = String.concat " · " parts }

(* {1 What is wrong} *)

let streak_part words (streak : Wire_keeper_diagnostics.turn_failure_streak) =
  let turns =
    say words
      ~ko:(Printf.sprintf "연속 실패 %d회" streak.count)
      ~en:(Printf.sprintf "failed turns in a row: %d" streak.count)
  in
  match streak.since_unix with
  | Some _ -> turns
  (* A streak restored when the keeper was registered again: the times beside
     it are not how long it has been failing. *)
  | None -> turns ^ say words ~ko:" (시작 시각 모름)" ~en:" (start not known)"

let blocker_part words (d : Wire_keeper_diagnostics.keeper_diagnostics) =
  Option.map
    (fun summary ->
      let signature =
        match d.runtime_blocker_signature with
        | Some signature -> " [" ^ signature ^ "]"
        | None -> ""
      in
      say words ~ko:"차단: " ~en:"Blocker: " ^ summary ^ signature)
    d.runtime_blocker_summary

let last_failure_part words (d : Wire_keeper_diagnostics.keeper_diagnostics) =
  Option.map
    (fun cause ->
      let at =
        match d.last_failure_at_unix with
        | Some ts -> " (" ^ ago words ts ^ ")"
        | None -> ""
      in
      say words ~ko:"최근 실패: " ~en:"Last fault: " ^ cause ^ at)
    d.last_failure_cause

let walk_failures_part words = function
  | [] -> None
  | (first : Wire_keeper_diagnostics.lane_walk_failure) :: _ as failures ->
      Some
        (Printf.sprintf "%s %d (%s: %s)"
           (say words ~ko:"실행 실패" ~en:"Walk failures")
           (List.length failures) first.runtime_id first.summary)

(* How long and how many times come first: the row is cut at the pane's width,
   and the blocker after them can carry a whole provider error message. *)
let failing_parts words (d : Wire_keeper_diagnostics.keeper_diagnostics) =
  [
    Option.map (streak_part words) d.turn_failure_streak;
    Option.map
      (fun ts -> say words ~ko:"실패 시작 " ~en:"failing since " ^ ago words ts)
      d.failing_since_unix;
    blocker_part words d;
    last_failure_part words d;
    walk_failures_part words d.lane_failures;
  ]

let trouble_row words standing (d : Wire_keeper_diagnostics.keeper_diagnostics) =
  row ~tone:Theme.Status_critical ~glyph:Glyph.Live_failing
    (match standing with
    | Fleet_roster.Failing -> failing_parts words d
    | Fleet_roster.Running -> [ blocker_part words d ]
    (* The server names a refusal only for a keeper that is down. *)
    | Fleet_roster.Stopped ->
        [
          Option.map
            (fun reason -> say words ~ko:"시작 안 함: " ~en:"Not started: " ^ reason)
            d.boot_refusal;
        ])

(* {1 What it waits for} *)

let approvals_part words ~name (attention : Attention.t) =
  let of_keeper (entry : Attention.entry) =
    Option.equal String.equal entry.keeper (Some name)
  in
  match List.filter of_keeper attention.items with
  | [] -> None
  | first :: _ as entries ->
      Some
        (Printf.sprintf "%s %d (%s)"
           (say words ~ko:"운영자 승인 대기" ~en:"HITL pending")
           (List.length entries)
           (Masc_tui_term.Grapheme.truncate_to_width ~max_width:24 first.title))

(* Only a complete, current list can say that work was sent back. *)
let current_verifications (work : Work_store.t) =
  match work.verifications with
  | Observed.Value
      {
        freshness = Observed.Fresh;
        data = { requests; coverage = { backlog_issue = None; _ } };
        _;
      } ->
      requests
  | Observed.Value { freshness = Observed.Fresh | Observed.Stale; _ }
  | Observed.Loading _ | Observed.Absent | Observed.Unreported | Observed.Failed _ ->
      []

(* A rejected request counts for whoever has the Task now and for whoever
   submitted it, until the Task closes. *)
let was_sent_back ~name ~tasks (request : Wire_verification.verification_request) =
  Wire_verification.verification_outcome request = Verification_rejected
  &&
  let submitted = String.equal request.submitted_by name in
  let task =
    List.find_opt
      (fun (task : Wire_tasks.task) -> String.equal task.id request.task_id)
      tasks
  in
  match Option.map (fun (task : Wire_tasks.task) -> task.status) task with
  | Some (Wire_tasks.Done _ | Wire_tasks.Cancelled _) -> false
  | Some
      ( Wire_tasks.Claimed { assignee; _ }
      | Wire_tasks.InProgress { assignee; _ }
      | Wire_tasks.AwaitingVerification { assignee; _ } ) ->
      submitted || String.equal assignee name
  | Some Wire_tasks.Todo | None -> submitted

let awaits_verdict ~name (task : Wire_tasks.task) =
  match task.status with
  | Wire_tasks.AwaitingVerification { assignee; _ } -> String.equal assignee name
  | Wire_tasks.Todo | Wire_tasks.Claimed _ | Wire_tasks.InProgress _
  | Wire_tasks.Done _ | Wire_tasks.Cancelled _ ->
      false

let verifications_part words ~name (work : Work_store.t) =
  let tasks = Work_store.tasks work in
  let count matches items = List.length (List.filter matches items) in
  let rejected = count (was_sent_back ~name ~tasks) (current_verifications work) in
  let awaiting = count (awaits_verdict ~name) tasks in
  match (rejected, awaiting) with
  | 0, 0 -> None
  | rejected, 0 ->
      Some
        (say words
           ~ko:(Printf.sprintf "검증 반려 %d" rejected)
           ~en:(Printf.sprintf "%d verify rejected" rejected))
  | 0, awaiting ->
      Some
        (say words
           ~ko:(Printf.sprintf "검증 대기 %d" awaiting)
           ~en:(Printf.sprintf "%d awaiting verify" awaiting))
  | rejected, awaiting ->
      Some
        (say words
           ~ko:(Printf.sprintf "검증 반려 %d · 대기 %d" rejected awaiting)
           ~en:(Printf.sprintf "%d verify rejected · %d awaiting" rejected awaiting))

let path_rest_part words (rest : Wire_keeper_diagnostics.runtime_path_rest) =
  let until =
    match rest.release_at_unix with
    | Some ts -> " (" ^ due words ts ^ ")"
    | None -> ""
  in
  Printf.sprintf "%s %s%s" (say words ~ko:"경로 휴식:" ~en:"Path rest:") rest.runtime_id
    until

let queue_part words (inventory : Wire_keeper_waiting.keeper_waiting_inventory) =
  if inventory.row_count <= 0 then None
  else
    let first =
      match inventory.rows with
      | [] -> ""
      | first :: _ ->
          let at =
            match first.due_at with
            | Some ts -> " " ^ due words ts
            | None -> ""
          in
          Printf.sprintf " (%s: %s%s)" first.waiting_on first.what at
    in
    Some
      (Printf.sprintf "%s %d%s" (say words ~ko:"대기열" ~en:"Waiting")
         inventory.row_count first)

(* What the server says a person should do. Its values for "nothing" say
   nothing here. *)
let disposition_part (d : Wire_keeper_diagnostics.keeper_diagnostics) =
  match d.operator_disposition with
  | Some (Wire_keeper_diagnostics.Disp_actionable disposition) ->
      let reason =
        match d.operator_disposition_reason with
        | Some reason -> ": " ^ reason
        | None -> ""
      in
      Some (disposition ^ reason)
  | Some
      ( Wire_keeper_diagnostics.Disp_pass | Wire_keeper_diagnostics.Disp_skipped
      | Wire_keeper_diagnostics.Disp_user_cancelled )
  | None -> (
      match d.next_action with
      | Some (Wire_keeper_diagnostics.Action_other action) -> Some action
      | Some
          ( Wire_keeper_diagnostics.Action_none
          | Wire_keeper_diagnostics.Action_direct_message )
      | None ->
          None)

let waiting_row words standing diagnostics ~name (m : Model.t) =
  let path_rest =
    Option.bind (Fleet_state.find_keeper ~name m.Model.fleet) (fun keeper ->
        Fleet_roster.path_rest_for ~keeper m.Model.fleet)
  in
  let disposition =
    match standing with
    | Fleet_roster.Stopped -> None
    | Fleet_roster.Failing | Fleet_roster.Running ->
        Option.bind diagnostics disposition_part
  in
  row ~tone:Theme.Status_attention ~glyph:Glyph.Live_paused
    [
      approvals_part words ~name m.Model.attention;
      verifications_part words ~name m.Model.work;
      Option.map (path_rest_part words) path_rest;
      Option.bind
        (Runtime_tools_store.keeper_waiting_inventory_for ~keeper:name m.Model.runtime)
        (queue_part words);
      disposition;
    ]

let keeper_diagnostic_banner ~name (m : Model.t) =
  let words = { lang = m.Model.lang; now_unix = m.Model.freshness.Model.last_wall_unix } in
  let standing = standing ~name m in
  let diagnostics = Fleet_roster.diagnostics_for ~keeper:name m.Model.fleet in
  List.filter_map Fun.id
    [
      Option.bind diagnostics (trouble_row words standing);
      waiting_row words standing diagnostics ~name m;
    ]

type hero = No_hero | One_line | Full

let hero_of ~embedded ~tab ~has_keeper ~inner_h =
  if not has_keeper then No_hero
  else
    match tab with
    | Nav.Keeper_chat | Nav.Keeper_memory -> No_hero
    | Nav.Keeper_trace
    | Nav.Keeper_work_sandbox
    | Nav.Keeper_files
    | Nav.Keeper_config
    | Nav.Keeper_identity ->
        if embedded && inner_h >= 10 then One_line
        else if (not embedded) && inner_h >= 22 then Full
        else No_hero

let hero_rows = function No_hero -> 0 | One_line -> 1 | Full -> 5

let shown_banner ~name ~avail_h (m : Model.t) =
  if avail_h < 6 then [] else keeper_diagnostic_banner ~name m

type panes = {
  hero : hero;
  hero_rect : Rect.t;
  banner : keeper_banner_row list;
  banner_rect : Rect.t;
  content : Rect.t;
}

let panes ?name ~embedded ~tab ~has_keeper (m : Model.t) (inner : Rect.t) =
  let hero = hero_of ~embedded ~tab ~has_keeper ~inner_h:inner.h in
  let hero_rect, below = Rect.split_v inner ~top_h:(hero_rows hero) in
  let banner =
    match name with
    | None -> []
    | Some name -> shown_banner ~name ~avail_h:below.h m
  in
  let banner_rect, content = Rect.split_v below ~top_h:(List.length banner) in
  { hero; hero_rect; banner; banner_rect; content }
