type queued =
  { publish : unit -> unit
  ; observation : Workspace_hooks.task_observation
  ; settle : unit Eio.Promise.u
      (** Resolved once the move is observed, or logged as not observed. *)
  }

type queue =
  { pending : queued Stdlib.Queue.t
  ; mutable emptying : bool
  }

(* One queue per backlog lock and Task id, the lock named as
   [Workspace_utils_ops.with_named_file_lock_r] names it. A queue stays in the table while
   it holds observations or a fiber is emptying it; the fiber that finds it
   empty removes it, and a later move of the Task starts a new one. Every read
   and write of the table and of a queue holds [queues_mutex], and nothing
   yields while holding it. The table holds one queue for each Task being
   observed, and no guess at that number belongs here. *)
let queues : (string * string, queue) Hashtbl.t = Hashtbl.create 0
let queues_mutex = Stdlib.Mutex.create ()

let key_equal (lock_a, task_a) (lock_b, task_b) =
  String.equal lock_a lock_b && String.equal task_a task_b
;;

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

(* Each item is taken from its queue once, by [next] or [take_rest], and
   settled once after that. *)
let settle item = Eio.Promise.resolve item.settle ()

(* How a fiber left the queues it started emptying. [Cut_off] carries the
   fiber's own cancellation; every move it had not observed was logged and
   settled. *)
type emptied =
  | Emptied
  | Cut_off of exn

let cut_off cancellation (key, queue) =
  List.iter
    (fun item ->
       log_cut_off item.observation cancellation;
       settle item)
    (take_rest key queue)
;;

(* [Some cancellation] when the caller is a cancelled fiber. A caller outside
   any Eio fiber has no cancellation. *)
let own_cancellation context =
  match context with
  | Eio_guard.Non_eio -> None
  | Eio_guard.Eio_fiber ->
    (match Eio.Fiber.check () with
     | () -> None
     | exception (Eio.Cancel.Cancelled _ as cancellation) -> Some cancellation)
;;

let empty_queue context (key, queue) =
  let rec loop () =
    match next key queue with
    | None -> Emptied
    | Some item ->
      (match item.publish () with
       | () ->
         settle item;
         loop ()
       | exception (Eio.Cancel.Cancelled _ as raised) ->
         (match own_cancellation context with
          | None ->
            (* The caller is not cancelled: the observer raised it for its
               own reasons, and it is that observer's failure. *)
            log_observer_failure item.observation raised;
            settle item;
            loop ()
          | Some cancellation ->
            log_cut_off item.observation cancellation;
            settle item;
            cut_off cancellation (key, queue);
            Cut_off cancellation)
       | exception failure ->
         log_observer_failure item.observation failure;
         settle item;
         loop ())
  in
  loop ()
;;

(* Empties [started] in the calling fiber or thread, to the end. *)
let empty_here started =
  let context = Eio_guard.execution_context () in
  let rec loop = function
    | [] -> Emptied
    | started :: rest ->
      (match empty_queue context started with
       | Emptied -> loop rest
       | Cut_off cancellation ->
         List.iter (cut_off cancellation) rest;
         Cut_off cancellation)
  in
  loop started
;;

(* In a fiber: a fiber of the server's root switch empties [started] when
   the caller is on the switch's owner domain and the switch takes fibers.
   Otherwise the calling fiber empties them. *)
let fork_on_root_or_empty_here started =
  match Eio_context.get_owner_root_switch_opt () with
  | Some sw ->
    Eio.Fiber.fork ~sw (fun () ->
      match empty_here started with
      | Emptied | Cut_off _ -> ());
    Emptied
  | None -> empty_here started
;;

(* Hands the queues a commit started emptying to the server's root switch:
   forked on its owner domain, or sent there from another domain, which
   [Eio_context.run_on_owner_domain] runs even as the switch stops. With no
   live root switch, or outside any Eio fiber, the caller empties them. The
   result is the caller's own: a cut-off met on the owner domain for a
   caller on another domain is not that caller's cancellation. *)
let hand_off started =
  match Eio_guard.execution_context () with
  | Eio_guard.Non_eio -> empty_here started
  | Eio_guard.Eio_fiber ->
    (match Eio_context.owner_post (), Eio_context.get_root_switch_opt () with
     | Some _, Some _ ->
       (match Eio_context.run_on_owner_domain (fun () -> fork_on_root_or_empty_here started) with
        | Emptied | Cut_off _ -> Emptied)
     | Some _, None | None, (Some _ | None) -> fork_on_root_or_empty_here started)
;;

let first_appearances keys =
  List.fold_left
    (fun seen key -> if List.exists (key_equal key) seen then seen else key :: seen)
    []
    keys
  |> List.rev
;;

let stage_input ?verification_history config (backlog : Masc_domain.backlog) observation =
  match (Atomic.get Workspace_hooks.prepare_patchbay_task_source_fn) config observation with
  | None -> backlog, None
  | Some (intent, committed) ->
      let intent =
        match verification_history with
        | Some (id, history) when Patchbay_task_input.verification_id intent = Some id ->
          { intent with verification_history = Some history }
        | _ -> intent
      in
      let patchbay_task_inputs, row = Patchbay_task_input.record
          ~sequence:(backlog.version + 1) intent backlog.patchbay_task_inputs in
      { backlog with patchbay_task_inputs }, Some (fun () -> committed row)

let stage_inputs ?verification_history config backlog observations =
  let backlog, callbacks = List.fold_left (fun (backlog, callbacks) observation ->
    let backlog, committed = stage_input ?verification_history config backlog observation in
    backlog, Option.fold ~none:callbacks ~some:(fun notify -> notify :: callbacks) committed)
    (backlog, []) observations in
  match callbacks with
  | [] -> backlog, None
  | _ :: _ -> backlog, Some (fun () -> List.iter (fun notify -> notify ()) (List.rev callbacks))

let stage_source ?verification_history config backlog observation =
  stage_input ?verification_history config backlog (Workspace_hooks.Transition observation)

let stage_sources config backlog observations =
  stage_inputs config backlog (List.map (fun move -> Workspace_hooks.Transition move) observations)

let with_backlog_lock config commit =
  let lock_path = Workspace_backlog.backlog_lock_path config in
  let recorded = ref [] in
  let record ~lock_name observation =
    let key = lock_name, task_id observation in
    let settled, settle = Eio.Promise.create () in
    let publish = Workspace_hooks.prepare_task_observation config observation in
    enqueue key { publish; observation; settle };
    recorded := (key, settled) :: !recorded
  in
  (* Hands off the queues this commit starts emptying. [~wait] waits until
     each move this commit recorded in them is settled; moves queued after
     them are not waited for. *)
  let observe_recorded ~wait =
    let recorded = List.rev !recorded in
    match List.filter_map start_emptying (first_appearances (List.map fst recorded)) with
    | [] -> ()
    | started ->
      let emptied = hand_off started in
      if wait
      then (
        match emptied with
        | Cut_off cancellation -> raise cancellation
        | Emptied ->
          List.iter
            (fun (key, settled) ->
               if List.exists (fun (started_key, _) -> key_equal key started_key) started
               then Eio.Promise.await settled)
            recorded)
  in
  match
    Workspace_utils_ops.with_named_file_lock_r config lock_path (fun ~lock_name ->
      commit ~record:(record ~lock_name))
  with
  | committed ->
    observe_recorded ~wait:true;
    Result.join committed
  | exception raised ->
    let backtrace = Printexc.get_raw_backtrace () in
    observe_recorded ~wait:false;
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
  Agent_core_sha256.hex (Yojson.Safe.to_string content)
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
