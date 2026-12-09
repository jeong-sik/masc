type failure =
  { observation : Workspace_hooks.task_observation
  ; detail : string
  }

type queued =
  { config : Workspace_utils_backend_setup.config
  ; observation : Workspace_hooks.task_observation
  ; call : int
  }

type queue =
  { pending : queued Stdlib.Queue.t
  ; mutable emptying : bool
  }

(* One queue per backlog lock path and Task id. A queue stays in the table
   while it holds observations or a fiber is emptying it; the fiber that finds
   it empty removes it, and a later move of the Task starts a new one. Every
   read and write of the table and of a queue holds [queues_mutex], and
   nothing yields while holding it. *)
let queues : (string * string, queue) Hashtbl.t = Hashtbl.create 16
let queues_mutex = Stdlib.Mutex.create ()

(* Tells this call's own observations apart from those it empties for others. *)
let next_call = Atomic.make 0

let task_id = function
  | Workspace_hooks.Task_moved { task_id; _ } -> task_id
;;

let enqueue key item =
  Stdlib.Mutex.protect queues_mutex (fun () ->
    let queue =
      match Hashtbl.find_opt queues key with
      | Some queue -> queue
      | None ->
        let queue = { pending = Stdlib.Queue.create (); emptying = false } in
        Hashtbl.replace queues key queue;
        queue
    in
    Stdlib.Queue.push item queue.pending)
;;

(* The queue at [key] when no fiber is emptying it; the caller now is. *)
let start_emptying key =
  Stdlib.Mutex.protect queues_mutex (fun () ->
    match Hashtbl.find_opt queues key with
    | None -> None
    | Some queue ->
      if queue.emptying
      then None
      else (
        queue.emptying <- true;
        Some queue))
;;

(* Called with [queues_mutex] held. *)
let remove_if_bound key queue =
  match Hashtbl.find_opt queues key with
  | Some bound when bound == queue -> Hashtbl.remove queues key
  | Some _ | None -> ()
;;

let next key queue =
  Stdlib.Mutex.protect queues_mutex (fun () ->
    match Stdlib.Queue.take_opt queue.pending with
    | Some item -> Some item
    | None ->
      remove_if_bound key queue;
      None)
;;

(* A fiber that stops emptying a queue before it is empty leaves the rest to
   the next commit that moves the Task. *)
let stop_emptying key queue =
  Stdlib.Mutex.protect queues_mutex (fun () ->
    if Stdlib.Queue.is_empty queue.pending
    then remove_if_bound key queue
    else queue.emptying <- false)
;;

let log_failure ({ observation; detail } : failure) =
  match observation with
  | Workspace_hooks.Task_moved { task_id; agent_name; action; _ } ->
    Log.TaskState.error
      "task %s committed but its observer failed task_id=%s agent=%s detail=%s"
      (Masc_domain.task_action_to_string action)
      task_id
      agent_name
      detail
;;

type observed =
  | Observed
  | Observer_failed of failure
  | Observer_cancelled of exn

let observe item =
  match (Atomic.get Workspace_hooks.observe_task_fn) item.config item.observation with
  | () -> Observed
  | exception (Eio.Cancel.Cancelled _ as exn) -> Observer_cancelled exn
  | exception exn ->
    Observer_failed { observation = item.observation; detail = Printexc.to_string exn }
;;

(* Empties [queue] and returns the failures of [call]'s own observations.
   The queue may hold moves other commits left to this fiber and returned
   without, so a cancellation inside an observer is held back: the rest of
   the queue is emptied under [Eio.Cancel.protect], then the cancellation is
   raised. *)
let empty_queue ~call key queue =
  let rec loop ~held own_failures =
    match next key queue with
    | None -> held, List.rev own_failures
    | Some item ->
      (match observe item with
       | Observed -> loop ~held own_failures
       | Observer_failed failure ->
         log_failure failure;
         loop ~held (if item.call = call then failure :: own_failures else own_failures)
       | Observer_cancelled cancellation ->
         (match held with
          | None ->
            Eio.Cancel.protect (fun () -> loop ~held:(Some cancellation) own_failures)
          | Some _ ->
            (* Under [Eio.Cancel.protect] this fiber is not being cancelled;
               the observer raised it for its own reasons. *)
            log_failure
              { observation = item.observation; detail = Printexc.to_string cancellation };
            loop ~held own_failures))
  in
  match loop ~held:None [] with
  | None, own_failures -> own_failures
  | Some cancellation, _ -> raise cancellation
  | exception exn ->
    stop_emptying key queue;
    raise exn
;;

let first_appearances keys =
  List.fold_left (fun seen key -> if List.mem key seen then seen else key :: seen) [] keys
  |> List.rev
;;

let with_backlog_lock config commit =
  let call = Atomic.fetch_and_add next_call 1 in
  let lock_path = Workspace_backlog.backlog_lock_path config in
  let committed =
    Workspace_utils_ops.with_file_lock_r config lock_path (fun () ->
      match commit () with
      | Error _ as error -> error
      | Ok (value, observations) ->
        let keys =
          List.map
            (fun observation ->
               let key = lock_path, task_id observation in
               enqueue key ({ config; observation; call } : queued);
               key)
            observations
        in
        Ok (value, keys))
  in
  match committed with
  | Error _ as error -> error
  | Ok (Error _ as error) -> error
  | Ok (Ok (value, keys)) ->
    let failures =
      List.concat_map
        (fun key ->
           match start_emptying key with
           | None -> []
           | Some queue -> empty_queue ~call key queue)
        (first_appearances keys)
    in
    Ok (value, failures)
;;

(* What a handoff says, as one sha256 hex. [updated_at] and [updated_by] are
   left out: the task tools stamp a new [updated_at] on every call, so the same
   handoff sent again would never hash the same. The evidence refs are a set:
   they are sorted and their repeats dropped. Every field is named in the
   pattern, so a field added to the handoff has to be placed here (warning 9
   in the dev build). *)
let handoff_content_digest
      ({ summary
       ; reason
       ; next_step
       ; failure_mode
       ; evidence_refs
       ; updated_at = _
       ; updated_by = _
       } :
        Masc_domain.task_handoff_context)
  =
  let optional_field name = function
    | Some value -> [ name, `String value ]
    | None -> []
  in
  let content : Yojson.Safe.t =
    `Assoc
      ([ "summary", `String summary ]
       @ optional_field "reason" reason
       @ optional_field "next_step" next_step
       @ optional_field "failure_mode" failure_mode
       @ [ ( "evidence_refs"
           , `List
               (List.map
                  (fun evidence_ref -> `String evidence_ref)
                  (List.sort_uniq String.compare evidence_refs)) )
         ])
  in
  Agent_core_sha256.(digest_string (Yojson.Safe.to_string content) |> to_hex)
;;

let details_json = function
  | Workspace_hooks.Task_moved
      { from_status; to_status; notes; reason; handoff; duration_ms; authority; _ } ->
    let present name encode = function
      | Some value -> [ name, encode value ]
      | None -> []
    in
    let performer name status =
      present
        name
        (fun performer -> `String performer)
        (Masc_domain.task_performer_of_status status)
    in
    `Assoc
      ([ "from_status", `String (Masc_domain.task_status_to_string from_status)
       ; "to_status", `String (Masc_domain.task_status_to_string to_status)
       ]
       @ performer "from_performer" from_status
       @ performer "to_performer" to_status
       @ present "notes" (fun notes -> `String notes) notes
       @ present "reason" (fun reason -> `String reason) reason
       @ present
           "handoff_digest"
           (fun handoff -> `String (handoff_content_digest handoff))
           handoff
       @ present "duration_ms" (fun ms -> `Int ms) duration_ms
       @ present
           "authority"
           (fun authority -> `String (Masc_domain.completion_authority_actor authority))
           authority)
;;
