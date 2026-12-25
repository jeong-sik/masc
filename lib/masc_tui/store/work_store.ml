open Masc_tui_core
open Masc_tui_keymap
open Masc_tui_protocol

module String_set = Set.Make (String)

type decision_kind =
  | Decision_ask_answered
  | Decision_tool_approved
  | Decision_tool_denied
  | Decision_gate_approved
  | Decision_gate_rejected
  | Decision_goal_confirmed
  | Decision_verification_approved
  | Decision_verification_rejected

type decision_audit_entry = {
  at_unix : float;
  kind : decision_kind;
  target_id : string;
  keeper : string option;
  summary : string;
}

type verification_read_failure = {
  failure : Observed.failure;
  coverage : Wire_verification.verification_coverage option;
}

type task_status_filter =
  | Status_all
  | Status_active
  | Status_awaiting_verification
  | Status_todo
  | Status_unlinked
  | Status_done

type goal_phase_filter =
  | Goal_filter_all
  | Goal_filter_active
  | Goal_filter_verifying
  | Goal_filter_held
  | Goal_filter_closed

type goal_sort_mode =
  | Goal_sort_default
  | Goal_sort_phase
  | Goal_sort_progress
  | Goal_sort_recent

type verification_dive_tab =
  | Verif_tab_evidence
  | Verif_tab_summary
  | Verif_tab_rocq

type inbox_subview =
  | Inbox_queue
  | Inbox_rules
  | Inbox_history

type receipt_book = {
  buyer : Wire_wardrobe.target;
  receipts : Wire_wardrobe.receipt list Observed.t;
  selected_receipt : int option;
  next_before_seq : int option;
}

type scene_frame = {
  edition : Wire_wardrobe.scene_edition;
  pixels : Masc_tui_term.Png_decode.rgba_image;
}

type scene_loading =
  | Checking
  | Rechecking of Agent_core_sha256.t
  | Drawing of Agent_core_sha256.t
  | Fetching_image of Wire_wardrobe.scene_edition

type scene_attempt =
  | Submitted of Agent_core_sha256.t
  | Competing of Agent_core_sha256.t
  | Refused of { revision : Agent_core_sha256.t; reason : Say.t }

type scene_phase =
  | Loading_scene of scene_loading
  | Empty_scene
  | Other_painter of Agent_core_sha256.t * Clock.Mono.t
  | Uncertain_scene
  | Retryable_scene
  | Scene_error of Say.t
  | Painted_scene

type scene_result = {
  phase : scene_phase;
  attempt : scene_attempt option;
  shown : scene_frame option;
  refresh_at : Clock.Mono.t option;
  rebased_after_eviction : bool;
}

type t = {
  active_tab : Nav.work_tab;
  inbox_subview : inbox_subview;
  planning : Wire_planning.planning_snapshot Observed.t;
  planning_goals : Wire_goals.goal list Observed.t;
  backlog_counts : Wire_planning.task_backlog_counts option;
  verifications : Wire_verification.verification_snapshot Observed.t;
  verification_failure : verification_read_failure option;
  harness_health : Wire_verification.harness_health Observed.t;
  harness_read : unit Observed.t;
  harness_selected_index : int option;
  harness_scroll_offset : int;
  verification_evidence :
    (string * Wire_verification.verification_evidence_bundle) Observed.t;
  verification_evidence_auth_denied : bool;
  verification_summary : Wire_verification.verification_summary Observed.t;
  verification_rocq : Wire_verification.verification_rocq Observed.t;
  verification_rocq_generation : int;
  verification_dive_tab : verification_dive_tab;
  schedules : (Wire_schedules.schedule_row list * string option) Observed.t;
  schedule_query : Wire_schedules.schedule_page_query;
  schedule_previous : string option list;
  schedule_page : Wire_schedules.schedule_page Observed.t;
  schedule_history_generation : int;
  schedule_history : (Wire_schedules.schedule_history_query * Wire_schedules.schedule_row * Wire_schedules.schedule_history Observed.t) option;
  asks : Wire_approvals.ask_row list Observed.t;
  tool_approvals : Wire_approvals.held_tool_approval list Observed.t;
  gate_pending : Wire_gate.gate_pending list Observed.t;
  gate_snapshot : Wire_gate.gate_snapshot Observed.t;
  tool_approval_modes : Wire_gate.tool_approval_modes_snapshot Observed.t;
  tool_approval_modes_absent : bool;
  late_approval_attempts : Wire_gate.late_approval_attempt list Observed.t;
  late_approval_absent : bool;
  late_approval_auth_denied : bool;
  recent_decisions_24h : decision_audit_entry list;
  wardrobe : (Wire_wardrobe.target * Wire_wardrobe.t Observed.t) option;
  receipt_book : receipt_book option;
  receipt_generation : int;
  wardrobe_generation : int;
  preview_item : Keeper_portrait_item.t option;
  portrait_style : Keeper_portrait_style.t option;
  scene_generation : int;
  memory_scene : (Wire_wardrobe.scene_request * scene_result) option;
  wardrobe_scene : Keeper_portrait_scene.t option;
  candle_ledger : Wire_candle.candle_ledger Observed.t;
  selected_index : int;
  scroll_offset : int;
  rule_selected_index : int;
  rule_scroll_offset : int;
  history_selected_index : int;
  history_scroll_offset : int;
  verif_selected_index : int;
  verif_scroll_offset : int;
  detail_scroll_offset : int;
  ledger_scroll_offset : int;
  goal_dive_task_index : int;
  goal_dive_task_scroll : int;
  goal_dive_verif_index : int;
  goal_dive_verif_scroll : int;
  task_dive_desc_scroll : int;
  task_dive_verif_scroll : int;
  pulse_goal_index : int;
  schedules_scroll_offset : int;
  filter_query : string;
  goal_phase_filter : goal_phase_filter;
  goal_sort_mode : goal_sort_mode;
  task_status_filter : task_status_filter;
  verification_view : [ `Pending | `All ];
  verification_generation : int;
  expanded_ids : String_set.t;
}

let max_recent_decisions = 100

