open Masc_tui_core
open Masc_tui_protocol
open Result.Syntax
module Form = Update_submit_form

let reject_gate (form : Form.t) id =
  (* A decision may have arrived while the reason form was open. Only
     the same pending row can still supply the route for this session. *)
  let* via =
    List.find_map
      (fun (entry : Attention.entry) ->
        match entry.payload with
        | Attention.Payload_gate gate when String.equal gate.id id
              && Rbac.is_allowed form.m.auth_session (Fast_approval_strip.fast_approval_entry_access entry) ->
            gate.decision_route
        | Payload_gate _ | Payload_tool_approval _ | Payload_ask _ | Payload_goal_confirmation _ -> None)
      form.m.attention.items
    |> Option.to_result ~none:"The request is no longer waiting for your decision."
  in
  let query =
    Attention_answers.active_attention_query
      { form.m with nav = { form.m.nav with overlay = None } }
  in
  let attention =
    Attention.mark_in_flight ~id:("gate:" ^ id) form.m.attention
    |> Attention.advance_past_in_flight ~query
  in
  Form.close_and_post
    { form with m = { form.m with attention } }
    (Say.make
       ~ko:("게이트 거절 전송 중: " ^ id)
       ~en:("Submitting gate rejection: " ^ id))
    (Cmd.Post_gate_resolution
       { id; via; approved = false; reason = Some (Form.text form "reason") })

let reject_verification (form : Form.t) (target : Nav.verification_target) =
  let verification_id = target.verification_id in
  let say = Say.resolve form.m.lang in
  let* () =
    Form.require
      (Option.exists
         (fun (ws : Wire_common.expected_workspace) ->
           Work_decisions.same_verification_workspace target
             ~base_path:ws.base_path ~masc_root:ws.masc_root)
         (Model.expected_workspace_of form.m))
      (say Work_decisions.verification_workspace_changed)
  in
  let* v =
    Work_store.verifications_list form.m.work
    |> List.find_opt (fun (v : Wire_verification.verification_request) ->
        String.equal v.request_id verification_id && String.equal v.task_id target.task_id)
    |> Option.to_result
         ~none:
           (say (Say.make ~ko:"검증 대상이 달라졌습니다. 요청을 다시 확인해 주세요."
                   ~en:"The verification target changed. Review the request again."))
  in
  let* expected_workspace =
    Work_decisions.check_verification_verdict_precondition form.m v
    |> Result.map_error say
  in
  Form.close_and_post form
    (Say.make
       ~ko:("검증 반려 전송 중: " ^ v.task_title)
       ~en:("Submitting verification rejection: " ^ v.task_title))
    (Cmd.Post_verification_verdict
       {
         expected_workspace;
         task_id = v.task_id;
         verification_id;
         verdict =
           Wire_verification.Verdict_reject { reason = Form.text form "reason" };
         notes = Form.optional_text form "notes";
       })

let overrule_harness form ~notes_hash ~append =
  let* () =
    Form.require
      (Wire_verification.is_valid_notes_hash notes_hash)
      "notes_hash must be 64 lowercase hex characters"
  in
  let* verdict =
    match String.lowercase_ascii (Form.text form "verdict") with
    | "approve" -> Ok Wire_verification.Harness_approve
    | "reject" -> Ok Wire_verification.Harness_reject
    | _ -> Error "Verdict must be 'approve' or 'reject'"
  in
  match form.modal.correction_recovery, append with
  | Some (Model.Checking_label _), _
  | Some (Model.Reviewed_label _), false
  | None, true -> Ok (form.m, [])
  | Some (Model.Reviewed_label _), true | None, false ->
      Form.post_numbered form (fun modal_submission_id ->
        Cmd.Post_harness_overrule
           { notes_hash; verdict; modal_submission_id; reason = Form.text form "reason" })

let default_task_priority = 3

(* Match String.trim() in the dashboard for pasted requirements, including
   the full-width space. ECMAScript adds BOM and omits NEXT LINE. *)
