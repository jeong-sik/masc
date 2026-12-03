(** Link the current Task to the execution observed at turn completion. *)
module Tasks = Map.Make (struct
    type t = string * string
    let compare = compare
  end)

(* Avoid locking and reading the backlog on every turn. A task can move
   between Keepers, and different workspaces reuse task numbers. Cache only
   the last successful link per workspace/task, including the direct owner. *)
type cache =
  { entries : (string * string option) Tasks.t
  ; order : Tasks.key list
  ; size : int
  }

let cache = Atomic.make { entries = Tasks.empty; order = []; size = 0 }
let capacity = 4096

let rec remember key value =
  let old = Atomic.get cache in
  let next =
    if Tasks.mem key old.entries
    then { old with entries = Tasks.add key value old.entries }
    else
      let entries, order, size =
        if old.size < capacity then old.entries, old.order, old.size + 1
        else match List.rev old.order with
          | oldest :: rest -> Tasks.remove oldest old.entries, List.rev rest, old.size
          | [] -> old.entries, [], old.size + 1
      in
      { entries = Tasks.add key value entries; order = key :: order; size }
  in
  if not (Atomic.compare_and_set cache old next) then remember key value

let run ~(config : Workspace.config) ~keeper_name ~trace_id ~task_id ~execution_scope =
  match task_id with
  | None -> ()
  | Some task_id ->
    let task_id = Keeper_id.Task_id.to_string task_id in
    let session_id = Keeper_id.Trace_id.to_string trace_id in
    let operation_id = Option.bind execution_scope Keeper_execution_scope_id.direct_operation_id
                       |> Option.map Keeper_operation_id.to_string in
    let key = config.base_path, task_id in
    let recorded =
      match Tasks.find_opt key (Atomic.get cache).entries with
      | Some (session, operation) ->
        String.equal session_id session && (Option.is_none operation_id || operation_id = operation)
      | None -> false
    in
    if not recorded then
      let result =
        try Workspace.link_task_execution_artifacts_r config ~task_id ~session_id ?operation_id ()
        with
        | Eio.Cancel.Cancelled _ as exn -> raise exn
        | exn -> Error (Masc_domain.System (Masc_domain.System_error.IoError (Printexc.to_string exn)))
      in
      match result with
      | Ok _ -> remember key (session_id, operation_id)
      | Error err ->
        Log.Keeper.warn ~keeper_name "link_task_execution_artifacts failed for task=%s: %s"
          task_id (Masc_domain.masc_error_to_string err)