let empty =
  {
    active_tab = Nav.Work_pipeline;
    inbox_subview = Inbox_queue;
    planning = Observed.unreported;
    planning_goals = Observed.unreported;
    backlog_counts = None;
    verifications = Observed.unreported;
    verification_failure = None;
    harness_health = Observed.unreported;
    harness_read = Observed.unreported;
    harness_selected_index = Some 0;
    harness_scroll_offset = 0;
    verification_evidence = Observed.unreported;
    verification_evidence_auth_denied = false;
    verification_summary = Observed.unreported;
    verification_rocq = Observed.unreported;
    verification_rocq_generation = 0;
    verification_dive_tab = Verif_tab_evidence;
    schedules = Observed.unreported;
    schedule_query = { active_only = true; keeper = None; cursor = None; generation = 0 };
    schedule_previous = [];
    schedule_page = Observed.unreported;
    schedule_history_generation = 0;
    schedule_history = None;
    asks = Observed.unreported;
    tool_approvals = Observed.unreported;
    gate_pending = Observed.unreported;
    gate_snapshot = Observed.unreported;
    tool_approval_modes = Observed.unreported;
    tool_approval_modes_absent = false;
    late_approval_attempts = Observed.unreported;
    late_approval_absent = false;
    late_approval_auth_denied = false;
    recent_decisions_24h = [];
    wardrobe = None;
    receipt_book = None;
    receipt_generation = 0;
    wardrobe_generation = 0;
    preview_item = None;
    portrait_style = None;
    scene_generation = 0; memory_scene = None;
    wardrobe_scene = None;
    candle_ledger = Observed.unreported;
    selected_index = 0;
    scroll_offset = 0;
    rule_selected_index = 0;
    rule_scroll_offset = 0;
    history_selected_index = 0;
    history_scroll_offset = 0;
    verif_selected_index = 0;
    verif_scroll_offset = 0;
    detail_scroll_offset = 0;
    ledger_scroll_offset = 0;
    goal_dive_task_index = 0;
    goal_dive_task_scroll = 0;
    goal_dive_verif_index = 0;
    goal_dive_verif_scroll = 0;
    task_dive_desc_scroll = 0;
    task_dive_verif_scroll = 0;
    pulse_goal_index = 0;
    schedules_scroll_offset = 0;
    filter_query = "";
    goal_phase_filter = Goal_filter_all;
    goal_sort_mode = Goal_sort_default;
    task_status_filter = Status_all;
    verification_view = `All;
    verification_generation = 0;
    expanded_ids = String_set.empty;
  }

let filtered_harness_verdicts t =
  match Observed.to_option t.harness_health with
  | None -> []
  | Some hh ->
      let q = String.trim t.filter_query in
      if String.equal q "" then hh.recent_verdicts
      else
        List.filter
          (fun (v : Wire_verification.harness_verdict_row) ->
            Text_util.contains_ci ~needle:q v.task_id
            || Text_util.contains_ci ~needle:q v.task_title
            || Text_util.contains_ci ~needle:q v.agent_name
            || Text_util.contains_ci ~needle:q (Wire_verification.harness_verdict_label v)
            || Text_util.contains_ci ~needle:q v.gate)
          hh.recent_verdicts

let selected_harness_verdict t =
  Option.bind t.harness_selected_index (fun index ->
      List.nth_opt (filtered_harness_verdicts t) index)

let preserve_harness_selection previous next =
  match previous.harness_selected_index, selected_harness_verdict previous with
  | Some previous_index, Some selected ->
      let harness_selected_index =
        List.find_index
          (fun (v : Wire_verification.harness_verdict_row) ->
            String.equal v.task_id selected.task_id
            && Float.equal v.timestamp selected.timestamp
            && Agent_core_sha256.equal v.notes_hash selected.notes_hash)
          (filtered_harness_verdicts next)
      in
      let harness_scroll_offset =
        match harness_selected_index with
        | Some index ->
            max 0 (previous.harness_scroll_offset + index - previous_index)
        | None -> 0
      in
      { next with harness_selected_index; harness_scroll_offset }
  | Some _, None | None, (Some _ | None) -> next

let set_tab active_tab t =
  {
    t with
    active_tab;
    selected_index = 0;
    scroll_offset = 0;
    rule_selected_index = 0;
    rule_scroll_offset = 0;
    history_selected_index = 0;
    history_scroll_offset = 0;
    verif_selected_index = 0;
    verif_scroll_offset = 0;
    detail_scroll_offset = 0;
    ledger_scroll_offset = 0;
    goal_dive_task_index = 0;
    goal_dive_task_scroll = 0;
    goal_dive_verif_index = 0;
    goal_dive_verif_scroll = 0;
    task_dive_desc_scroll = 0;
    task_dive_verif_scroll = 0;
    schedules_scroll_offset = 0;
    harness_selected_index = Some 0;
    harness_scroll_offset = 0;
  }

let cycle_tab dir t =
  let next_tab =
    match dir with
    | Keymap.Next -> Nav.next_work_tab t.active_tab
    | Keymap.Prev -> Nav.prev_work_tab t.active_tab
  in
  set_tab next_tab t

let apply_backlog_counts counts t =
  { t with backlog_counts = Some counts }

let apply_verifications
    ?(coverage = { Wire_verification.backlog_issue = None; awaiting_unresolved_total = None;
                   unreadable_total = None; truncated = false })
    ~observed_at requests t =
  { t with
    verifications =
      Observed.settle
        (Observed.answer ~observed_at { Wire_verification.requests; coverage })
        t.verifications;
    verification_failure = None;
  }

let fail_verifications ?coverage failure t =
  { t with
    verifications = Observed.settle (Observed.answer_failed failure) t.verifications;
    verification_failure = Some { failure; coverage };
  }

let invalidate_verifications t =
  { t with
    verifications = Observed.invalidate t.verifications;
    verification_generation = t.verification_generation + 1;
  }

let invalidate_gate t =
  { t with
    gate_pending = Observed.invalidate t.gate_pending;
    gate_snapshot = Observed.invalidate t.gate_snapshot;
  }

let invalidate_planning t =
  { t with
    planning = Observed.invalidate t.planning;
    planning_goals = Observed.invalidate t.planning_goals;
  }

(* The planner reads [harness_read] and the screen draws [harness_health], so
   both turn stale together. *)
let invalidate_harness t =
  { t with
    harness_health = Observed.invalidate t.harness_health;
    harness_read = Observed.invalidate t.harness_read;
  }

let apply_schedules ~observed_at schedules t =
  {
    t with
    schedules =
      Observed.settle (Observed.answer ~observed_at schedules) t.schedules;
  }

let apply_asks ~observed_at asks t =
  { t with asks = Observed.settle (Observed.answer ~observed_at asks) t.asks }

let apply_tool_approvals ~observed_at tool_approvals t =
  {
    t with
    tool_approvals =
      Observed.settle (Observed.answer ~observed_at tool_approvals) t.tool_approvals;
  }

let wardrobe_for target t =
  match t.wardrobe with
  | Some (held, obs) when held = target -> obs
  | Some _ | None -> Observed.unreported

let receipt_book_for target t =
  match t.receipt_book with
  | Some book when book.buyer = target -> Some book
  | None | Some _ -> None

let selected_receipt book =
  match Observed.to_option book.receipts with
  | None | Some [] -> None
  | Some (first :: _ as lines) ->
      match book.selected_receipt with
      | None -> Some first
      | Some seq -> List.find_opt (fun (r : Wire_wardrobe.receipt) -> r.seq = seq) lines

let older_receipt_cursor book =
  match book.receipts with
  | Observed.Value { reading = (Idle | Read_failed _); _ } ->
    (match selected_receipt book, book.next_before_seq with
     | Some row, Some seq when row.seq = seq -> Some seq
     | (Some _ | None), (Some _ | None) -> None)
  | Observed.Value { reading = Reading _; _ }
  | Loading _ | Absent | Unreported | Failed _ -> None

let settle_receipt_page ~observed_at ~before_seq (page : Wire_wardrobe.receipt_page) book =
  let previous = Option.value (Observed.to_option book.receipts) ~default:[] in
  let rows, next_before_seq, selected_receipt =
    match before_seq with
    | Some before ->
      let selected =
        match selected_receipt book, page.rows with
        | Some chosen, (row : Wire_wardrobe.receipt) :: _ when chosen.seq = before -> Some row.seq
        | _ -> book.selected_receipt
      in
      previous @ page.rows, page.next_before_seq, selected
    | None ->
      let older =
        match List.rev page.rows with
        | (last : Wire_wardrobe.receipt) :: _
          when Option.is_some page.next_before_seq && List.mem last previous ->
          List.filter (fun (row : Wire_wardrobe.receipt) -> row.seq < last.seq) previous
        | _ -> []
      in
      let next_before_seq = if older = [] then page.next_before_seq else book.next_before_seq in
      page.rows @ older, next_before_seq, book.selected_receipt
  in
  { book with
    receipts = Observed.settle (Observed.answer ~observed_at rows) book.receipts;
    selected_receipt;
    next_before_seq;
  }

let step_receipt direction book =
  match Observed.to_option book.receipts with
  | None | Some [] -> book
  | Some rows ->
      let current = match selected_receipt book with
        | None -> 0
        | Some chosen ->
            Option.value ~default:0 (List.find_index (fun (r : Wire_wardrobe.receipt) -> r.seq = chosen.seq) rows)
      in
      let delta = match direction with Keymap.Prev -> 1 | Keymap.Next -> -1 in
      let index = Text_util.clamp_index (List.length rows) (current + delta) in
      let chosen = List.nth rows index in
      { book with selected_receipt = Some chosen.seq }

let wardrobe_request target t =
  if Option.is_some (receipt_book_for target t) then None else
  match wardrobe_for target t, t.preview_item with
  | Observed.Value { data = Wire_wardrobe.Ready account; freshness = Observed.Fresh; _ }, Some item ->
      let entry = List.find_opt (fun (entry : Wire_wardrobe.entry) -> entry.item = item) account.catalog in
      Option.bind entry (fun entry ->
          let id = Keeper_portrait_item.id item in
          let slot = Keeper_portrait_item.slot item in
          let part = Keeper_portrait_item.slot_id slot in
          if List.mem item account.owned then
            if Keeper_portrait_item.in_slot account.equipment slot = Some item then None
            else Some (Say.make
              ~ko:(Printf.sprintf "%s 장신구를 %s 부위에 착용해 줘." id part)
              ~en:(Printf.sprintf "Please equip %s in the %s slot." id part))
          else match entry.price_milli with
          | Some price when price <= account.balance_milli ->
              Some (Say.make
                ~ko:(Printf.sprintf "%s 장신구를 최대 %d milli-Candle에 구매하고 %s 부위에 착용해 줘." id price part)
                ~en:(Printf.sprintf "Please buy %s for at most %d milli-Candle and equip it in the %s slot." id price part))
          | Some _ | None -> None)
  | _, None
  | (Observed.Loading _ | Absent | Unreported | Failed _), Some _
  | Observed.Value { freshness = Stale; _ }, Some _
  | Observed.Value { data = (Off _ | Disabled _); freshness = Fresh; _ }, Some _ -> None

let wardrobe_portrait_available target t =
  match Observed.to_option (wardrobe_for target t) with
  | Some (Wire_wardrobe.Ready _
         | Off (Keeper_portrait_equipment.Ready _)
         | Disabled (_, Keeper_portrait_equipment.Ready _)) -> true
  | None | Some (Off (Unavailable _) | Disabled (_, Unavailable _)) -> false

let cycle_wardrobe_style target t =
  if not (wardrobe_portrait_available target t) then t
  else
    let portrait_style = match t.portrait_style with
      | None -> Some Keeper_portrait_style.Classic
      | Some Classic -> Some Gothic
      | Some Gothic -> Some Gore
      | Some Gore -> None
    in
    { t with portrait_style; wardrobe_scene = None }

let cycle_wardrobe_scene target t =
  if not (wardrobe_portrait_available target t) then t
  else
    let wardrobe_scene = match t.wardrobe_scene with
      | None -> Some Keeper_portrait_scene.Chapel
      | Some Chapel -> Some Eclipse
      | Some Eclipse -> None
    in
    { t with wardrobe_scene }

let step_wardrobe_preview target direction t =
  match receipt_book_for target t with
  | Some book -> { t with receipt_book = Some (step_receipt direction book) }
  | None ->
  match wardrobe_for target t with
  | Observed.Value { data = Wire_wardrobe.Ready account; freshness = Observed.Fresh; _ } ->
      let choices = None :: List.map (fun (e : Wire_wardrobe.entry) -> Some e.item) account.catalog in
      let length = List.length choices in
      let index = List.find_index ((=) t.preview_item) choices |> Option.value ~default:0 in
      let delta = match direction with Keymap.Prev -> -1 | Keymap.Next -> 1 in
      { t with preview_item = List.nth choices ((index + delta + length) mod length); wardrobe_scene = None }
  | Observed.Value { data = (Wire_wardrobe.Off _ | Wire_wardrobe.Disabled _); _ }
  | Observed.Value { data = Wire_wardrobe.Ready _; freshness = Observed.Stale; _ }
  | Observed.Failed _ | Observed.Loading _
  | Observed.Absent | Observed.Unreported -> t

let apply_candle_ledger ~observed_at candle_ledger t =
  {
    t with
    candle_ledger =
      Observed.settle (Observed.answer ~observed_at candle_ledger) t.candle_ledger;
  }

let effective_task_counts t =
  match t.backlog_counts with
  | Some _ as c -> c
  | None -> (
      match Observed.to_option t.planning with
      | None -> None
      | Some p when p.tasks = [] -> None
      | Some p ->
          let todo = ref 0 in
          let claimed = ref 0 in
          let in_progress = ref 0 in
          let awaiting_verification = ref 0 in
          let done_total = ref 0 in
          let cancelled = ref 0 in
          List.iter
            (fun (task : Wire_tasks.task) ->
              match task.status with
              | Wire_tasks.Todo -> incr todo
              | Wire_tasks.Claimed _ -> incr claimed
              | Wire_tasks.InProgress _ -> incr in_progress
              | Wire_tasks.AwaitingVerification _ -> incr awaiting_verification
              | Wire_tasks.Done _ -> incr done_total
              | Wire_tasks.Cancelled _ -> incr cancelled)
            p.tasks;
          Some
            {
              Wire_planning.todo = !todo;
              claimed = !claimed;
              in_progress = !in_progress;
              awaiting_verification = !awaiting_verification;
              done_total = !done_total;
              cancelled = !cancelled;
            })

type verification_evidence_row =
  | Required_artifact of string
  | Submitted_reference of string
  | Submission_issue of Wire_verification.submission_gap
  | Projection_issue of string

let verification_evidence_rows (request : Wire_verification.verification_request) =
  let required = List.map (fun name -> Required_artifact name) request.required_artifacts in
  let submitted =
    match request.submitted_evidence with
    | Wire_verification.Submitted refs -> List.map (fun ref_ -> Submitted_reference ref_) refs
    | Submission_gap gap -> [ Submission_issue gap ]
  in
  required @ submitted @
    (Wire_verification.other_evidence_error request
     |> Option.map (fun error -> Projection_issue error) |> Option.to_list)

let submission_gap_text ~lang gap =
  let message =
    match gap with
    | Wire_verification.Submission_unavailable reason ->
        Say.make ~ko:("제출 증거 확인 불가: " ^ reason)
          ~en:("Submitted evidence unavailable: " ^ reason)
  in
  Say.resolve lang message

let verification_diff_text ~lang (v : Wire_verification.verification_request) =
  let say ~ko ~en = Say.resolve lang (Say.make ~ko ~en) in
  let expected_lines =
    let c =
      List.map
        (fun s ->
          say ~ko:("계약: " ^ s) ~en:("Contract: " ^ s))
        v.completion_contract
    in
    let a =
      List.map
        (fun s ->
          say ~ko:("필수 산출물: " ^ s) ~en:("Required: " ^ s))
        v.required_artifacts
    in
    c @ a
  in
  let observed_lines =
    let ev =
      match v.submitted_evidence with
      | Wire_verification.Submitted [] ->
          [ say ~ko:"제출된 증거: 없음" ~en:"Submitted evidence: none" ]
      | Submitted lines ->
          List.map (fun s -> say ~ko:("증거: " ^ s) ~en:("Evidence: " ^ s)) lines
      | Submission_gap gap -> [ submission_gap_text ~lang gap ]
    in
    let err =
      match Wire_verification.other_evidence_error v with
      | Some e ->
          [
            say ~ko:("증거 투영 오류: " ^ e)
              ~en:("Evidence gap: " ^ e);
          ]
      | None -> []
    in
    let critique =
      match v.review_observation with
      | Some obs when not (String.equal (String.trim obs.detail) "") ->
          [
            Printf.sprintf "%s (%s): %s"
              (say ~ko:"검증자 판정" ~en:"Verifier")
              obs.actor obs.detail;
          ]
      | Some _ | None -> []
    in
    ev @ err @ critique
  in
  (String.concat "\n" expected_lines, String.concat "\n" observed_lines)

type verification_counts = {
  passed : int;
  rejected : int;
  pending : int;
  without_verdict : int;
  superseded : int;
}

let no_verifications =
  { passed = 0; rejected = 0; pending = 0; without_verdict = 0; superseded = 0 }

let count_verification_outcomes requests =
  List.fold_left
    (fun counts request ->
      match Wire_verification.verification_outcome request with
      | Verification_passed -> { counts with passed = counts.passed + 1 }
      | Verification_rejected -> { counts with rejected = counts.rejected + 1 }
      | Verification_pending -> { counts with pending = counts.pending + 1 }
      | Verification_without_verdict ->
          { counts with without_verdict = counts.without_verdict + 1 }
      | Verification_superseded -> { counts with superseded = counts.superseded + 1 })
    no_verifications requests

let verification_pass_summary t =
  match Observed.to_option t.verifications with
  | None -> no_verifications
  | Some snapshot -> count_verification_outcomes snapshot.requests

type verification_summary_form = Decided_counts | Decided_and_stopped_counts

let verification_summary_forms counts =
  let decided = counts.passed + counts.rejected + counts.pending > 0 in
  let stopped = counts.without_verdict > 0 in
  match decided, stopped with
  | true, true -> [ Decided_and_stopped_counts; Decided_counts ]
  | true, false -> [ Decided_counts ]
  | false, true -> [ Decided_and_stopped_counts ]
  | false, false -> []

let record_decision ~at_unix ~kind ~target_id ~keeper ~summary t =
  let entry = { at_unix; kind; target_id; keeper; summary } in
  let recent_decisions_24h =
    List.take max_recent_decisions (entry :: t.recent_decisions_24h)
  in
  { t with recent_decisions_24h }

let goals_read t =
  match t.planning_goals with
  | Observed.Unreported ->
      Observed.map (fun (snapshot : Wire_planning.planning_snapshot) -> snapshot.goals)
        t.planning
  | (Observed.Value _ | Observed.Loading _ | Observed.Absent
    | Observed.Failed _) as read -> read

let goals t = Option.value (Observed.to_option (goals_read t)) ~default:[]

let tasks t =
  match Observed.to_option t.planning with Some p -> p.tasks | None -> []

let verifications_list t =
  match Observed.to_option t.verifications with
  | Some { requests; _ } -> requests
  | None -> []

let verification_read_allows_verdict t =
  match t.verifications with
  | Observed.Value
      { freshness = Observed.Fresh; data = { coverage = { backlog_issue = Some (Backlog_recovered _); _ }; _ }; _ } ->
      Error (Say.make ~ko:"복구본은 읽기 전용입니다" ~en:"Recovered verification rows are read-only")
  | Observed.Value { freshness = Observed.Fresh; data = { coverage = { backlog_issue = None; awaiting_unresolved_total; _ }; _ }; _ } ->
      (match t.verification_view, awaiting_unresolved_total with
      | `Pending, Some _ -> Ok ()
      | `All, _ | `Pending, None ->
          Error (Say.make ~ko:"대기열에서 현재 검증 요청을 확인한 뒤 판정하세요"
                   ~en:"Confirm the current request in the awaiting queue before submitting a verdict"))
  | Observed.Value
      { data = { coverage = { backlog_issue = Some (Backlog_unreadable _); _ }; _ }; _ }
  | Observed.Value { freshness = Observed.Stale; _ } | Observed.Loading _
  | Observed.Absent | Observed.Unreported | Observed.Failed _ ->
      Error (Say.make ~ko:"최신 검증 목록을 읽은 뒤 판정할 수 있습니다"
               ~en:"Read the current verification list before submitting a verdict")