let task_item text =
  let rec scan pos first stop =
    if pos = String.length text then
      Option.map (fun start -> String.sub text start (stop - start)) first
    else
      let decoded = String.get_utf_8_uchar text pos in
      let next = pos + Uchar.utf_decode_length decoded in
      let scalar = Uchar.utf_decode_uchar decoded in
      let blank =
        match Uchar.to_int scalar with
        | 0xfeff -> true
        | 0x85 -> false
        | _ -> Uucp.White.is_white_space scalar
      in
      if blank then scan next first stop
      else scan next (match first with None -> Some pos | Some _ -> first) next
  in
  scan 0 None 0

let create_task (form : Form.t) =
  let* expected_workspace = Form.expected_workspace form ~before:"creating a task" in
  let* priority = Form.priority form "task_priority" in
  let items key =
    Form.raw_text form key
    |> String.split_on_char '\n'
    |> List.filter_map task_item
  in
  Form.post_numbered form (fun modal_submission_id ->
    Cmd.Post_task_create
       {
         modal_submission_id;
         creation_request_id = Random_id.uuid_v7 ();
         title = Form.text form "task_title";
         priority = Option.value priority ~default:default_task_priority;
         description = Form.optional_text form "task_description";
         goal_id = Form.optional_text form "task_goal_id";
         completion_contract = items "task_completion_contract";
         required_evidence = items "task_required_evidence";
         expected_workspace;
       })

let change_task (form : Form.t) ~task_id =
  let* action =
    Wire_tasks.task_transition_action_of_string (Form.text form "task_action")
    |> Option.to_result
         ~none:
           "Action must be one of: claim, start, release, submit_for_verification"
  in
  let notes = Form.optional_text form "task_notes" in
  let* () =
    match (action, notes) with
    | Wire_tasks.Task_submit_for_verification, None ->
        Error "Notes are required when submitting a task for verification"
    | Wire_tasks.Task_submit_for_verification, Some _
    | ( ( Wire_tasks.Task_claim | Wire_tasks.Task_start
        | Wire_tasks.Task_release ),
        (Some _ | None) ) ->
        Ok ()
  in
  let* expected_workspace = Form.expected_workspace form ~before:"transitioning a task" in
  Form.post_numbered form (fun modal_submission_id ->
    Cmd.Post_task_transition
       {
         modal_submission_id;
         task_id;
         action;
         notes;
         expected_workspace;
       })

let cancel_task form ~task_id =
  let* expected_workspace =
    Form.expected_workspace form ~before:"cancelling a task"
  in
  Form.post form
    (Cmd.Post_task_cancel
       {
         task_id;
         reason = Form.optional_text form "reason";
         expected_workspace;
       })

let link_task_to_goal (form : Form.t) ~task_id =
  let* () =
    match
      List.find_opt
        (fun (task : Wire_tasks.task) -> String.equal task.id task_id)
        (Work_store.tasks form.m.work)
    with
    | None -> Ok ()
    | Some task -> (
        match task.status with
        | Wire_tasks.Done _ | Wire_tasks.Cancelled _ ->
            Error "Finished or cancelled tasks cannot be linked to a goal"
        | Wire_tasks.Todo | Wire_tasks.Claimed _ | Wire_tasks.InProgress _
        | Wire_tasks.AwaitingVerification _ ->
            Wire_tasks.check_goal_link_assignable task)
  in
  let* expected_workspace =
    Form.expected_workspace form ~before:"linking a task to a goal"
  in
  Form.post form
    (Cmd.Post_task_link_goal
       { task_id; goal_id = Form.text form "link_goal_id"; expected_workspace })

(* An edit with both measure fields blank keeps the stored measure. *)
let goal_measure form ~id =
  let spec = Form.text form "goal_measure_spec" in
  match (id, Form.optional_text form "goal_measure_kind") with
  | Some _, None when String.equal spec "" -> Ok None
  | Some _, Some _ when String.equal spec "" ->
      Error
        "Enter a measure spec or clear measure kind to preserve stored measure"
  | (Some _ | None), kind ->
      Wire_goals.parse_goal_measure_input
        ~kind:(Option.value kind ~default:"done_when")
        ~spec
      |> Result.map Option.some

