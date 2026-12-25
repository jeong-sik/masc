type t =
  { withdrawn : bool Atomic.t
  ; waits_end : unit Eio.Promise.t
  ; end_waits : unit Eio.Promise.u
  ; over : bool Atomic.t
  }

let key : t Eio.Fiber.key = Eio.Fiber.create_key ()

let create () =
  let waits_end, end_waits = Eio.Promise.create () in
  { withdrawn = Atomic.make false; waits_end; end_waits; over = Atomic.make false }
;;

let is_withdrawn call = Atomic.get call.withdrawn
let can_be_withdrawn call = not (Atomic.get call.over || is_withdrawn call)

let withdraw call =
  Atomic.set call.withdrawn true;
  if not (Atomic.get call.over)
  then ignore (Eio.Promise.try_resolve call.end_waits () : bool)
;;

let during call handle =
  Fun.protect
    ~finally:(fun () -> Atomic.set call.over true)
    (fun () ->
       match Eio_guard.execution_context () with
       | Eio_guard.Non_eio -> handle ()
       | Eio_guard.Eio_fiber -> Eio.Fiber.with_binding key call handle)
;;

(* A fiber forked by a call can outlive it, as the lane of a Keeper that the call
   started does. *)
let current () =
  match Eio_guard.execution_context () with
  | Eio_guard.Non_eio -> None
  | Eio_guard.Eio_fiber ->
    (match Eio.Fiber.get key with
     | Some call when not (Atomic.get call.over) -> Some call
     | Some _ | None -> None)
;;

let wait run =
  match current () with
  | None -> Some (run ())
  | Some call when is_withdrawn call -> None
  | Some call ->
    let answer =
      Eio.Fiber.first
        (fun () ->
           Eio.Promise.await call.waits_end;
           None)
        (fun () -> Some (run ()))
    in
    (* Both can end before this fiber goes on. *)
    if Eio.Promise.is_resolved call.waits_end then None else answer
;;

let withdrawn_when gone run =
  match current () with
  | None -> run ()
  | Some call ->
    Eio.Fiber.first
      (fun () ->
         gone ();
         withdraw call;
         Eio.Fiber.await_cancel ())
      run
;;

let start run =
  match current () with
  | Some call when is_withdrawn call -> None
  | Some _ | None -> Some (run ())
;;

let unless_withdrawn follow =
  match current () with
  | None -> follow
  | Some call -> fun () -> if not (is_withdrawn call) then follow ()
;;