let verification_read_notices t =
  let count amount ~ko ~en =
    match amount with
    | Some n when n > 0 -> Some (Say.make ~ko:(Printf.sprintf ko n) ~en:(Printf.sprintf en n))
    | Some _ | None -> None
  in
  let status, coverage, failure =
    match t.verification_failure with
    | Some { failure; coverage } ->
        let has_retained_rows = Observed.is_value t.verifications in
        (match Observed.refusal_notice failure with
         | Some notice ->
             let status =
               if has_retained_rows then
                 Say.concat ~sep:" · "
                   [ notice; Say.make ~ko:"마지막 기록 표시" ~en:"Showing last rows" ]
               else notice
             in
             Some status, coverage, None
         | None ->
             let status =
               if has_retained_rows then
                 Say.make ~ko:"검증 조회 실패 · 마지막 기록 표시" ~en:"Verification read failed · showing last rows"
               else Say.make ~ko:"검증 조회 실패" ~en:"Verification read failed"
             in
             Some status, coverage, Some (Say.literal failure.reason))
    | None ->
        (match t.verifications with
        | Observed.Loading _ ->
            Some (Say.make ~ko:"검증 목록을 불러오는 중" ~en:"Loading verifications"), None, None
        | Observed.Failed { reason; _ } ->
            Some (Say.make ~ko:"검증 조회 실패" ~en:"Verification read failed"), None, Some (Say.literal reason)
        | Observed.Absent | Observed.Unreported ->
            Some (Say.make ~ko:"검증 미관측" ~en:"Verifications unobserved"), None, None
        | Observed.Value { data; _ } as obs ->
            let status = if Observed.is_stale obs then
              Some (Say.make ~ko:"마지막 검증 조회" ~en:"Last verification read") else None in
            status, Some data.coverage, None)
  in
  let recovery, counts =
    match coverage with
    | None -> None, None
    | Some coverage ->
        let recovery =
          match coverage.backlog_issue with
          | Some (Wire_verification.Backlog_recovered _) ->
              Some (Say.make ~ko:"복구본 · 읽기 전용" ~en:"Recovered · read-only")
          | Some (Wire_verification.Backlog_unreadable _) | None -> None
        in
        let counts = List.filter_map Fun.id
          [ count coverage.awaiting_unresolved_total ~ko:"대기 누락 %d" ~en:"%d awaiting missing";
            count coverage.unreadable_total ~ko:"읽기 불가 %d" ~en:"%d unreadable";
            (if coverage.truncated then Some (Say.make ~ko:"일부 표시" ~en:"Partial page") else None);
          ]
        in
        recovery, (match counts with [] -> None | counts -> Some (Say.concat ~sep:" · " counts))
  in
  List.filter_map Fun.id [ status; recovery; counts; failure ]

let verification_notice_rows ~max_rows t =
  Int.min (Int.max 0 max_rows) (List.length (verification_read_notices t))

let schedules_list t =
  match Observed.to_option t.schedules with Some (rows, _) -> rows | None -> []

let asks_list t =
  match Observed.to_option t.asks with Some xs -> xs | None -> []

let open_asks t =
  List.filter
    (fun (a : Wire_approvals.ask_row) ->
      match a.resolution with
      | Wire_approvals.Ask_open -> true
      | Wire_approvals.Ask_answered _ | Wire_approvals.Ask_withdrawn _ -> false)
    (asks_list t)

let tool_approvals_list t =
  match Observed.to_option t.tool_approvals with Some xs -> xs | None -> []

let gate_pending_list t =
  match Observed.to_option t.gate_pending with Some xs -> xs | None -> []

let unlinked_task_count t =
  List.fold_left
    (fun acc (task : Wire_tasks.task) ->
      match task.goal_link with
      | Wire_tasks.Unlinked -> acc + 1
      | Wire_tasks.Linked _ -> acc)
    0 (tasks t)

