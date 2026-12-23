exception Stopped

type t =
  { cancel : unit -> unit
  ; finished : unit Eio.Promise.t
  }

type body = sw:Eio.Switch.t -> is_stopped:(unit -> bool) -> unit

let cancel t = t.cancel ()
let await t = Eio.Promise.await t.finished

let with_lifecycle_lock mutex f =
  if Eio_guard.is_eio_fiber () then Eio.Mutex.use_ro mutex f else f ()
;;

let run_body ~is_stopped ~cancel_fn (body : body) =
  Eio.Switch.run (fun sw ->
    Eio.Switch.on_release sw (fun () -> Atomic.set cancel_fn None);
    Atomic.set cancel_fn
      (Some
         (fun () ->
            match Eio.Switch.get_error sw with
            | Some _ -> ()
            | None -> Eio.Switch.fail sw Stopped));
    if is_stopped () then Eio.Switch.fail sw Stopped;
    (* Yield after wiring the child switch so hot-reload callers return
       immediately instead of waiting for opening network I/O. *)
    Eio.Fiber.yield ();
    if is_stopped () then Eio.Switch.fail sw Stopped else body ~sw ~is_stopped)
;;

let start ~sw ~register ~unregister ~on_stopped body =
  let stopped = Atomic.make false in
  let is_stopped () = Atomic.get stopped in
  let cancel_fn : (unit -> unit) option Atomic.t = Atomic.make None in
  let finished, resolve_finished = Eio.Promise.create () in
  let resolved = Atomic.make false in
  let cancel () =
    Atomic.set stopped true;
    match Atomic.exchange cancel_fn None with
    | Some fn -> fn ()
    | None -> ()
  in
  let fiber = { cancel; finished } in
  let release () =
    unregister fiber;
    if Atomic.compare_and_set resolved false true then
      Eio.Promise.resolve resolve_finished ()
  in
  register fiber;
  try
    Eio.Fiber.fork ~sw (fun () ->
      Fun.protect ~finally:release (fun () ->
        if not (is_stopped ()) then
          try run_body ~is_stopped ~cancel_fn body with
          | Stopped -> on_stopped ()
          | Eio.Exn.Multiple exns as multi
            when List.exists (fun (ex, _) -> ex == Stopped) exns ->
            if
              List.exists
                (fun (ex, _) ->
                   match ex with Eio.Cancel.Cancelled _ -> true | _ -> false)
                exns
            then raise multi
            else on_stopped ()))
  with
  | exn ->
    let bt = Printexc.get_raw_backtrace () in
    release ();
    Printexc.raise_with_backtrace exn bt
;;
