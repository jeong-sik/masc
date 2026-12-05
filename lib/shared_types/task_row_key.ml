type t =
  | Id
  | Title
  | Description
  | Status
  | Priority
  | Files
  | Created_at
  | Created_by
  | Predecessor_task_id
  | Contract
  | Execution_links
  | Handoff_context
  | Cycle_count
  | Assignee
  | Claimed_at
  | Started_at
  | Submitted_at
  | Verification_id
  | Completed_at
  | Notes
  | Cancelled_by
  | Cancelled_at
  | Reason
  | Updated_at
  | Goal_id
  | Detail_level
  | Description_revision
  | Unanswered_rejection

let to_string = function
  | Id -> "id"
  | Title -> "title"
  | Description -> "description"
  | Status -> "status"
  | Priority -> "priority"
  | Files -> "files"
  | Created_at -> "created_at"
  | Created_by -> "created_by"
  | Predecessor_task_id -> "predecessor_task_id"
  | Contract -> "contract"
  | Execution_links -> "execution_links"
  | Handoff_context -> "handoff_context"
  | Cycle_count -> "cycle_count"
  | Assignee -> "assignee"
  | Claimed_at -> "claimed_at"
  | Started_at -> "started_at"
  | Submitted_at -> "submitted_at"
  | Verification_id -> "verification_id"
  | Completed_at -> "completed_at"
  | Notes -> "notes"
  | Cancelled_by -> "cancelled_by"
  | Cancelled_at -> "cancelled_at"
  | Reason -> "reason"
  | Updated_at -> "updated_at"
  | Goal_id -> "goal_id"
  | Detail_level -> "detail_level"
  | Description_revision -> "description_revision"
  | Unanswered_rejection -> "unanswered_rejection"

let all =
  [ Id
  ; Title
  ; Description
  ; Status
  ; Priority
  ; Files
  ; Created_at
  ; Created_by
  ; Predecessor_task_id
  ; Contract
  ; Execution_links
  ; Handoff_context
  ; Cycle_count
  ; Assignee
  ; Claimed_at
  ; Started_at
  ; Submitted_at
  ; Verification_id
  ; Completed_at
  ; Notes
  ; Cancelled_by
  ; Cancelled_at
  ; Reason
  ; Updated_at
  ; Goal_id
  ; Detail_level
  ; Description_revision
  ; Unanswered_rejection
  ]

(* The names are indexed from [all] once, so [to_string] is the only place
   that spells a key. The table is not written after this. *)
let by_name =
  let table = Hashtbl.create 64 in
  List.iter (fun key -> Hashtbl.replace table (to_string key) key) all;
  table

let of_string name = Hashtbl.find_opt by_name name
