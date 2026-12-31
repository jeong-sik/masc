open Result.Syntax
open Json_decode_fields
open Wire_common

let execution_tasks_path = Tasks_graphql_query.get_path

let task_link_goal_path ~task_id =
  "/api/v1/tasks/" ^ percent_encode (String.trim task_id) ^ "/link-goal"

type task_status =
  | Todo
  | Claimed of { assignee : string; claimed_at : string }
  | InProgress of { assignee : string; started_at : string }
  | AwaitingVerification of {
      assignee : string;
      started_at : string;
      submitted_at : string;
      verification_id : string;
    }
  | Done of {
      assignee : string;
      completed_at : string;
      notes : string option;
    }
  | Cancelled of {
      cancelled_by : string;
      cancelled_at : string;
      reason : string option;
    }

let assignee = function
  | Todo -> None
  | Claimed { assignee; _ }
  | InProgress { assignee; _ }
  | AwaitingVerification { assignee; _ }
  | Done { assignee; _ } ->
      Some assignee
  | Cancelled { cancelled_by; _ } -> Some cancelled_by

let started_at = function
  | InProgress { started_at; _ } | AwaitingVerification { started_at; _ } ->
      Some started_at
  | Todo | Claimed _ | Done _ | Cancelled _ -> None

let is_active = function
  | Claimed _ | InProgress _ | AwaitingVerification _ -> true
  | Todo | Done _ | Cancelled _ -> false

let is_done = function
  | Done _ -> true
  | Todo | Claimed _ | InProgress _ | AwaitingVerification _ | Cancelled _ -> false

type task_goal_link =
  | Unlinked
  | Linked of string

type rejection_delivery =
  | Awaiting_delivery
  | Delivered

type unanswered_rejection = {
  committed_at : string;
  delivery : rejection_delivery;
}

type task_contract = Tasks_graphql_t.task_contract = {
  completion_contract : string list;
  required_evidence : string list;
}

type task = {
  id : string;
  title : string;
  description : string option;
  priority : int;
  status : task_status;
  goal_link : task_goal_link;
  contract : task_contract option;
  created_at : string option;
  updated_at : string option;
  unanswered_rejection : unanswered_rejection option;
}

(* A Task row's keys are named through [Shared_types.Task_row_key], the list
   the server writes and filters them by. *)
let row_key = Shared_types.Task_row_key.to_string

let completion_key = "completion_contract"
let evidence_key = "required_evidence"

let check_goal_link_assignable (t : task) =
  match t.goal_link with
  | Unlinked -> Ok ()
  | Linked goal_id ->
      Error
        (Printf.sprintf "task %S is already assigned to goal %S" t.id goal_id)

(* The route's allowlist is exactly these three fields, and it refuses a body
   without [expected_workspace] ([commit_operator_cancel_json] in
   server_routes_http_routes_verification.ml). A blank reason is left out. *)
