module Laws = Workspace_lease_line_laws

type turn = int

let next_turn = Atomic.make 0
let new_turn () = Atomic.fetch_and_add next_turn 1
let turn_number turn = turn

(* One state for the lines of all leases: fibers that wait for each other do
   it through more than one of them. [mutex] is held for one decision, never
   while a fiber waits or works. *)
let mutex = Stdlib.Mutex.create ()
let lines : (string, unit Eio.Promise.u) Laws.lines ref = ref Laws.nobody

let decide step =
  Stdlib.Mutex.protect mutex (fun () ->
    let answer, after = step !lines in
    lines := after;
    answer)
;;

let leave ~name turn =
  match decide (Laws.leave String.equal turn name) with
  | Some next -> Eio.Promise.resolve next.Laws.wake ()
  | None -> ()
;;

let run ~name turn work =
  let give_back () = leave ~name turn in
  Fun.protect ~finally:give_back (fun () -> work ~give_back)
;;

let with_turn ~name ~holding turn work =
  let called, call = Eio.Promise.create () in
  match decide (Laws.ask String.equal turn holding name call) with
  | Laws.Refused -> None
  | Laws.Taken -> Some (run ~name turn work)
  | Laws.Stands ->
    (match Eio.Promise.await called with
     | () -> ()
     | exception exn ->
       (* The turn may have come in the step that cancelled the wait. Leaving
          hands it on then, and only leaves the line otherwise. *)
       let backtrace = Printexc.get_raw_backtrace () in
       leave ~name turn;
       Printexc.raise_with_backtrace exn backtrace);
    Some (run ~name turn work)
;;

let try_with_turn ~name turn work =
  let taken =
    decide (fun before ->
      match Laws.ask_without_waiting String.equal turn name before with
      | Some after -> true, after
      | None -> false, before)
  in
  if taken then Some (run ~name turn work) else None
;;

module For_testing = struct
  let standing ~name =
    decide (fun now ->
      let waiting = List.filter (fun w -> String.equal w.Laws.wants name) now.Laws.standing in
      List.length waiting, now)
  ;;
end
