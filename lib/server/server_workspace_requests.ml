(* The descriptor context came from the writing fiber. Resolve current Goal
   links only on the observation path. A failed index read is not a goalless Task. *)
let receipt_json ~goals (receipt : Keeper_workspace_trace.receipt) : Yojson.Safe.t =
  let tool, task, links =
    match receipt.call with
    | None -> `Null, `Null, `Null
    | Some { tool; task = None; _ } -> `String tool, `Null, `Null
    | Some { tool; task = Some id; _ } ->
      let task_id = Keeper_id.Task_id.to_string id in
      `String tool, `String task_id, goals task_id
  in
  let turn_kind = match Option.bind receipt.call (fun call -> call.turn_kind) with
    | Some kind -> `String (Turn_record.turn_kind_to_string kind)
    | None -> `Null
  in
  `Assoc ["at", `Float receipt.at; "tool", tool; "turn_kind", turn_kind;
          "task_id", task; "goal_ids", links]
;;

let project ~base_path ~endpoint (input : Yojson.Safe.t) : Yojson.Safe.t =
  let ssh = Option.map (fun endpoint ->
    Keeper_sandbox_ssh.openssh_configuration ~base_path ~endpoint ()) endpoint in
  let config = lazy (Workspace.default_config base_path) in
  let known = Hashtbl.create 4 in
  let goals task_id =
    match Hashtbl.find_opt known task_id with
    | Some value -> value
    | None ->
      let value =
        match Workspace_goal_index.task_goals_authoritative_r (Lazy.force config) ~task_id with
        | Error _ -> `Null
        | Ok ids -> `List (List.map (fun id -> `String id) ids)
      in
      Hashtbl.add known task_id value;
      value
  in
  let guest (row : Yojson.Safe.t) =
    match row with
    | `Assoc fields ->
      let field key = List.assoc_opt key fields in
      let public = List.remove_assoc "tickets" (List.remove_assoc "last_ticket" fields) in
      (match ssh, field "state", field "generation", field "keeper", field "tickets" with
       | Some endpoint, Some (`String "running"), Some (`String _), Some (`String keeper_name),
         Some (`List active) ->
         let known_ticket = function
           | `String ticket ->
             Keeper_sandbox_remote.workspace_dispatch ~keeper_name ~base_path endpoint ~ticket
             |> Option.map (receipt_json ~goals)
           | _ -> None
         in
         let requests = List.filter_map known_ticket active in
         let previous =
           match field "last_ticket" with
           | Some ticket when not (List.mem ticket active) ->
             Option.value (known_ticket ticket) ~default:`Null
           | Some _ | None -> `Null
         in
         `Assoc (("requests", `List requests) :: ("last_request", previous) :: public)
       | _ -> `Assoc public)
    | _ -> row
  in
  let usage (value : Yojson.Safe.t) =
    match value with
    | `Assoc fields ->
      `Assoc (List.map (function
        | "guests", `List rows -> "guests", `List (List.map guest rows)
        | other -> other) fields)
    | _ -> value
  in
  match input with
  | `Assoc fields ->
    `Assoc (List.map (function
      | "usage", metrics -> "usage", usage metrics
      | other -> other) fields)
  | _ -> input
;;
