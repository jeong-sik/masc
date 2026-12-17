type t = Tasks | Tasks_summary | Assigned of string

let of_query ~view ~assignee =
  match view with
  | Some "tasks" -> Some (match assignee with None -> Tasks | Some name -> Assigned name)
  | Some "tasks_summary" -> Some (match assignee with None -> Tasks_summary | Some name -> Assigned name)
  | _ -> None

module Key = Shared_types.Task_row_key

let keep_fields keep = function
  | `Assoc fields -> `Assoc (List.filter (fun (key, _) -> keep key) fields)
  | other -> other

(* A name that is not a Task row key is not kept: a view carries only the
   keys it decided about. *)
let keep_task_fields keep row =
  keep_fields
    (fun name ->
       match Key.of_string name with
       | Some key -> keep key
       | None -> false)
    row

(* What a Keeper's page shows of a Task it holds. Every key is decided here,
   so a new one does not reach a view, or stay out of it, by default. *)
let linked_field : Key.t -> bool = function
  | Id | Title | Status | Assignee | Priority | Goal_id | Updated_at -> true
  | Description
  | Files
  | Created_at
  | Created_by
  | Predecessor_task_id
  | Contract
  | Execution_links
  | Handoff_context
  | Cycle_count
  | Flaw_rejections
  | Claimed_at
  | Started_at
  | Submitted_at
  | Verification_id
  | Completed_at
  | Notes
  | Cancelled_by
  | Cancelled_at
  | Reason
  | Detail_level
  | Description_revision
  | Unanswered_rejection -> false

(* Compact projection for shell notifications: keeps verdict/status metadata
   including [Unanswered_rejection] while dropping large [Description] and
   [Handoff_context] bodies. *)
let summary_field : Key.t -> bool = function
  | Id | Title | Status | Assignee | Priority | Goal_id | Updated_at
  | Unanswered_rejection -> true
  | Description
  | Files
  | Created_at
  | Created_by
  | Predecessor_task_id
  | Contract
  | Execution_links
  | Handoff_context
  | Cycle_count
  | Flaw_rejections
  | Claimed_at
  | Started_at
  | Submitted_at
  | Verification_id
  | Completed_at
  | Notes
  | Cancelled_by
  | Cancelled_at
  | Reason
  | Detail_level
  | Description_revision -> false

let task_field : Key.t -> bool = function
  | Id | Title | Status | Assignee | Priority | Goal_id | Updated_at -> true
  | Description | Created_at | Verification_id | Cancelled_by | Reason
  | Unanswered_rejection | Handoff_context -> true
  | Claimed_at | Started_at | Submitted_at | Completed_at | Notes | Cancelled_at
  | Files
  | Created_by
  | Predecessor_task_id
  | Contract
  | Execution_links
  | Cycle_count
  | Flaw_rejections
  | Detail_level
  | Description_revision -> false

(* The linked-task reader compares JS trim() of the stored assignee to the
   selected name. Keep old padded assignments visible, including Unicode space. *)
let assigned_to name row =
  match row with
  | `Assoc fields ->
    (match List.assoc_opt (Key.to_string Assignee) fields with
     | Some (`String stored) when String.length name > 0 ->
       String.equal name stored ||
       (String.length stored > String.length name &&
        let rec bounds offset first stop =
          if offset = String.length stored then
            stop - first = String.length name && String.sub stored first (stop - first) = name
          else
            let decoded = String.get_utf_8_uchar stored offset in
            let uchar = Uchar.utf_decode_uchar decoded in
            let next = offset + Uchar.utf_decode_length decoded in
            let scalar = Uchar.to_int uchar in
            if scalar = 0xfeff || (scalar <> 0x85 && Uucp.White.is_white_space uchar)
            then bounds next first stop
            else bounds next (min first offset) next
        in bounds 0 (String.length stored) 0)
     | _ -> false)
  | _ -> false

let project view = function
  | `Assoc fields as source ->
    (match List.assoc_opt "tasks" fields with
     | Some (`List rows) ->
       let tasks = match view with
         | Assigned keeper -> List.filter_map (fun row ->
             if assigned_to keeper row then Some (keep_task_fields linked_field row) else None) rows
         | Tasks_summary -> List.map (keep_task_fields summary_field) rows
         | Tasks -> List.map (keep_task_fields task_field) rows in
       `Assoc (List.filter_map (function
         | "tasks", _ -> Some ("tasks", `List tasks)
         | ("task_counts" | "projection_diagnostics" | "observer_instance_id"
           | "execution_publication_epoch" | "execution_publication_generation"
           | "dashboard_surface" | "source" | "generated_at_iso" | "query"
           | "cache" | "retention" | "error" | "status"), _ as field -> Some field
         | _ -> None) fields)
     | _ -> source)
  | other -> other
