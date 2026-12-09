type queued =
  { config : Workspace_utils_backend_setup.config
  ; observation : Workspace_hooks.task_observation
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
        Some (key, queue)))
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

(* Everything left in the queue, which is removed with it. A move committed
   after this starts a new queue, and its commit empties it. *)
let take_rest key queue =
  Stdlib.Mutex.protect queues_mutex (fun () ->
    let rest = List.of_seq (Stdlib.Queue.to_seq queue.pending) in
    Stdlib.Queue.clear queue.pending;
    remove_if_bound key queue;
    rest)
;;

let log_move observation ~what ~detail =
  match observation with
  | Workspace_hooks.Task_moved { task_id; agent_name; action; _ } ->
    Log.TaskState.error
      "task %s committed but %s task_id=%s agent=%s detail=%s"
      (Masc_domain.task_action_to_string action)
      what
      task_id
      agent_name
      detail
;;

let log_observer_failure observation failure =
  log_move observation ~what:"its observer failed" ~detail:(Printexc.to_string failure)
;;

let log_cut_off observation cancellation =
  log_move
    observation
    ~what:"it was not observed: the fiber observing it was cancelled"
    ~detail:(Printexc.to_string cancellation)
;;

(* How a fiber left the queues it started emptying. [Cut_off] carries the
   fiber's own cancellation; every move it had not observed was logged. *)
type emptied =
  | Emptied
  | Cut_off of exn

let cut_off cancellation (key, queue) =
  List.iter (fun item -> log_cut_off item.observation cancellation) (take_rest key queue)
;;

(* [Some cancellation] when the calling fiber is cancelled. *)
let own_cancellation () =
  match Eio.Fiber.check () with
  | () -> None
  | exception (Eio.Cancel.Cancelled _ as cancellation) -> Some cancellation
;;

let empty_queue (key, queue) =
  let rec loop () =
    match next key queue with
    | None -> Emptied
    | Some item ->
      (match (Atomic.get Workspace_hooks.observe_task_fn) item.config item.observation with
       | () -> loop ()
       | exception (Eio.Cancel.Cancelled _ as raised) ->
         (match own_cancellation () with
          | None ->
            (* This fiber is not cancelled: the observer raised it for its
               own reasons, and it is that observer's failure. *)
            log_observer_failure item.observation raised;
            loop ()
          | Some cancellation ->
            log_cut_off item.observation cancellation;
            cut_off cancellation (key, queue);
            Cut_off cancellation)
       | exception failure ->
         log_observer_failure item.observation failure;
         loop ())
  in
  loop ()
;;

let empty_queues started =
  let rec loop = function
    | [] -> Emptied
    | started :: rest ->
      (match empty_queue started with
       | Emptied -> loop rest
       | Cut_off cancellation ->
         List.iter (cut_off cancellation) rest;
         Cut_off cancellation)
  in
  loop started
;;

let empty_inline started =
  match empty_queues started with
  | Emptied -> ()
  | Cut_off cancellation -> raise cancellation
;;

(* The queues this commit started emptying are emptied in a fiber of the
   server's root switch: on its own domain a fiber forked there, on another
   domain a task the owner domain runs, which its release still runs when the
   switch ends. The committing fiber waits for it; when that fiber is
   cancelled it stops waiting and the emptying goes on. With no live root
   switch, as in a test or a command run without the server, the committing
   fiber empties them itself. *)
let empty_off_the_committer started =
  match Eio_context.get_owner_root_switch_opt () with
  | Some sw ->
    (match Eio.Promise.await (Eio.Fiber.fork_promise ~sw (fun () -> empty_queues started)) with
     | Ok (Emptied | Cut_off _) -> ()
     (* [empty_queues] raises nothing, so the switch refused the fiber: it
        is finishing. *)
     | Error _ -> empty_inline started)
  | None ->
    (match Eio_context.owner_post (), Eio_context.get_root_switch_opt () with
     | Some _, Some _ ->
       (* Another domain, and the root switch is live. *)
       (match Eio_context.run_on_owner_domain (fun () -> empty_queues started) with
        | Emptied | Cut_off _ -> ())
     | Some _, None | None, (Some _ | None) -> empty_inline started)
;;

let first_appearances keys =
  List.fold_left (fun seen key -> if List.mem key seen then seen else key :: seen) [] keys
  |> List.rev
;;

let with_backlog_lock config commit =
  let lock_path = Workspace_backlog.backlog_lock_path config in
  let recorded = ref [] in
  let record observation =
    let key = lock_path, task_id observation in
    enqueue key { config; observation };
    recorded := key :: !recorded
  in
  let observe_recorded () =
    match List.filter_map start_emptying (first_appearances (List.rev !recorded)) with
    | [] -> ()
    | started -> empty_off_the_committer started
  in
  match Workspace_utils_ops.with_file_lock_r config lock_path (fun () -> commit ~record) with
  | committed ->
    observe_recorded ();
    Result.join committed
  | exception raised ->
    let backtrace = Printexc.get_raw_backtrace () in
    observe_recorded ();
    Printexc.raise_with_backtrace raised backtrace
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