let select_awaiting_confirmation_goals =
  List.filter
    (fun (g : Wire_goals.goal) ->
      match g.phase with
      | Wire_goals.Awaiting_confirmation -> true
      | Wire_goals.Executing
      | Wire_goals.Verifying
      | Wire_goals.Completed
      | Wire_goals.Dropped
      | Wire_goals.Paused _
      | Wire_goals.Blocked _ ->
          false)

let awaiting_confirmation_goals t = select_awaiting_confirmation_goals (goals t)

let default_viewport_rows = Store_scroll.default_viewport_rows
let adjust_scroll = Store_scroll.adjust_scroll

let task_is_active = function
  | Wire_tasks.Claimed _ | Wire_tasks.InProgress _
  | Wire_tasks.AwaitingVerification _ ->
      true
  | Wire_tasks.Todo | Wire_tasks.Done _ | Wire_tasks.Cancelled _ -> false

let task_is_done = function
  | Wire_tasks.Done _ -> true
  | Wire_tasks.Todo
  | Wire_tasks.Claimed _
  | Wire_tasks.InProgress _
  | Wire_tasks.AwaitingVerification _
  | Wire_tasks.Cancelled _ ->
      false

let task_is_awaiting_verification = function
  | Wire_tasks.AwaitingVerification _ -> true
  | Wire_tasks.Todo
  | Wire_tasks.Claimed _
  | Wire_tasks.InProgress _
  | Wire_tasks.Done _
  | Wire_tasks.Cancelled _ ->
      false

(* The instant a Task's state began. A Task sent back by a rejection is
   InProgress with the instant it was first started; while the rejection is
   unanswered the row carries it, and the Task counts from the rejection:
   that is when it came to wait on its producer again. Otherwise it is the
   instant the status carries. Todo carries none and reads as the creation,
   also after a release has put the Task back. *)
let task_state_since (tk : Wire_tasks.task) =
  match tk.unanswered_rejection with
  | Some { Wire_tasks.committed_at; delivery = _ } -> Some committed_at
  | None -> (
      match tk.status with
      | Wire_tasks.Todo -> tk.created_at
      | Wire_tasks.Claimed { claimed_at; assignee = _ } -> Some claimed_at
      | Wire_tasks.InProgress { started_at; assignee = _ } -> Some started_at
      | Wire_tasks.AwaitingVerification
          { submitted_at; assignee = _; started_at = _; verification_id = _ } ->
          Some submitted_at
      | Wire_tasks.Done { completed_at; assignee = _; notes = _ } ->
          Some completed_at
      | Wire_tasks.Cancelled { cancelled_at; cancelled_by = _; reason = _ } ->
          Some cancelled_at)

(* An instant at or before the epoch is no instant here: the age cell draws
   none for it ([Format_val.format_age_short]), and the order has to agree
   with the cell. *)
let task_state_since_unix tk =
  match task_state_since tk with
  | None -> None
  | Some raw -> (
      match Wire_common.parse_rfc3339_unix raw with
      | Ok since when since > 0.0 -> Some since
      | Ok _ | Error _ -> None)

(* Earliest instant first, so the Task longest in its state is the first row.
   A Task with no instant comes after those, in the place it had: how long it
   has been there is unknown, not short. [List.stable_sort] keeps two Tasks
   with the same instant in the order they had. *)
let longest_in_state_first tasks =
  let timed, untimed =
    List.partition_map
      (fun tk ->
        match task_state_since_unix tk with
        | Some since -> Either.Left (since, tk)
        | None -> Either.Right tk)
      tasks
  in
  List.map snd
    (List.stable_sort (fun (a, _) (b, _) -> Float.compare a b) timed)
  @ untimed

let goal_matches_phase filter (g : Wire_goals.goal) =
  match filter with
  | Goal_filter_all -> true
  | Goal_filter_active -> (
      match g.phase with
      | Wire_goals.Executing -> true
      | Wire_goals.Verifying
      | Wire_goals.Awaiting_confirmation
      | Wire_goals.Paused _
      | Wire_goals.Blocked _
      | Wire_goals.Completed
      | Wire_goals.Dropped ->
          false)
  | Goal_filter_verifying -> (
      match g.phase with
      | Wire_goals.Verifying | Wire_goals.Awaiting_confirmation -> true
      | Wire_goals.Executing
      | Wire_goals.Paused _
      | Wire_goals.Blocked _
      | Wire_goals.Completed
      | Wire_goals.Dropped ->
          false)
  | Goal_filter_held -> (
      match g.phase with
      | Wire_goals.Paused _ | Wire_goals.Blocked _ -> true
      | Wire_goals.Executing
      | Wire_goals.Verifying
      | Wire_goals.Awaiting_confirmation
      | Wire_goals.Completed
      | Wire_goals.Dropped ->
          false)
  | Goal_filter_closed -> (
      match g.phase with
      | Wire_goals.Completed | Wire_goals.Dropped -> true
      | Wire_goals.Executing
      | Wire_goals.Verifying
      | Wire_goals.Awaiting_confirmation
      | Wire_goals.Paused _
      | Wire_goals.Blocked _ ->
          false)

let goal_phase_rank = function
  | Wire_goals.Awaiting_confirmation -> 0
  | Wire_goals.Verifying -> 1
  | Wire_goals.Executing -> 2
  | Wire_goals.Blocked _ -> 3
  | Wire_goals.Paused _ -> 4
  | Wire_goals.Completed -> 5
  | Wire_goals.Dropped -> 6

let goal_linked_tasks ~goal_id t =
  List.filter
    (fun (tk : Wire_tasks.task) ->
      match tk.goal_link with
      | Wire_tasks.Linked gid -> String.equal gid goal_id
      | Wire_tasks.Unlinked -> false)
    (tasks t)

let goal_linked_verifications ~goal_id t =
  let linked_ids =
    List.map (fun (tk : Wire_tasks.task) -> tk.id) (goal_linked_tasks ~goal_id t)
  in
  List.filter
    (fun (v : Wire_verification.verification_request) ->
      List.exists (String.equal v.task_id) linked_ids)
    (verifications_list t)

let task_completion_counts (linked : Wire_tasks.task list) =
  match linked with
  | _ :: _ ->
      let done_count =
        List.fold_left
          (fun count (task : Wire_tasks.task) ->
            if task_is_done task.status then count + 1 else count)
          0 linked
      in
      Some (done_count, List.length linked)
  | [] -> None

let linked_task_completion t linked =
  match t.planning with
  | Observed.Value { freshness = Observed.Fresh; _ } -> task_completion_counts linked
  | Observed.Value { freshness = Observed.Stale; _ } | Observed.Failed _ | Observed.Loading _
  | Observed.Unreported | Observed.Absent -> None

let goal_recency_key (g : Wire_goals.goal) =
  match g.updated_at with
  | Some ts when not (String.equal (String.trim ts) "") -> ts
  | Some _ | None -> (
      match g.created_at with
      | Some ts when not (String.equal (String.trim ts) "") -> ts
      | Some _ | None -> "")

let filtered_goals t =
  let q = String.trim t.filter_query in
  let all_goals = goals t in
  let matched =
    if
      (match t.goal_phase_filter with
      | Goal_filter_all -> true
      | Goal_filter_active | Goal_filter_verifying | Goal_filter_held
      | Goal_filter_closed ->
          false)
      && String.equal q ""
    then all_goals
    else
      List.filter
        (fun (g : Wire_goals.goal) ->
          goal_matches_phase t.goal_phase_filter g
          && (String.equal q ""
             || Text_util.contains_ci ~needle:q g.title
             || Text_util.contains_ci ~needle:q g.id
             || Text_util.contains_ci ~needle:q g.measure))
        all_goals
  in
  match t.goal_sort_mode with
  | Goal_sort_default -> matched
  | Goal_sort_phase ->
      List.stable_sort
        (fun (a : Wire_goals.goal) (b : Wire_goals.goal) ->
          let c = Int.compare (goal_phase_rank a.phase) (goal_phase_rank b.phase) in
          if c <> 0 then c else Int.compare a.priority b.priority)
        matched
  | Goal_sort_progress ->
      let counts : (string, int ref * int ref) Hashtbl.t = Hashtbl.create 16 in
      List.iter
        (fun (tk : Wire_tasks.task) ->
          match tk.goal_link with
          | Wire_tasks.Unlinked -> ()
          | Wire_tasks.Linked gid ->
              let d = if task_is_done tk.status then 1 else 0 in
              (match Hashtbl.find_opt counts gid with
              | Some (done_r, tot_r) ->
                  done_r := !done_r + d;
                  incr tot_r
              | None -> Hashtbl.add counts gid (ref d, ref 1)))
        (tasks t);
      matched
      |> List.map (fun (goal : Wire_goals.goal) ->
             let score =
               match Hashtbl.find_opt counts goal.id with
               | Some (done_r, tot_r) when !tot_r > 0 ->
                   Some (Float.of_int !done_r /. Float.of_int !tot_r)
               | Some _ | None -> None
             in
             goal, score)
      |> List.stable_sort
           (fun ((a : Wire_goals.goal), score_a) ((b : Wire_goals.goal), score_b) ->
             let c = Option.compare Float.compare score_b score_a in
             if c <> 0 then c else Int.compare a.priority b.priority)
      |> List.map fst
  | Goal_sort_recent ->
      List.stable_sort
        (fun (a : Wire_goals.goal) (b : Wire_goals.goal) ->
          let c = String.compare (goal_recency_key b) (goal_recency_key a) in
          if c <> 0 then c else String.compare b.id a.id)
        matched

let task_matches_status filter (tk : Wire_tasks.task) =
  match filter with
  | Status_all -> true
  | Status_active -> task_is_active tk.status
  | Status_awaiting_verification -> task_is_awaiting_verification tk.status
  | Status_todo -> (
      match tk.status with
      | Wire_tasks.Todo -> true
      | Wire_tasks.Claimed _
      | Wire_tasks.InProgress _
      | Wire_tasks.AwaitingVerification _
      | Wire_tasks.Done _
      | Wire_tasks.Cancelled _ ->
          false)
  | Status_unlinked -> (
      match tk.goal_link with
      | Wire_tasks.Unlinked -> true
      | Wire_tasks.Linked _ -> false)
  | Status_done -> task_is_done tk.status