let goal_due_date (form : Form.t) =
  let typed = Form.optional_text form "goal_due_date" in
  match (form.modal.goal_due_date_base, typed) with
  | Model.Due_date_read stored, _ when Option.equal String.equal typed stored ->
      Wire_goals.Keep_due_date
  | (Model.Due_date_read _ | Model.Due_date_sent), None -> Wire_goals.Clear_due_date
  | (Model.Due_date_read _ | Model.Due_date_sent), Some date ->
      Wire_goals.Set_due_date date

(* A save that carried a date may have landed without a receipt, so the value
   the form opened with no longer tells what is stored. *)
let after_sending due_date (form : Form.t) =
  match due_date with
  | Wire_goals.Keep_due_date -> form
  | Wire_goals.Clear_due_date | Wire_goals.Set_due_date _ ->
      { form with modal = { form.modal with goal_due_date_base = Model.Due_date_sent } }

let save_goal (form : Form.t) ~id =
  let* measure = goal_measure form ~id in
  let* priority = Form.priority form "goal_priority" in
  let* expected_workspace = Form.expected_workspace form ~before:"saving a goal" in
  let due_date = goal_due_date form in
  Form.post_numbered (after_sending due_date form) (fun modal_submission_id ->
    Cmd.Post_goal_upsert
       {
         modal_submission_id;
         id;
         title = Form.text form "goal_title";
         measure;
         procedure = Form.text form "goal_procedure";
         priority;
         due_date;
         expected_workspace;
       })

let record_goal_measurement (form : Form.t) (target : Nav.goal_measure_target) =
  let say = Say.resolve form.m.lang in
  let* current = Work_decisions.goal_measure_target form.m |> Result.map_error say in
  let* () =
    Form.require
      (Nav.equal_inline_action_kind (Nav.Goal_measure_form current) (Nav.Goal_measure_form target))
      (say (Say.make
        ~ko:"목표, 성공 기준 또는 작업 공간이 바뀌었습니다. 내용을 확인한 뒤 다시 여세요."
        ~en:"The goal, criterion or workspace changed. Check it and reopen the form."))
  in
  let expected_workspace : Wire_common.expected_workspace =
    { base_path = target.workspace_base_path; masc_root = target.workspace_masc_root }
  in
  let* request =
    Wire_goal_record.make ~goal_id:target.goal_id ~criterion_revision:target.criterion_revision
      ~observed_value:(Form.text form "goal_observed_value")
      ~evidence:(Form.text form "goal_evidence") ~expected_workspace
  in
  Form.post_numbered form (fun modal_submission_id ->
    Cmd.Post_goal_measure { modal_submission_id; request })

let drop_goal form ~goal_id =
  let* expected_workspace =
    Form.expected_workspace form ~before:"dropping a goal"
  in
  let* request = Wire_goal_transition.drop ~goal_id ~note:(Form.text form "note") ~expected_workspace in
  Form.post_numbered form (fun id ->
    Cmd.Post_goal_transition { request; modal_submission_id = Some id })

let confirm_goal (form : Form.t) ~goal_id =
  match Modal_form.goal_proof_to_confirm form.modal with
  | None -> Ok (form.m, [])
  | Some proof ->
      let submission_id, m = Model.next_modal_submission_id form.m in
      let pending = List.remove_assoc goal_id m.work.pending_goal_confirmations in
      let work = { m.work with pending_goal_confirmations = (goal_id, submission_id) :: pending } in
      Form.close_and_post { form with m = { m with work } }
        (Say.make
           ~ko:("Goal 완료 확정 전송 중: " ^ goal_id)
           ~en:("Submitting goal confirmation: " ^ goal_id))
        (Cmd.Post_goal_confirmation { goal_id; proof; submission_id })

let seconds_per_delay_unit = function
  | 's' -> Some 1
  | 'm' -> Some 60
  | 'h' -> Some 3600
  | 'd' -> Some 86400
  | _ -> None

let decimal_digits = String.for_all (fun c -> c >= '0' && c <= '9')

(* A delay is a whole count and one unit, [90s], [10m], [2h] or [1d]. Anything
   else is refused rather than read as a guess. *)