let encode_task_cancel ~task_id ~reason ~expected_workspace =
  let reason_field =
    match reason with
    | Some r when not (String.equal (String.trim r) "") ->
        [ ("reason", `String (String.trim r)) ]
    | Some _ | None -> []
  in
  `Assoc
    ([ ("task_id", `String task_id) ]
    @ reason_field
    @ [ ("expected_workspace", encode_expected_workspace expected_workspace) ])

type cancellation = Cancellation_committed | Previously_cancelled

let check_task_receipt ~task_id json =
  let* ok = required_bool_field json "ok" in
  let* received = required_string_field json "task_id" in
  if ok && String.equal received (String.trim task_id)
     && not (has_field json "error" || has_field json "error_code")
  then Ok ()
  else Error "The Task receipt does not confirm this submission."

let decode_task_cancel ~task_id json =
  let* () = check_task_receipt ~task_id json in
  let* action = required_string_field json "action" in
  let* noop = required_bool_field json "noop" in
  if not (String.equal action "cancel") then Error "Expected a cancellation receipt."
  else Ok (if noop then Previously_cancelled else Cancellation_committed)

type task_transition_action =
  | Task_claim
  | Task_start
  | Task_release
  | Task_submit_for_verification

let task_transition_action_to_string = function
  | Task_claim -> "claim"
  | Task_start -> "start"
  | Task_release -> "release"
  | Task_submit_for_verification -> "submit_for_verification"

let task_transition_action_of_string raw =
  match String.lowercase_ascii (String.trim raw) with
  | "claim" -> Some Task_claim
  | "start" -> Some Task_start
  | "release" -> Some Task_release
  | "submit_for_verification" -> Some Task_submit_for_verification
  | _ -> None

let task_contract_json { completion_contract; required_evidence } =
  let items key = function
    | [] -> []
    | values -> [ (key, `List (List.map (fun value -> `String value) values)) ]
  in
  `Assoc (items completion_key completion_contract @ items evidence_key required_evidence)

let encode_task_create ~title ~priority ?description ?goal_id
    ?(completion_contract = []) ?(required_evidence = []) ?expected_workspace () =
  let opt_str key = function
    | Some s when not (String.equal (String.trim s) "") ->
        [ (key, `String (String.trim s)) ]
    | Some _ | None -> []
  in
  let contract =
    match completion_contract, required_evidence with
    | [], [] -> []
    | _ :: _, _ | [], _ :: _ ->
        [ (row_key Contract, task_contract_json { completion_contract; required_evidence }) ]
  in
  let ws_field =
    match expected_workspace with
    | Some ws -> [ ("expected_workspace", encode_expected_workspace ws) ]
    | None -> []
  in
  `Assoc
    ([ ("title", `String (String.trim title)); ("priority", `Int priority) ]
    @ opt_str "description" description
    @ opt_str "goal_id" goal_id
    @ contract
    @ ws_field)

let encode_task_transition ~task_id ~action ?notes ?expected_workspace () =
  let notes_field =
    match notes with
    | Some n when not (String.equal (String.trim n) "") ->
        [ ("notes", `String (String.trim n)) ]
    | Some _ | None -> []
  in
  let ws_field =
    match expected_workspace with
    | Some ws -> [ ("expected_workspace", encode_expected_workspace ws) ]
    | None -> []
  in
  `Assoc
    ([
       ("task_id", `String (String.trim task_id));
       ("action", `String (task_transition_action_to_string action));
     ]
    @ notes_field
    @ ws_field)

let encode_task_link_goal ~goal_id ~expected_workspace =
  `Assoc
    [
      ("goal_id", `String (String.trim goal_id));
      ("expected_workspace", encode_expected_workspace expected_workspace);
    ]

let decode_task_link_goal ~task_id ~goal_id json =
  let* () = check_task_receipt ~task_id json in
  let* received = required_string_field json "goal_id" in
  if String.equal received (String.trim goal_id) then Ok ()
  else Error "The Task link names a different Goal."

let require_task_nonblank field s =
  let trimmed = String.trim s in
  if String.equal trimmed "" then
    Error (Printf.sprintf "task.%s must not be blank" field)
  else Ok trimmed

let map_graphql_task (n : Tasks_graphql_t.task_node) : (task, string) result =
  let* id = require_task_nonblank "taskId" n.Tasks_graphql_t.task_id in
  let* title = require_task_nonblank "title" n.Tasks_graphql_t.title in
  let description = nonblank_opt_str (Some n.Tasks_graphql_t.description) in
  let priority = n.Tasks_graphql_t.priority in
  let created_at = nonblank_opt_str (Some n.Tasks_graphql_t.created_at) in
  let updated_at = nonblank_opt_str (Some n.Tasks_graphql_t.last_transition_at) in
  let goal_link =
    match nonblank_opt_str n.Tasks_graphql_t.goal_id with
    | None -> Unlinked
    | Some gid -> Linked gid
  in
  let* status =
    match n.Tasks_graphql_t.lifecycle with
    | Tasks_graphql_t.TaskTodo _ -> Ok Todo
    | Tasks_graphql_t.TaskClaimed c ->
        let* claimed_at =
          require_task_nonblank "claimedAt" c.Tasks_graphql_t.claimed_at
        in
        Ok (Claimed { assignee = c.Tasks_graphql_t.assignee; claimed_at })
    | Tasks_graphql_t.TaskInProgress p ->
        let* started_at =
          require_task_nonblank "startedAt" p.Tasks_graphql_t.started_at
        in
        Ok (InProgress { assignee = p.Tasks_graphql_t.assignee; started_at })
    | Tasks_graphql_t.TaskAwaitingVerification v ->
        let* started_at =
          require_task_nonblank "startedAt" v.Tasks_graphql_t.started_at
        in
        let* submitted_at =
          require_task_nonblank "submittedAt" v.Tasks_graphql_t.submitted_at
        in
        let* verification_id =
          require_task_nonblank "verificationId"
            v.Tasks_graphql_t.verification_id
        in
        Ok
          (AwaitingVerification
             {
               assignee = v.Tasks_graphql_t.assignee;
               started_at;
               submitted_at;
               verification_id;
             })
    | Tasks_graphql_t.TaskDone d ->
        let* completed_at =
          require_task_nonblank "completedAt" d.Tasks_graphql_t.completed_at
        in
        Ok
          (Done
             {
               assignee = d.Tasks_graphql_t.assignee;
               completed_at;
               notes = nonblank_opt_str d.Tasks_graphql_t.notes;
             })
    | Tasks_graphql_t.TaskCancelled c ->
        let* cancelled_at =
          require_task_nonblank "cancelledAt" c.Tasks_graphql_t.cancelled_at
        in
        Ok
          (Cancelled
             {
               cancelled_by = c.Tasks_graphql_t.cancelled_by;
               cancelled_at;
               reason = nonblank_opt_str c.Tasks_graphql_t.reason;
             })
  in
  let* unanswered_rejection =
    match n.Tasks_graphql_t.unanswered_rejection with
    | None -> Ok None
    | Some r ->
        let* committed_at =
          require_task_nonblank "unansweredRejection.committedAt"
            r.Tasks_graphql_t.committed_at
        in
        let delivery =
          match r.Tasks_graphql_t.delivery with
          | Tasks_graphql_t.AWAITING_DELIVERY -> Awaiting_delivery
          | Tasks_graphql_t.DELIVERED -> Delivered
        in
        Ok (Some { committed_at; delivery })
  in
  Ok
    {
      id;
      title;
      description;
      priority;
      status;
      goal_link;
      contract = n.Tasks_graphql_t.contract;
      created_at;
      updated_at;
      unanswered_rejection;
    }

module String_map = Map.Make (String)

type linked_task_counts = {
  total : int;
  done_count : int;
}

type linked_counts = ((linked_task_counts, string) result String_map.t, string) result

type tasks_read = {
  tasks : task list;
  linked_counts : linked_counts;
}

let goal_counts ~goal_id : linked_counts -> (linked_task_counts, string) result option =
  function
  | Ok by_goal -> String_map.find_opt goal_id by_goal
  | Error reason -> Some (Error reason)

let map_goal_tasks (g : Tasks_graphql_t.goal_tasks) =
  let goal_id = g.Tasks_graphql_t.goal_id in
  match g.Tasks_graphql_t.linked_task_summary with
  | Tasks_graphql_t.GoalLinkedTasksUncounted { Tasks_graphql_t.detail } -> Ok (goal_id, Error detail)
  | Tasks_graphql_t.GoalLinkedTasksCounted { Tasks_graphql_t.total; done_count } ->
      if done_count < 0 || done_count > total then
        Error
          (Printf.sprintf "goal %s: linkedTaskSummary says %d of %d Tasks are done"
             goal_id done_count total)
      else Ok (goal_id, Ok { total; done_count })

let map_linked_counts : Tasks_graphql_t.goals_result -> (linked_counts, string) result =
  function
  | Tasks_graphql_t.GoalsSnapshot snap ->
      let* counts = decode_list "goals.goals" map_goal_tasks snap.Tasks_graphql_t.goals in
      Ok (Ok (String_map.of_list counts))
  | Tasks_graphql_t.GoalTaskLinksUnavailable u ->
      Ok (Error ("goal task links unavailable: " ^ u.Tasks_graphql_t.detail))
  | Tasks_graphql_t.GoalStoreUnavailable u ->
      Ok (Error ("goal store unavailable: " ^ u.Tasks_graphql_t.file))
  | Tasks_graphql_t.ApprovalQueueUnavailable u ->
      Ok (Error ("approval queue unavailable: " ^ u.Tasks_graphql_t.operator_detail))

let decode_tasks_graphql json =
  let* normalized = Planning_graphql_normalize.extract_normalized_data json in
  let* (root : Tasks_graphql_t.query_root) =
    try
      Ok
        (Tasks_graphql_j.query_root_of_string
           (Yojson.Safe.to_string normalized))
    with
    | Atdgen_runtime.Oj_run.Error msg ->
        Error ("tasks GraphQL decode failed: " ^ msg)
    | Yojson.Json_error msg ->
        Error ("tasks GraphQL JSON error: " ^ msg)
  in
  match root.Tasks_graphql_t.tasks with
  | Tasks_graphql_t.TasksBacklogUnavailable u ->
      Error ("tasks backlog unavailable: " ^ u.Tasks_graphql_t.detail)
  | Tasks_graphql_t.TasksSnapshot snap ->
      let* tasks =
        decode_list "tasks.currentTasks" map_graphql_task
          snap.Tasks_graphql_t.current_tasks
      in
      let* linked_counts = map_linked_counts root.Tasks_graphql_t.goals in
      Ok { tasks; linked_counts }
