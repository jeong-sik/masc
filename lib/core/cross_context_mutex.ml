module Context = Fs_compat_internal.Execution_context

(* Most path locks have a single user before the registry drops them.
   Allocate the two ways to wait only on contention. [state_mu] protects
   publication and [locked], never a caller, Eio yield, or broadcast. *)
type waiters =
  { os_cond : Stdlib.Condition.t
  ; eio_cond : Eio.Condition.t
  }

type t =
  { state_mu : Stdlib.Mutex.t
  ; mutable locked : bool
  ; mutable waiters : waiters option
  }

let create () = { state_mu = Stdlib.Mutex.create (); locked = false; waiters = None }

(* Caller holds [state_mu]. Once published, neither queue is replaced. *)
let waiters_locked t =
  match t.waiters with
  | Some queues -> queues
  | None ->
      let queues =
        { os_cond = Stdlib.Condition.create (); eio_cond = Eio.Condition.create () }
      in
      t.waiters <- Some queues;
      queues

let try_acquire t =
  Stdlib.Mutex.lock t.state_mu;
  let acquired =
    if t.locked
    then false
    else (
      t.locked <- true;
      true)
  in
  Stdlib.Mutex.unlock t.state_mu;
  acquired
;;

let acquire_non_eio t =
  Stdlib.Mutex.protect t.state_mu (fun () ->
    while t.locked do
      Stdlib.Condition.wait (waiters_locked t).os_cond t.state_mu
    done;
    t.locked <- true)
;;

let acquire_eio t =
  let queues = Stdlib.Mutex.protect t.state_mu (fun () -> waiters_locked t) in
  (* [loop_no_mutex] registers before retrying. A release between the
     initial attempt and registration therefore needs no special signal. *)
  Eio.Condition.loop_no_mutex queues.eio_cond (fun () ->
    if try_acquire t then Some () else None)
;;

let release t =
  Stdlib.Mutex.lock t.state_mu;
  t.locked <- false;
  let waiters = t.waiters in
  Option.iter (fun q -> Stdlib.Condition.signal q.os_cond) waiters;
  Stdlib.Mutex.unlock t.state_mu;
  Option.iter (fun q -> Eio.Condition.broadcast q.eio_cond) waiters
;;

let wait t = function
  | Context.Non_eio -> acquire_non_eio t
  | Context.Eio_fiber -> acquire_eio t
;;

let with_lock t f =
  if not (try_acquire t) then wait t (Context.current ());
  Fun.protect ~finally:(fun () -> release t) f
;;

let with_durable_lock t f =
  let context = Context.current () in
  if not (try_acquire t) then wait t context;
  let run_locked () = Fun.protect ~finally:(fun () -> release t) f in
  match context with
  | Context.Non_eio -> run_locked ()
  | Context.Eio_fiber -> Eio.Cancel.protect run_locked
;;

let try_with_lock t f =
  if try_acquire t
  then Some (Fun.protect ~finally:(fun () -> release t) f)
  else None
;;

(* [holds] is set in the same scheduler step as the acquisition, with no
   suspension between the two, so it is the truth about the lock whatever
   [Eio.Fiber.first] reports: the waiting fiber may acquire after
   [stop_waiting] has already returned, and a cancelled caller raises even
   though the waiting fiber acquired. [give_back] clears it in the step in
   which it releases, so the lock is released once, by whichever comes first:
   [give_back] or the end of [f]. *)
let with_lock_until t ~stop_waiting f =
  let holds = ref (try_acquire t) in
  if not !holds
  then (
    match
      Eio.Fiber.first
        (fun () ->
           acquire_eio t;
           holds := true)
        stop_waiting
    with
    | () -> ()
    | exception exn ->
      let backtrace = Printexc.get_raw_backtrace () in
      if !holds then release t;
      Printexc.raise_with_backtrace exn backtrace);
  if !holds
  then (
    let give_back () =
      if !holds
      then (
        holds := false;
        release t)
    in
    Some (Fun.protect ~finally:give_back (fun () -> f ~give_back)))
  else None
;;