let parse_schedule_delay raw =
  let text = String.lowercase_ascii (String.trim raw) in
  let len = String.length text in
  let refused =
    Error
      (Say.make ~ko:"시간은 90s, 10m, 2h, 1d처럼 양수와 단위로 적으세요."
         ~en:"Enter a positive delay such as 90s, 10m, 2h or 1d.")
  in
  if len < 2 then refused
  else
    let digits = String.sub text 0 (len - 1) in
    let count =
      if decimal_digits digits then int_of_string_opt digits
      else None
    in
    match (count, seconds_per_delay_unit text.[len - 1]) with
    | Some n, Some unit_sec when n >= 1 && n <= max_int / unit_sec ->
        Ok (n * unit_sec)
    | Some _, Some _ | Some _, None | None, Some _ | None, None -> refused

(* Read the clock spelling here. The shared recurrence parser owns ranges,
   calendar dates and time zones. Seconds default to zero as in the tool. *)
let parse_daily_clock ~timezone clock =
  let invalid =
    Error
      (Say.make ~ko:"매일 실행할 시각을 09:00 또는 09:00:30처럼 적으세요."
         ~en:"Use a daily time such as 09:00 or 09:00:30.")
  in
  let pair text =
    if String.length text = 2 && decimal_digits text then int_of_string_opt text
    else None
  in
  let time hh mm second =
    match pair hh, pair mm, second with
    | Some hour, Some minute, Some second ->
        Ok (Wire_schedules.Daily { hour; minute; second; timezone })
    | _ -> invalid
  in
  match String.split_on_char ':' clock with
  | [ hh; mm ] -> time hh mm (Some 0)
  | [ hh; mm; ss ] -> time hh mm (pair ss)
  | _ -> invalid

let parse_schedule_repeat raw =
  let words =
    String.split_on_char ' ' raw
    |> List.filter (fun w -> not (String.equal w ""))
  in
  let parts =
    match words with
    | [] -> []
    | kind :: args -> String.lowercase_ascii kind :: args
  in
  match parts with
  | [ "once" ] -> Ok Wire_schedules.One_shot
  | [ "every"; delay ] ->
      let* interval_sec = parse_schedule_delay delay in
      Ok (Wire_schedules.Interval { interval_sec })
  | [ "daily"; clock; timezone ] -> parse_daily_clock ~timezone clock
  | [ "cron"; minute; hour; day; month; weekday; timezone ] ->
      let expression = String.concat " " [ minute; hour; day; month; weekday ] in
      Ok (Wire_schedules.Cron { expression; timezone })
  | _ ->
      Error
        (Say.make ~ko:"반복 예시  once · every 1h · daily 09:00 KST · cron 0 9 * * 1-5 UTC"
           ~en:"Use once, every 1h, daily 09:00 KST or cron 0 9 * * 1-5 UTC.")

let parse_schedule_start repeat input =
  let open Wire_schedules in
  match input with
  | None -> Ok Next_occurrence
  | Some text -> (
      match parse_schedule_delay text, repeat with
      | Ok seconds, _ -> Ok (After_seconds seconds)
      | Error reason, (One_shot | Interval _) -> Error reason
      | Error _, (Daily _ | Cron _) -> (
          match local_date text with
          | Some date -> Ok (From_date date)
          | None ->
              Error
                (Say.make
                   ~ko:"첫 실행은 비워 두거나 10m처럼 시간 또는 YYYY-MM-DD로 날짜를 적으세요."
                   ~en:"Leave First run blank or enter a delay like 10m or a date (YYYY-MM-DD).")))

let schedule_request form =
  let* repeat = parse_schedule_repeat (Form.text form "recurrence") in
  let* first_run = parse_schedule_start repeat (Form.optional_text form "first_run") in
  let* schedule_id =
    match form.modal.schedule_draft_id with
    | Some id -> Ok id
    | None -> Error (Say.make ~ko:"예약 입력창을 다시 여세요." ~en:"Reopen the schedule form.")
  in
  Wire_schedules.make_schedule_create ~schedule_id ~keeper_name:(Form.text form "keeper")
    ~message:(Form.text form "prompt") ~first_run ~repeat

let create_schedule (form : Form.t) =
  let* request =
    schedule_request form |> Result.map_error (Say.resolve form.m.lang)
  in
  Form.post_numbered form (fun modal_submission_id ->
    Cmd.Post_schedule_create { request; modal_submission_id })
