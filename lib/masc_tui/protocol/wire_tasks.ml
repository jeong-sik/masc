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

type rejection_delivery = Shared_types.Completion_rejection_delivery.t =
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

exception Task_decode_err of string

let[@inline] fail_task_result = function
  | Ok v -> v
  | Error msg -> raise (Task_decode_err msg)

let[@inline] trim_fast s =
  let len = String.length s in
  if len = 0 then ""
  else
    let c0 = String.unsafe_get s 0 in
    let c1 = String.unsafe_get s (len - 1) in
    let is_ws c =
      c = ' ' || c = '\t' || c = '\n' || c = '\r' || c = '\012'
    in
    if (not (is_ws c0)) && not (is_ws c1) then s else String.trim s

let[@inline] task_req_str key = function
  | Some (`String s) -> s
  | None | Some `Null -> fail_task_result (missing_field key)
  | Some bad -> fail_task_result (field_type_error key "a string" bad)

let[@inline] task_req_nonblank key opt =
  let raw = task_req_str key opt in
  let trimmed = trim_fast raw in
  if String.equal trimmed "" then
    raise (Task_decode_err (Printf.sprintf "field %S must not be blank" key))
  else trimmed

let[@inline] task_opt_nonblank key = function
  | None | Some `Null -> None
  | Some (`String s) ->
      let trimmed = trim_fast s in
      if String.equal trimmed "" then None else Some trimmed
  | Some bad -> fail_task_result (field_type_error key "a string or null" bad)

(* The row's ["unanswered_rejection"]: null or absent for a Task with none.
   Only when the rejection was committed and whether it reached the producer's
   queue are read; the screens show nothing else of it. *)
let decode_unanswered_rejection = function
  | None | Some `Null -> Ok None
  | Some (`Assoc _ as obj) -> (
      let key = Shared_types.Unanswered_rejection_key.to_string in
      let* committed_at = required_nonblank_string obj (key Committed_at) in
      let* delivery =
        decode_enum ~field:(key Delivery)
          Shared_types.Completion_rejection_delivery.of_string obj
      in
      Ok (Some { committed_at; delivery }))
  | Some bad -> field_type_error "unanswered_rejection" "an object or null" bad

