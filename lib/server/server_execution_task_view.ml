type t = Tasks | Assigned of string | Planning

let of_query ~view ~assignee =
  match view with
  | Some "tasks" -> Some (match assignee with None -> Tasks | Some name -> Assigned name)
  | Some "planning" -> Some Planning
  | _ -> None

let keep_fields keep = function
  | `Assoc fields -> `Assoc (List.filter (fun (key, _) -> keep key) fields)
  | other -> other

let linked_field = function
  | "id" | "title" | "status" | "assignee" | "priority" | "goal_id" | "updated_at" -> true
  | _ -> false

let task_field view = function
  | "task_status" | "description" | "created_at" | "verification_id" | "cancelled_by"
  | "reason" | "unanswered_rejection" -> true
  | "handoff_context" -> view = Tasks
  | "claimed_at" | "started_at" | "submitted_at" | "completed_at" | "notes"
  | "cancelled_at" -> view = Planning
  | key -> linked_field key

(* The linked-task reader compares JS trim() of the stored assignee to the
   selected name. Keep old padded assignments visible, including Unicode space. *)
let assigned_to name row =
  match row with
  | `Assoc fields ->
    (match List.assoc_opt "assignee" fields with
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

let keeper_row = function
  | `Assoc fields ->
    `Assoc (List.filter_map (function
      | ("name" | "sandbox_profile" | "total_turns" | "turn_count"), _ as field -> Some field
      | "meta", value -> Some ("meta", keep_fields (String.equal "sandbox_profile") value)
      | _ -> None) fields)
  | other -> other

let project view = function
  | `Assoc fields as source ->
    (match List.assoc_opt "tasks" fields with
     | Some (`List rows) ->
       let tasks = match view with
         | Assigned keeper -> List.filter_map (fun row ->
             if assigned_to keeper row then Some (keep_fields linked_field row) else None) rows
         | Tasks | Planning -> List.map (keep_fields (task_field view)) rows in
       `Assoc (List.filter_map (function
         | "tasks", _ -> Some ("tasks", `List tasks)
         | "keepers", `List rows when view = Planning ->
             Some ("keepers", `List (List.map keeper_row rows))
         | ("keepers" | "candle" | "candle_observation_sequence"), _ as field
             when view = Planning -> Some field
         | ("task_counts" | "projection_diagnostics" | "observer_instance_id"
           | "execution_publication_epoch" | "execution_publication_generation"
           | "dashboard_surface" | "source" | "generated_at_iso" | "query"
           | "cache" | "retention" | "error" | "status"), _ as field -> Some field
         | _ -> None) fields)
     | _ -> source)
  | other -> other