let task_filter t =
  let q = String.trim t.filter_query in
  match t.task_status_filter with
  | Status_all when String.equal q "" -> None
  | (Status_all | Status_active | Status_awaiting_verification | Status_todo
    | Status_unlinked | Status_done) as status ->
      Some (fun (task : Wire_tasks.task) ->
        task_matches_status status task
        && (String.equal q "" || Text_util.contains_ci ~needle:q task.title || Text_util.contains_ci ~needle:q task.id))

let matching_tasks t =
  match task_filter t with
  | None -> tasks t
  | Some matches -> List.filter matches (tasks t)

(* The two chips that list work in flight (someone holds it, or it waits for
   a verdict) read longest first, so the one most likely stuck is the first
   row. The others keep the backlog's order. *)
let tasks_ordered_by_time_in_state t =
  match t.task_status_filter with
  | Status_active | Status_awaiting_verification -> true
  | Status_all | Status_todo | Status_unlinked | Status_done -> false

let filtered_tasks t =
  let rows = matching_tasks t in
  if tasks_ordered_by_time_in_state t then longest_in_state_first rows else rows

let filtered_verifications t =
  let q = String.trim t.filter_query in
  let all = verifications_list t in
  if String.equal q "" then all
  else
    List.filter
      (fun (v : Wire_verification.verification_request) ->
        Text_util.contains_ci ~needle:q v.task_title
        || Text_util.contains_ci ~needle:q v.task_id
        || Text_util.contains_ci ~needle:q v.request_id
        || Text_util.contains_ci ~needle:q v.submitted_by)
      all

let schedule_rows t =
  match t.schedule_page with
  | Observed.Value { data; _ } -> data.rows
  | Observed.Unreported when t.schedule_query.active_only
                              && Option.is_none t.schedule_query.keeper
                              && Option.is_none t.schedule_query.cursor ->
      schedules_list t
  | Observed.Unreported | Observed.Absent | Observed.Loading _ | Observed.Failed _ -> []

let change_schedule_page (query : Wire_schedules.schedule_page_query) previous t =
  { t with
    schedule_query = { query with generation = t.schedule_query.generation + 1 };
    schedule_previous = previous;
    schedule_page = Observed.unreported;
    schedule_history = None;
    selected_index = 0;
    schedules_scroll_offset = 0;
    detail_scroll_offset = 0 }

let update_schedule_scope ~active_only ~keeper t =
  change_schedule_page { t.schedule_query with active_only; keeper; cursor = None } [] t

let step_schedule_page direction t =
  match direction with
  | `Next ->
      (match t.schedule_page with
      | Observed.Value { data = { next_cursor = Some cursor; _ }; freshness = Fresh; _ } ->
          Some (change_schedule_page { t.schedule_query with cursor = Some cursor }
                  (t.schedule_query.cursor :: t.schedule_previous) t)
      | Observed.Value { freshness = Stale; _ }
      | Observed.Value { data = { next_cursor = None; _ }; freshness = Fresh; _ }
      | Observed.Unreported | Observed.Absent | Observed.Loading _ | Observed.Failed _ -> None)
  | `Previous ->
      (match t.schedule_previous with
      | [] -> None
      | cursor :: rest -> Some (change_schedule_page { t.schedule_query with cursor } rest t))

let start_schedule_history ~read (row : Wire_schedules.schedule_row) t =
  let generation = t.schedule_history_generation + 1 in
  let query : Wire_schedules.schedule_history_query =
    { schedule_id = row.schedule_id; instance_id = row.schedule_instance_id; generation }
  in
  { t with
    schedule_history_generation = generation;
    schedule_history = Some (query, row, Observed.reserve (read query) Observed.unreported);
    detail_scroll_offset = 0 }

let schedule_history_for (row : Wire_schedules.schedule_row) t =
  match t.schedule_history with
  | Some (query, _, view)
    when String.equal row.schedule_id query.schedule_id
         && String.equal row.schedule_instance_id query.instance_id -> Some view
  | Some _ | None -> None

let invalidate_schedule_observations t =
  { t with
    schedule_page = Observed.invalidate t.schedule_page;
    schedule_history =
      Option.map (fun (query, row, view) -> query, row, Observed.invalidate view) t.schedule_history }

let filtered_schedules t =
  let q_low = String.lowercase_ascii (String.trim t.filter_query) in
  let all = schedule_rows t in
  if String.equal q_low "" then all
  else
    List.filter
      (fun (s : Wire_schedules.schedule_row) ->
        Text_util.contains_ci ~needle:q_low s.schedule_id
        || Text_util.contains_ci ~needle:q_low s.source
        || Text_util.contains_ci ~needle:q_low s.recurrence_summary
        || (match s.payload_keeper_name with
            | Some k -> Text_util.contains_ci ~needle:q_low k
            | None -> false)
        || (match s.payload_target with
            | Some tg -> Text_util.contains_ci ~needle:q_low tg
            | None -> false)
        ||
        match s.payload_summary with
        | Some sm -> Text_util.contains_ci ~needle:q_low sm
        | None -> false)
      all

let filtered_candle_balances t =
  let all =
    match Observed.to_option t.candle_ledger with
    | Some l -> l.balances
    | None -> []
  in
  let q = String.trim t.filter_query in
  if String.equal q "" then all
  else
    List.filter
      (fun (b : Wire_candle.candle_balance_row) ->
        Text_util.contains_ci ~needle:q b.keeper
        || List.exists (fun item -> Text_util.contains_ci ~needle:q item) b.owned_items)
      all

let pulse_active_goals t =
  goals t
  |> List.filter (fun (g : Wire_goals.goal) ->
         match g.phase with
         | Wire_goals.Awaiting_confirmation
         | Wire_goals.Verifying
         | Wire_goals.Executing ->
             true
         | Wire_goals.Completed
         | Wire_goals.Dropped
         | Wire_goals.Paused _
         | Wire_goals.Blocked _ ->
             false)
  |> List.sort (fun (a : Wire_goals.goal) (b : Wire_goals.goal) ->
         let rank = function
           | Wire_goals.Awaiting_confirmation -> 0
           | Wire_goals.Verifying -> 1
           | Wire_goals.Executing -> 2
           | Wire_goals.Blocked _ -> 3
           | Wire_goals.Paused _ -> 4
           | Wire_goals.Completed -> 5
           | Wire_goals.Dropped -> 6
         in
         let c = Int.compare (rank a.phase) (rank b.phase) in
         if c <> 0 then c else Int.compare a.priority b.priority)

let selected_pulse_goal t =
  let gs = pulse_active_goals t in
  List.nth_opt gs (Text_util.clamp_index (List.length gs) t.pulse_goal_index)

let move_pulse_goal ?viewport_rows:_ ~delta t =
  let len = List.length (pulse_active_goals t) in
  let pulse_goal_index = Text_util.clamp_index len (t.pulse_goal_index + delta) in
  { t with pulse_goal_index }

let selected_goal t =
  let gs = filtered_goals t in
  if t.selected_index < 0 then None else List.nth_opt gs t.selected_index

let preserve_pipeline_selection previous next =
  if not (Nav.equal_work_tab previous.active_tab Nav.Work_pipeline) then next
  else
    match selected_goal previous with
    | None -> next
    | Some goal ->
        let index =
          List.find_index
            (fun (candidate : Wire_goals.goal) -> String.equal candidate.id goal.id)
            (filtered_goals next)
        in
        match index with
        | Some selected_index -> { next with selected_index }
        | None -> { next with selected_index = -1; detail_scroll_offset = 0 }

let selected_task t =
  if t.selected_index < 0 then None
  else if tasks_ordered_by_time_in_state t then
    (* The row under the cursor is a row of [filtered_tasks], in its order. *)
    List.nth_opt (filtered_tasks t) t.selected_index
  else match task_filter t with
    | None -> List.nth_opt (tasks t) t.selected_index
    | Some matches ->
        let rec nth index = function
          | [] -> None
          | task :: rest when matches task ->
              if index = 0 then Some task else nth (index - 1) rest
          | _ :: rest -> nth index rest
        in
        nth t.selected_index (tasks t)

(* A Tasks reply can move rows: a Task that changes state takes a new place
   under the two chips ordered by time in state, and under every chip a row
   added or removed above the cursor shifts the rest. The cursor is an index,
   and an action is sent for the Task at it, so on the Tasks tab the cursor
   follows the Task it was on. A Task that is no longer listed leaves the index
   where it was. Two rows can carry one id; a cursor already on a row with the
   Task's id stays there. *)
let preserve_task_selection previous next =
  if not (Nav.equal_work_tab previous.active_tab Nav.Work_tasks) then next
  else
    match selected_task previous with
    | None -> next
    | Some task -> (
        let same (candidate : Wire_tasks.task) = String.equal candidate.id task.id in
        match selected_task next with
        | Some at_cursor when same at_cursor -> next
        | Some _ | None -> (
            match List.find_index same (filtered_tasks next) with
            | None -> next
            | Some selected_index ->
                let scroll_offset =
                  adjust_scroll ~scroll:next.scroll_offset selected_index
                in
                { next with selected_index; scroll_offset }))

let apply_planning_goals ~observed_at goals t =
  preserve_pipeline_selection t
    {
      t with
      planning_goals =
        Observed.settle (Observed.answer ~observed_at goals) t.planning_goals;
    }

let start_planning_tasks ~read t = { t with planning = Observed.reserve read t.planning }

(* Goals came back, and the executor now asks for tasks with a timeout of its
   own. A tasks read already out is the same read: it keeps when it began, and
   whether a notice invalidated it, and waits until the deadline of the call
   that is out now. *)
let await_planning_tasks ~(read : Observed.read) t =
  let began =
    match t.planning with
    | Observed.Loading began
    | Observed.Value { reading = Observed.Reading began; data = _; observed_at = _; freshness = _ } ->
        began.since_ns
    | Observed.Value
        { reading = Observed.Idle | Observed.Read_failed _; data = _; observed_at = _; freshness = _ }
    | Observed.Unreported | Observed.Absent | Observed.Failed _ ->
        read.since_ns
  in
  let next = Observed.read ~epoch:read.epoch ~since_ns:began ~deadline_ns:read.deadline_ns in
  { t with planning = Observed.extend next t.planning }

let apply_planning_tasks ~observed_at planning t =
  {
    t with
    planning = Observed.settle (Observed.answer ~observed_at planning) t.planning;
  }
  |> preserve_pipeline_selection t
  |> preserve_task_selection t

let apply_planning ~observed_at (planning : Wire_planning.planning_snapshot) t =
  { t with
    planning_goals =
      Observed.settle (Observed.answer ~observed_at planning.goals) t.planning_goals;
    planning = Observed.settle (Observed.answer ~observed_at planning) t.planning }
  |> preserve_pipeline_selection t
  |> preserve_task_selection t

let selected_verification t =
  let vs = filtered_verifications t in
  if t.verif_selected_index < 0 then None
  else List.nth_opt vs (Text_util.clamp_index (List.length vs) t.verif_selected_index)

let selected_schedule t =
  let ss = filtered_schedules t in
  if t.selected_index < 0 then None else List.nth_opt ss t.selected_index

let schedule_detail_row ~history t =
  match history, t.schedule_history with
  | true, Some (_, row, _) -> Some row
  | (true, None | false, _) -> selected_schedule t

let selected_open_ask t =
  let xs = open_asks t in
  if t.selected_index < 0 then None else List.nth_opt xs t.selected_index

let reset_detail_scroll t = { t with detail_scroll_offset = 0 }

let move_selection ?(pane_index = 0) ?(has_linked_card = true) ?viewport_rows
    ?max_detail_scroll ~delta t =
  match t.active_tab with
  | Nav.Work_pipeline -> (
      match pane_index with
      | 1 when has_linked_card ->
          let len = List.length (filtered_verifications t) in
          let verif_selected_index =
            Text_util.clamp_index len (t.verif_selected_index + delta)
          in
          let verif_scroll_offset =
            adjust_scroll ?viewport_rows ~scroll:t.verif_scroll_offset
              verif_selected_index
          in
          { t with verif_selected_index; verif_scroll_offset }
      | 1 | 2 ->
          let max_scroll =
            match max_detail_scroll with
            | Some ms -> max 0 ms
            | None -> (
                match selected_goal t with
                | Some g ->
                    let vis =
                      max 1
                        (Option.value viewport_rows
                           ~default:default_viewport_rows)
                    in
                    let raw_lines =
                      List.length
                        (String.split_on_char '\n' (g.measure ^ "\n\n" ^ g.procedure))
                      + 6
                    in
                    max 0 (raw_lines - vis)
                | None -> 0)
          in
          let detail_scroll_offset =
            Store_scroll.clamp_scroll ~max_scroll
              (t.detail_scroll_offset + delta)
          in
          { t with detail_scroll_offset }
      | _ ->
          let len = List.length (filtered_goals t) in
          (* A Goal selection cleared by a refresh (selected_index = -1) stays
             cleared under a zero move such as a pane clamp; only an explicit
             move may select a row again. *)
          if len = 0 || (t.selected_index < 0 && delta = 0) then t
          else
            let selected_index = Text_util.clamp_index len (t.selected_index + delta) in
            let scroll_offset =
              adjust_scroll ?viewport_rows ~scroll:t.scroll_offset selected_index
            in
            let changed = not (Int.equal selected_index t.selected_index) in
            let detail_scroll_offset =
              if changed then 0 else t.detail_scroll_offset
            in
            let base = { t with selected_index; scroll_offset; detail_scroll_offset } in
            if changed then
              {
                base with
                goal_dive_task_index = 0;
                goal_dive_task_scroll = 0;
                goal_dive_verif_index = 0;
                goal_dive_verif_scroll = 0;
              }
            else base)
  | Nav.Work_tasks ->
      if pane_index = 1 then
        let max_scroll =
          match max_detail_scroll with Some ms -> max 0 ms | None -> 0
        in
        let detail_scroll_offset =
          Store_scroll.clamp_scroll ~max_scroll (t.detail_scroll_offset + delta)
        in
        { t with detail_scroll_offset }
      else
        let len = List.length (matching_tasks t) in
        let selected_index = Text_util.clamp_index len (t.selected_index + delta) in
        let scroll_offset =
          adjust_scroll ?viewport_rows ~scroll:t.scroll_offset selected_index
        in
        let changed = not (Int.equal selected_index t.selected_index) in
        let detail_scroll_offset =
          if changed then 0 else t.detail_scroll_offset
        in
        let base = { t with selected_index; scroll_offset; detail_scroll_offset } in
        if changed then
          { base with task_dive_desc_scroll = 0; task_dive_verif_scroll = 0 }
        else base
  | Nav.Work_schedules ->
      if pane_index = 1 then
        let max_scroll =
          match max_detail_scroll with Some ms -> max 0 ms | None -> 0
        in
        let detail_scroll_offset =
          Store_scroll.clamp_scroll ~max_scroll (t.detail_scroll_offset + delta)
        in
        { t with detail_scroll_offset }
      else
        let len = List.length (filtered_schedules t) in
        let selected_index = Text_util.clamp_index len (t.selected_index + delta) in
        let schedules_scroll_offset =
          adjust_scroll ?viewport_rows ~scroll:t.schedules_scroll_offset
            selected_index
        in
        let detail_scroll_offset =
          if Int.equal selected_index t.selected_index then
            t.detail_scroll_offset
          else 0
        in
        { t with selected_index; schedules_scroll_offset; detail_scroll_offset }
  | Nav.Work_inbox -> (
      if pane_index = 1 then
        let max_scroll =
          match max_detail_scroll with Some ms -> max 0 ms | None -> 0
        in
        let detail_scroll_offset =
          Store_scroll.clamp_scroll ~max_scroll
            (t.detail_scroll_offset + delta)
        in
        { t with detail_scroll_offset }
      else
        match t.inbox_subview with
        | Inbox_queue ->
            let len =
              List.length (open_asks t)
              + List.length (tool_approvals_list t)
              + List.length (gate_pending_list t)
            in
            let selected_index = Text_util.clamp_index len (t.selected_index + delta) in
            let scroll_offset =
              adjust_scroll ?viewport_rows ~scroll:t.scroll_offset
                selected_index
            in
            let detail_scroll_offset =
              if Int.equal selected_index t.selected_index then
                t.detail_scroll_offset
              else 0
            in
            { t with selected_index; scroll_offset; detail_scroll_offset }
        | Inbox_rules ->
            let rules =
              match Observed.to_option t.gate_snapshot with
              | None -> []
              | Some snap ->
                  let q = String.trim t.filter_query in
                  if String.equal q "" then snap.rules
                  else
                    List.filter
                      (fun (r : Wire_gate.gate_rule) ->
                        Text_util.contains_ci ~needle:q r.id
                        || Text_util.contains_ci ~needle:q r.keeper_name
                        || Text_util.contains_ci ~needle:q r.tool_name
                        || Text_util.contains_ci ~needle:q r.request_fingerprint)
                      snap.rules
            in
            let len = List.length rules in
            let rule_selected_index =
              Text_util.clamp_index len (t.rule_selected_index + delta)
            in
            let rule_scroll_offset =
              adjust_scroll ?viewport_rows ~scroll:t.rule_scroll_offset
                rule_selected_index
            in
            {
              t with
              rule_selected_index;
              rule_scroll_offset;
              detail_scroll_offset = 0;
            }
        | Inbox_history ->
            let rows =
              match Observed.to_option t.gate_snapshot with
              | None -> []
              | Some snap ->
                  let q = String.trim t.filter_query in
                  if String.equal q "" then snap.recent_resolved
                  else
                    List.filter
                      (fun (r : Wire_gate.gate_resolved_row) ->
                        Text_util.contains_ci ~needle:q r.id
                        || Text_util.contains_ci ~needle:q r.keeper
                        || Text_util.contains_ci ~needle:q r.tool
                        || Text_util.contains_ci ~needle:q r.decision)
                      snap.recent_resolved
            in
            let len = List.length rows in
            let history_selected_index =
              Text_util.clamp_index len (t.history_selected_index + delta)
            in
            let history_scroll_offset =
              adjust_scroll ?viewport_rows ~scroll:t.history_scroll_offset
                history_selected_index
            in
            {
              t with
              history_selected_index;
              history_scroll_offset;
              detail_scroll_offset = 0;
            })
  | Nav.Work_candle_scorecard ->
      if pane_index = 1 then
        let max_scroll =
          match max_detail_scroll with Some ms -> max 0 ms | None -> 0
        in
        let ledger_scroll_offset =
          Store_scroll.clamp_scroll ~max_scroll (t.ledger_scroll_offset + delta)
        in
        { t with ledger_scroll_offset }
      else
        let len = List.length (filtered_candle_balances t) in
        let selected_index = Text_util.clamp_index len (t.selected_index + delta) in
        let scroll_offset =
          adjust_scroll ?viewport_rows ~scroll:t.scroll_offset selected_index
        in
        { t with selected_index; scroll_offset }
  | Nav.Work_harness ->
      if pane_index = 1 then
        let max_scroll =
          match max_detail_scroll with Some ms -> max 0 ms | None -> 0
        in
        let detail_scroll_offset =
          Store_scroll.clamp_scroll ~max_scroll
            (t.detail_scroll_offset + delta)
        in
        { t with detail_scroll_offset }
      else
        let len = List.length (filtered_harness_verdicts t) in
        (* An empty selection stays empty until an explicit move: [delta = 0]
           (pane clamps on jumps, returns and focus changes) keeps [None]. *)
        let next_index =
          match t.harness_selected_index with
          | Some index -> Some (Text_util.clamp_index len (index + delta))
          | None ->
              if delta < 0 then Some (len - 1)
              else if delta > 0 then Some 0
              else None
        in
        match next_index with
        | Some index when len > 0 ->
          let harness_scroll_offset =
            adjust_scroll ?viewport_rows ~scroll:t.harness_scroll_offset index
          in
          let detail_scroll_offset =
            if Option.equal Int.equal (Some index) t.harness_selected_index then
              t.detail_scroll_offset
            else 0
          in
          {
            t with
            harness_selected_index = Some index;
            harness_scroll_offset;
            detail_scroll_offset;
          }
        | Some _ | None -> t

let first_row_if_selected t = if t.selected_index < 0 then t.selected_index else 0

let set_filter filter_query t =
  preserve_harness_selection t
    {
      t with
      filter_query;
      selected_index = first_row_if_selected t;
      scroll_offset = 0;
      rule_selected_index = 0;
      rule_scroll_offset = 0;
      history_selected_index = 0;
      history_scroll_offset = 0;
      verif_selected_index = 0;
      verif_scroll_offset = 0;
      detail_scroll_offset = 0;
      ledger_scroll_offset = 0;
      schedules_scroll_offset = 0;
    }

let equal_task_status_filter a b =
  match a, b with
  | Status_all, Status_all
  | Status_active, Status_active
  | Status_awaiting_verification, Status_awaiting_verification
  | Status_todo, Status_todo
  | Status_unlinked, Status_unlinked
  | Status_done, Status_done ->
      true
  | ( ( Status_all
      | Status_active
      | Status_awaiting_verification
      | Status_todo
      | Status_unlinked
      | Status_done ),
      _ ) ->
      false

let all_task_status_filters =
  [
    Status_all;
    Status_active;
    Status_awaiting_verification;
    Status_todo;
    Status_unlinked;
    Status_done;
  ]

let set_task_status_filter task_status_filter t =
  {
    t with
    task_status_filter;
    selected_index = 0;
    scroll_offset = 0;
    detail_scroll_offset = 0;
    ledger_scroll_offset = 0;
    schedules_scroll_offset = 0;
  }

let cycle_task_status_filter t =
  let next =
    match t.task_status_filter with
    | Status_all -> Status_active
    | Status_active -> Status_awaiting_verification
    | Status_awaiting_verification -> Status_todo
    | Status_todo -> Status_unlinked
    | Status_unlinked -> Status_done
    | Status_done -> Status_all
  in
  set_task_status_filter next t

let equal_goal_phase_filter a b =
  match a, b with
  | Goal_filter_all, Goal_filter_all
  | Goal_filter_active, Goal_filter_active
  | Goal_filter_verifying, Goal_filter_verifying
  | Goal_filter_held, Goal_filter_held
  | Goal_filter_closed, Goal_filter_closed ->
      true
  | ( ( Goal_filter_all
      | Goal_filter_active
      | Goal_filter_verifying
      | Goal_filter_held
      | Goal_filter_closed ),
      _ ) ->
      false

let set_goal_phase_filter goal_phase_filter t =
  {
    t with
    goal_phase_filter;
    selected_index = first_row_if_selected t;
    scroll_offset = 0;
    detail_scroll_offset = 0;
  }

let cycle_goal_phase_filter t =
  let next =
    match t.goal_phase_filter with
    | Goal_filter_all -> Goal_filter_active
    | Goal_filter_active -> Goal_filter_verifying
    | Goal_filter_verifying -> Goal_filter_held
    | Goal_filter_held -> Goal_filter_closed
    | Goal_filter_closed -> Goal_filter_all
  in
  set_goal_phase_filter next t

let equal_goal_sort_mode a b =
  match a, b with
  | Goal_sort_default, Goal_sort_default
  | Goal_sort_phase, Goal_sort_phase
  | Goal_sort_progress, Goal_sort_progress
  | Goal_sort_recent, Goal_sort_recent ->
      true
  | (Goal_sort_default | Goal_sort_phase | Goal_sort_progress | Goal_sort_recent), _ ->
      false

let set_goal_sort_mode goal_sort_mode t =
  { t with goal_sort_mode; selected_index = first_row_if_selected t;
    scroll_offset = 0; detail_scroll_offset = 0 }

let cycle_goal_sort_mode t =
  let next =
    match t.goal_sort_mode with
    | Goal_sort_default -> Goal_sort_phase
    | Goal_sort_phase -> Goal_sort_progress
    | Goal_sort_progress -> Goal_sort_recent
    | Goal_sort_recent -> Goal_sort_default
  in
  set_goal_sort_mode next t

let selected_goal_dive_task ~goal_id t =
  let xs = goal_linked_tasks ~goal_id t in
  List.nth_opt xs (Text_util.clamp_index (List.length xs) t.goal_dive_task_index)

let selected_goal_dive_verification ~goal_id t =
  let xs = goal_linked_verifications ~goal_id t in
  List.nth_opt xs (Text_util.clamp_index (List.length xs) t.goal_dive_verif_index)

let reset_goal_dive_state t =
  {
    t with
    goal_dive_task_index = 0;
    goal_dive_task_scroll = 0;
    goal_dive_verif_index = 0;
    goal_dive_verif_scroll = 0;
  }

let select_goal_by_id ~goal_id t =
  let base0 = set_tab Nav.Work_pipeline t in
  let find_idx gs =
    let rec loop i = function
      | [] -> None
      | (g : Wire_goals.goal) :: rest ->
          if String.equal g.id goal_id then Some i else loop (i + 1) rest
    in
    loop 0 gs
  in
  (* Filters are cleared only as far as needed to list the goal; a goal no
     view lists leaves the store untouched. *)
  let cleared = { base0 with filter_query = "" } in
  let candidates =
    [ base0; cleared; { cleared with goal_phase_filter = Goal_filter_all } ]
  in
  match
    List.find_map
      (fun b -> Option.map (fun idx -> (b, idx)) (find_idx (filtered_goals b)))
      candidates
  with
  | None -> Error `Not_listed
  | Some (base1, selected_index) ->
      let scroll_offset = adjust_scroll ~scroll:0 selected_index in
      Ok
        ({ base1 with selected_index; scroll_offset; detail_scroll_offset = 0 }
        |> reset_goal_dive_state)

let select_task_by_id ~task_id t =
  let base0 = set_tab Nav.Work_tasks t in
  let find_idx ts =
    let rec loop i = function
      | [] -> None
      | (tk : Wire_tasks.task) :: rest ->
          if String.equal tk.id task_id then Some i else loop (i + 1) rest
    in
    loop 0 ts
  in
  let cleared = { base0 with filter_query = "" } in
  let candidates =
    [ base0; cleared; { cleared with task_status_filter = Status_all } ]
  in
  match
    List.find_map
      (fun b -> Option.map (fun idx -> (b, idx)) (find_idx (filtered_tasks b)))
      candidates
  with
  | None -> Error `Not_listed
  | Some (base1, selected_index) ->
      let scroll_offset = adjust_scroll ~scroll:0 selected_index in
      Ok
        {
          base1 with
          selected_index;
          scroll_offset;
          detail_scroll_offset = 0;
          task_dive_desc_scroll = 0;
          task_dive_verif_scroll = 0;
        }

let move_goal_dive_task ~goal_id ?viewport_rows ~delta t =
  let len = List.length (goal_linked_tasks ~goal_id t) in
  if len <= 0 then
    { t with goal_dive_task_index = 0; goal_dive_task_scroll = 0 }
  else
    let goal_dive_task_index = Text_util.clamp_index len (t.goal_dive_task_index + delta) in
    let goal_dive_task_scroll =
      adjust_scroll ?viewport_rows ~scroll:t.goal_dive_task_scroll
        goal_dive_task_index
    in
    { t with goal_dive_task_index; goal_dive_task_scroll }

let move_goal_dive_verif ~goal_id ?viewport_rows ~delta t =
  let len = List.length (goal_linked_verifications ~goal_id t) in
  if len <= 0 then
    { t with goal_dive_verif_index = 0; goal_dive_verif_scroll = 0 }
  else
    let goal_dive_verif_index = Text_util.clamp_index len (t.goal_dive_verif_index + delta) in
    let goal_dive_verif_scroll =
      adjust_scroll ?viewport_rows ~scroll:t.goal_dive_verif_scroll
        goal_dive_verif_index
    in
    { t with goal_dive_verif_index; goal_dive_verif_scroll }

let verification_for_task ~(task : Wire_tasks.task) t =
  List.find_opt
    (fun (v : Wire_verification.verification_request) ->
      String.equal v.task_id task.id
      && match task.status with
         | AwaitingVerification { verification_id; _ } ->
             String.equal v.request_id verification_id
         | Todo | Claimed _ | InProgress _ | Done _ | Cancelled _ -> true)
    (verifications_list t)

let reset_task_dive_scroll t =
  { t with task_dive_desc_scroll = 0; task_dive_verif_scroll = 0 }

let scroll_task_dive_desc ~max_scroll ~delta t =
  let task_dive_desc_scroll =
    Store_scroll.clamp_scroll ~max_scroll (t.task_dive_desc_scroll + delta)
  in
  { t with task_dive_desc_scroll }

let scroll_task_dive_verif ~max_scroll ~delta t =
  let task_dive_verif_scroll =
    Store_scroll.clamp_scroll ~max_scroll (t.task_dive_verif_scroll + delta)
  in
  { t with task_dive_verif_scroll }

let harness_verdicts_list t =
  match Observed.to_option t.harness_health with
  | None -> []
  | Some hh -> hh.recent_verdicts

let toggle_verification_view t =
  let t = invalidate_verifications t in
  let verification_view =
    match t.verification_view with `Pending -> `All | `All -> `Pending
  in
  {
    t with
    verification_view;
    verifications = Observed.unreported;
    verification_failure = None;
    verif_selected_index = 0;
    verif_scroll_offset = 0;
  }

let mark_stale_all t =
  let t = invalidate_verifications t in
  {
    t with
    planning = Observed.invalidate t.planning;
    planning_goals = Observed.invalidate t.planning_goals;
    harness_health = Observed.invalidate t.harness_health;
    harness_read = Observed.invalidate t.harness_read;
    verification_evidence = Observed.invalidate t.verification_evidence;
    verification_evidence_auth_denied = false;
    verification_summary = Observed.invalidate t.verification_summary;
    verification_rocq = Observed.invalidate t.verification_rocq;
    schedules = Observed.invalidate t.schedules;
    schedule_page = Observed.invalidate t.schedule_page;
    schedule_history = Option.map (fun (query, row, view) -> query, row, Observed.invalidate view) t.schedule_history;
    asks = Observed.invalidate t.asks;
    tool_approvals = Observed.invalidate t.tool_approvals;
    gate_pending = Observed.invalidate t.gate_pending;
    gate_snapshot = Observed.invalidate t.gate_snapshot;
    tool_approval_modes = Observed.invalidate t.tool_approval_modes;
    tool_approval_modes_absent = false;
    late_approval_attempts = Observed.invalidate t.late_approval_attempts;
    late_approval_absent = false;
    late_approval_auth_denied = false;
    wardrobe = None;
    preview_item = None;
    portrait_style = None;
    memory_scene = None;
    wardrobe_scene = None;
    receipt_book = None;
    candle_ledger = Observed.invalidate t.candle_ledger;
  }

let verification_dive_tab_rank = function
  | Verif_tab_evidence -> 0
  | Verif_tab_summary -> 1
  | Verif_tab_rocq -> 2

let equal_verification_dive_tab a b =
  Int.equal (verification_dive_tab_rank a) (verification_dive_tab_rank b)

let set_verification_dive_tab verification_dive_tab t =
  (* Files on the source host can change while another tab is open.
     Revalidate once on entry and distinguish the earlier answer. *)
  let verification_rocq =
    if equal_verification_dive_tab verification_dive_tab Verif_tab_rocq
       && not (equal_verification_dive_tab t.verification_dive_tab Verif_tab_rocq)
    then Observed.invalidate t.verification_rocq
    else t.verification_rocq
  in
  { t with verification_dive_tab; verification_rocq }

let cycle_verification_dive_tab t =
  let next =
    match t.verification_dive_tab with
    | Verif_tab_evidence -> Verif_tab_summary
    | Verif_tab_summary -> Verif_tab_rocq
    | Verif_tab_rocq -> Verif_tab_evidence
  in
  set_verification_dive_tab next t

let apply_harness_health ~observed_at hh t =
  preserve_harness_selection t
    {
      t with
      harness_health = Observed.settle (Observed.answer ~observed_at hh) t.harness_health;
      harness_read = Observed.settle (Observed.answer ~observed_at ()) t.harness_read;
    }

let start_harness_read ~read t =
  {
    t with
    harness_health = Observed.invalidate t.harness_health;
    (* [harness_read] carries the read for [harness_health] and holds no data,
       so it starts each read from no answer: [Loading] is what the planner's
       [is_loading] guard reads. *)
    harness_read = Observed.reserve read Observed.unreported;
  }

let fail_harness_read failure t =
  {
    t with
    harness_health = Observed.invalidate t.harness_health;
    harness_read =
      Observed.settle
        (Observed.answer_failed failure)
        (Observed.without_value t.harness_read);
  }

let detach_harness t =
  {
    t with
    harness_health = Observed.unreported;
    harness_read = Observed.unreported;
    harness_selected_index = None;
    harness_scroll_offset = 0;
  }

let apply_verification_evidence ~observed_at ~verification_id bundle t =
  {
    t with
    verification_evidence =
      Observed.settle
        (Observed.answer ~observed_at (verification_id, bundle))
        t.verification_evidence;
    verification_evidence_auth_denied = false;
  }

let mark_verification_evidence_denied ~at ~reason t =
  {
    t with
    verification_evidence = Observed.failed ~reason ~retryable:false ~at;
    verification_evidence_auth_denied = true;
  }

let apply_verification_summary ~observed_at summary t =
  {
    t with
    verification_summary =
      Observed.settle (Observed.answer ~observed_at summary) t.verification_summary;
  }

let apply_verification_rocq ~observed_at observation t =
  {
    t with
    verification_rocq =
      Observed.settle (Observed.answer ~observed_at observation) t.verification_rocq;
  }

let equal_inbox_subview a b =
  match (a, b) with
  | Inbox_queue, Inbox_queue
  | Inbox_rules, Inbox_rules
  | Inbox_history, Inbox_history ->
      true
  | Inbox_queue, (Inbox_rules | Inbox_history)
  | Inbox_rules, (Inbox_queue | Inbox_history)
  | Inbox_history, (Inbox_queue | Inbox_rules) ->
      false

let inbox_subview_rects (rect : Rect.t) =
  Rect.split_v rect ~top_h:(if rect.h >= 4 then 1 else 0)

type inbox_source = Inbox_approvals | Inbox_asks | Inbox_gate | Inbox_goals

let inbox_queue_reads t =
  let as_unit obs = Observed.map (fun _ -> ()) obs in
  [
    Inbox_approvals, as_unit t.tool_approvals;
    Inbox_asks, as_unit t.asks;
    Inbox_gate, as_unit t.gate_pending;
    Inbox_goals, as_unit (goals_read t);
  ]

let attention_queue_reads ~epoch ~now t =
  Attention_reads.of_sources
    (List.map
       (fun (_source, read) -> Attention_reads.source ~epoch ~now read)
       (inbox_queue_reads t))

let inbox_queue_rects (rect : Rect.t) t =
  let current (_, observed) =
    match observed with
    | Observed.Value { freshness = Observed.Fresh; _ } | Observed.Absent -> true
    | Observed.Loading _ | Observed.Value { freshness = Observed.Stale; _ } | Observed.Unreported
    | Observed.Failed _ -> false
  in
  if List.for_all current (inbox_queue_reads t) then (Rect.empty, rect)
  else Rect.split_v rect ~top_h:1

let set_inbox_subview inbox_subview t =
  { t with inbox_subview; detail_scroll_offset = 0 }

let cycle_inbox_subview t =
  let next =
    match t.inbox_subview with
    | Inbox_queue -> Inbox_rules
    | Inbox_rules -> Inbox_history
    | Inbox_history -> Inbox_queue
  in
  set_inbox_subview next t

let apply_gate_snapshot ~observed_at (snap : Wire_gate.gate_snapshot) t =
  let snap =
    match snap.recent_resolved_error, Observed.to_option t.gate_snapshot with
    | Some _, Some last ->
        { snap with
          recent_resolved = last.recent_resolved;
          recent_resolved_partial = last.recent_resolved_partial }
    | Some _, None | None, _ -> snap
  in
  let gate_pending =
    match snap.pending_error with
    | None -> Observed.settle (Observed.answer ~observed_at snap.pending) t.gate_pending
    | Some reason ->
        Observed.settle
          (Observed.answer_failed (Observed.failure ~reason ~retryable:true ~at:observed_at))
          t.gate_pending
  in
  let base =
    {
      t with
      gate_snapshot = Observed.settle (Observed.answer ~observed_at snap) t.gate_snapshot;
      gate_pending;
    }
  in
  let q = String.trim base.filter_query in
  let filt_rules_len =
    if String.equal q "" then List.length snap.rules
    else
      List.length
        (List.filter
           (fun (r : Wire_gate.gate_rule) ->
             Text_util.contains_ci ~needle:q r.id
             || Text_util.contains_ci ~needle:q r.keeper_name
             || Text_util.contains_ci ~needle:q r.tool_name
             || Text_util.contains_ci ~needle:q r.request_fingerprint)
           snap.rules)
  in
  let filt_hist_len =
    if String.equal q "" then List.length snap.recent_resolved
    else
      List.length
        (List.filter
           (fun (r : Wire_gate.gate_resolved_row) ->
             Text_util.contains_ci ~needle:q r.id
             || Text_util.contains_ci ~needle:q r.keeper
             || Text_util.contains_ci ~needle:q r.tool
             || Text_util.contains_ci ~needle:q r.decision)
           snap.recent_resolved)
  in
  let rule_selected_index = Text_util.clamp_index filt_rules_len base.rule_selected_index in
  let rule_scroll_offset =
    Int.min rule_selected_index (Int.max 0 base.rule_scroll_offset)
  in
  let history_selected_index =
    Text_util.clamp_index filt_hist_len base.history_selected_index
  in
  let history_scroll_offset =
    Int.min history_selected_index (Int.max 0 base.history_scroll_offset)
  in
  {
    base with
    rule_selected_index;
    rule_scroll_offset;
    history_selected_index;
    history_scroll_offset;
  }

let apply_tool_approval_modes ~observed_at modes t =
  {
    t with
    tool_approval_modes =
      Observed.settle (Observed.answer ~observed_at modes) t.tool_approval_modes;
    tool_approval_modes_absent = false;
  }

let apply_late_approval_attempts ~observed_at attempts t =
  {
    t with
    late_approval_attempts =
      Observed.settle (Observed.answer ~observed_at attempts) t.late_approval_attempts;
    late_approval_absent = false;
    late_approval_auth_denied = false;
  }

let gate_rules_list t =
  match Observed.to_option t.gate_snapshot with
  | Some snap -> snap.rules
  | None -> []

let filtered_gate_rules t =
  let all = gate_rules_list t in
  let q = String.trim t.filter_query in
  if String.equal q "" then all
  else
    List.filter
      (fun (r : Wire_gate.gate_rule) ->
        Text_util.contains_ci ~needle:q r.id
        || Text_util.contains_ci ~needle:q r.keeper_name
        || Text_util.contains_ci ~needle:q r.tool_name
        || Text_util.contains_ci ~needle:q r.request_fingerprint)
      all

let selected_gate_rule t =
  let xs = filtered_gate_rules t in
  List.nth_opt xs (Text_util.clamp_index (List.length xs) t.rule_selected_index)

let gate_resolved_list t =
  match Observed.to_option t.gate_snapshot with
  | Some snap -> snap.recent_resolved
  | None -> []

let filtered_gate_resolved t =
  let all = gate_resolved_list t in
  let q = String.trim t.filter_query in
  if String.equal q "" then all
  else
    List.filter
      (fun (r : Wire_gate.gate_resolved_row) ->
        Text_util.contains_ci ~needle:q r.id
        || Text_util.contains_ci ~needle:q r.keeper
        || Text_util.contains_ci ~needle:q r.tool
        || Text_util.contains_ci ~needle:q r.decision)
      all

let late_approval_attempts_list t =
  match Observed.to_option t.late_approval_attempts with
  | Some xs -> xs
  | None -> []

let retry_meta_for_id ~id t =
  match Observed.to_option t.gate_snapshot with
  | None -> None
  | Some snap ->
      List.find_opt
        (fun (m : Wire_gate.gate_retry_meta) -> String.equal m.id id)
        snap.retry_meta

let hitl_status t =
  match Observed.to_option t.gate_snapshot with
  | Some snap -> snap.hitl
  | None -> None