let[@inline] task_req_int key = function
  | Some (`Int n) -> n
  | Some (`Intlit raw) -> (
      match int_of_string_opt raw with
      | Some n -> n
      | None ->
          raise
            (Task_decode_err (Printf.sprintf "field '%s' has invalid int %S" key raw)))
  | None | Some `Null -> fail_task_result (missing_field key)
  | Some bad -> fail_task_result (field_type_error key "an int" bad)

(* A Task row's keys are named through [Shared_types.Task_row_key], the list
   the server writes and filters them by. *)
let row_key = Shared_types.Task_row_key.to_string

let completion_key = "completion_contract"
let evidence_key = "required_evidence"

(* The task JSON writer omits empty arrays. An explicit value still has
   to be an array of strings, as in the GraphQL selection. *)
let decode_contract = function
  | None | Some `Null -> Ok None
  | Some (`Assoc _ as obj) ->
      let items key =
        if has_field obj key then required_string_list obj key else Ok []
      in
      let* completion_contract = items completion_key in
      let* required_evidence = items evidence_key in
      Ok (Some { completion_contract; required_evidence })
  | Some bad -> field_type_error (row_key Contract) "an object or null" bad

let decode_task_status_fields kind obj =
  let k =
    match kind with
    | "todo" | "claimed" | "in_progress"
    | "awaiting_verification" | "done" | "cancelled" ->
        kind
    | _ -> String.lowercase_ascii kind
  in
  match k with
  | "todo" -> Ok Todo
  | "claimed" ->
      let* assignee = required_string_field obj (row_key Assignee) in
      let* claimed_at = required_nonblank_string obj (row_key Claimed_at) in
      Ok (Claimed { assignee; claimed_at })
  | "in_progress" ->
      let* assignee = required_string_field obj (row_key Assignee) in
      let* started_at = required_nonblank_string obj (row_key Started_at) in
      Ok (InProgress { assignee; started_at })
  | "awaiting_verification" ->
      let* assignee = required_string_field obj (row_key Assignee) in
      let* started_at = required_nonblank_string obj (row_key Started_at) in
      let* submitted_at = required_nonblank_string obj (row_key Submitted_at) in
      let* verification_id = required_nonblank_string obj (row_key Verification_id) in
      Ok
        (AwaitingVerification
           { assignee; started_at; submitted_at; verification_id })
  | "done" ->
      let* assignee = required_string_field obj (row_key Assignee) in
      let* completed_at = required_nonblank_string obj (row_key Completed_at) in
      let* notes = optional_nonblank_string obj (row_key Notes) in
      Ok (Done { assignee; completed_at; notes })
  | "cancelled" ->
      let* cancelled_by = required_string_field obj (row_key Cancelled_by) in
      let* cancelled_at = required_nonblank_string obj (row_key Cancelled_at) in
      let* reason = optional_nonblank_string obj (row_key Reason) in
      Ok (Cancelled { cancelled_by; cancelled_at; reason })
  | other -> Error (Printf.sprintf "unknown task_status %S" other)

let decode_task_status json =
  match required_member json (row_key Status) with
  | Ok (`String kind) -> decode_task_status_fields kind json
  | Ok (`Assoc _ as obj) ->
      let* kind = required_nonblank_string obj "kind" in
      decode_task_status_fields kind obj
  | Ok bad -> field_type_error (row_key Status) "a task status" bad
  | Error _ as err -> err

let decode_task json =
  match json with
  | `Assoc fields -> (
      let f_id = ref None in
      let f_title = ref None in
      let f_description = ref None in
      let f_priority = ref None in
      let f_status = ref None in
      let f_goal_id = ref None in
      let f_contract = ref None in
      let f_created_at = ref None in
      let f_updated_at = ref None in
      let f_assignee = ref None in
      let f_claimed_at = ref None in
      let f_started_at = ref None in
      let f_submitted_at = ref None in
      let f_verification_id = ref None in
      let f_completed_at = ref None in
      let f_notes = ref None in
      let f_cancelled_by = ref None in
      let f_cancelled_at = ref None in
      let f_reason = ref None in
      let f_unanswered_rejection = ref None in
      let[@inline] set_once r v =
        if Option.is_none !r then r := Some v
      in
      List.iter
        (fun (k, v) ->
          match Shared_types.Task_row_key.of_string k with
          | Some Id -> set_once f_id v
          | Some Title -> set_once f_title v
          | Some Description -> set_once f_description v
          | Some Priority -> set_once f_priority v
          | Some Status -> set_once f_status v
          | Some Goal_id -> set_once f_goal_id v
          | Some Contract -> set_once f_contract v
          | Some Created_at -> set_once f_created_at v
          | Some Updated_at -> set_once f_updated_at v
          | Some Assignee -> set_once f_assignee v
          | Some Claimed_at -> set_once f_claimed_at v
          | Some Started_at -> set_once f_started_at v
          | Some Submitted_at -> set_once f_submitted_at v
          | Some Verification_id -> set_once f_verification_id v
          | Some Completed_at -> set_once f_completed_at v
          | Some Notes -> set_once f_notes v
          | Some Cancelled_by -> set_once f_cancelled_by v
          | Some Cancelled_at -> set_once f_cancelled_at v
          | Some Reason -> set_once f_reason v
          | Some Unanswered_rejection -> set_once f_unanswered_rejection v
          (* Keys this screen does not read. A key added to the row is decided
             here, not dropped by a default arm. *)
          | Some
              ( Files
              | Created_by
              | Predecessor_task_id
              | Execution_links
              | Handoff_context
              | Cycle_count
              | Flaw_rejections
              | Detail_level
              | Description_revision ) ->
              ()
          | None -> ())
        fields;
      try
        let id = task_req_nonblank (row_key Id) !f_id in
        let title = task_req_nonblank (row_key Title) !f_title in
        let description = task_opt_nonblank (row_key Description) !f_description in
        let priority = task_req_int (row_key Priority) !f_priority in
        let decode_flat_status kind =
          let k =
            match kind with
            | "todo" | "claimed" | "in_progress"
            | "awaiting_verification" | "done" | "cancelled" ->
                kind
            | _ -> String.lowercase_ascii kind
          in
          match k with
          | "todo" -> Todo
          | "claimed" ->
              let assignee = task_req_str (row_key Assignee) !f_assignee in
              let claimed_at = task_req_nonblank (row_key Claimed_at) !f_claimed_at in
              Claimed { assignee; claimed_at }
          | "in_progress" ->
              let assignee = task_req_str (row_key Assignee) !f_assignee in
              let started_at = task_req_nonblank (row_key Started_at) !f_started_at in
              InProgress { assignee; started_at }
          | "awaiting_verification" ->
              let assignee = task_req_str (row_key Assignee) !f_assignee in
              let started_at = task_req_nonblank (row_key Started_at) !f_started_at in
              let submitted_at =
                task_req_nonblank (row_key Submitted_at) !f_submitted_at
              in
              let verification_id =
                task_req_nonblank (row_key Verification_id) !f_verification_id
              in
              AwaitingVerification
                { assignee; started_at; submitted_at; verification_id }
          | "done" ->
              let assignee = task_req_str (row_key Assignee) !f_assignee in
              let completed_at =
                task_req_nonblank (row_key Completed_at) !f_completed_at
              in
              let notes = task_opt_nonblank (row_key Notes) !f_notes in
              Done { assignee; completed_at; notes }
          | "cancelled" ->
              let cancelled_by = task_req_str (row_key Cancelled_by) !f_cancelled_by in
              let cancelled_at =
                task_req_nonblank (row_key Cancelled_at) !f_cancelled_at
              in
              let reason = task_opt_nonblank (row_key Reason) !f_reason in
              Cancelled { cancelled_by; cancelled_at; reason }
          | other ->
              raise (Task_decode_err (Printf.sprintf "unknown task_status %S" other))
        in
        let status =
          match !f_status with
          | Some (`String kind) -> decode_flat_status kind
          | Some (`Assoc _ as obj) ->
              let kind =
                fail_task_result (required_nonblank_string obj "kind")
              in
              fail_task_result (decode_task_status_fields kind obj)
          | Some bad ->
              fail_task_result
                (field_type_error (row_key Status) "a task status" bad)
          | None -> fail_task_result (missing_field (row_key Status))
        in
        let goal_id = task_opt_nonblank (row_key Goal_id) !f_goal_id in
        let contract = fail_task_result (decode_contract !f_contract) in
        let goal_link =
          match goal_id with None -> Unlinked | Some g -> Linked g
        in
        let created_at = task_opt_nonblank (row_key Created_at) !f_created_at in
        let updated_at = task_opt_nonblank (row_key Updated_at) !f_updated_at in
        let unanswered_rejection =
          fail_task_result (decode_unanswered_rejection !f_unanswered_rejection)
        in
        Ok
          {
            id;
            title;
            description;
            priority;
            status;
            goal_link;
            contract;
            created_at;
            updated_at;
            unanswered_rejection;
          }
      with Task_decode_err msg -> Error msg)
  | _ ->
      let* id = required_nonblank_string json (row_key Id) in
      let* title = required_nonblank_string json (row_key Title) in
      let* description = optional_nonblank_string json (row_key Description) in
      let* priority = required_int_field json (row_key Priority) in
      let* status = decode_task_status json in
      let* goal_id = optional_nonblank_string json (row_key Goal_id) in
      let goal_link = match goal_id with None -> Unlinked | Some g -> Linked g in
      let* created_at = optional_nonblank_string json (row_key Created_at) in
      let* updated_at = optional_nonblank_string json (row_key Updated_at) in
      (* A row that is not an object has no such key. *)
      let* unanswered_rejection = decode_unanswered_rejection None in
      Ok
        {
          id;
          title;
          description;
          priority;
          status;
          goal_link;
          contract = None;
          created_at;
          updated_at;
          unanswered_rejection;
        }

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

let require_task_nonblank field s =
  let trimmed = String.trim s in
  if String.equal trimmed "" then
    Error (Printf.sprintf "task.%s must not be blank" field)
  else Ok trimmed

let map_graphql_task (n : Tasks_graphql_t.task_node) : (task, string) result =
  let* id = require_task_nonblank "taskId" n.Tasks_graphql_t.task_id in
  let* title = require_task_nonblank "title" n.Tasks_graphql_t.title in
  let description = Wire_goals.nonblank_opt (Some n.Tasks_graphql_t.description) in
  let priority = n.Tasks_graphql_t.priority in
  let created_at = Wire_goals.nonblank_opt (Some n.Tasks_graphql_t.created_at) in
  let updated_at = Wire_goals.nonblank_opt (Some n.Tasks_graphql_t.last_transition_at) in
  let goal_link =
    match Wire_goals.nonblank_opt n.Tasks_graphql_t.goal_id with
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
               notes = Wire_goals.nonblank_opt d.Tasks_graphql_t.notes;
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
               reason = Wire_goals.nonblank_opt c.Tasks_graphql_t.reason;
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
      decode_list "tasks.currentTasks" map_graphql_task
        snap.Tasks_graphql_t.current_tasks
