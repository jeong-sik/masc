type t =
  { result : (unit, string) result Eio.Promise.t
  ; resolve : (unit, string) result Eio.Promise.u
  ; committing : bool Atomic.t
  }

let create () =
  let result, resolve = Eio.Promise.create () in
  { result; resolve; committing = Atomic.make false }
;;

let settle t result = ignore (Eio.Promise.try_resolve t.resolve result : bool)

let commit t write =
  Atomic.set t.committing true;
  Eio.Cancel.protect (fun () ->
    match write () with
    | result -> settle t result
    | exception exn ->
      let bt = Printexc.get_raw_backtrace () in
      (* [await] waits for this result under protection, so every way out of
         [write] settles. *)
      settle t (Error (Printexc.to_string exn));
      Printexc.raise_with_backtrace exn bt)
;;

let await t =
  match Eio.Promise.await t.result with
  | result -> result
  | exception (Eio.Cancel.Cancelled _ as exn) ->
    let bt = Printexc.get_raw_backtrace () in
    let settled =
      if Atomic.get t.committing
      then Some (Eio.Cancel.protect (fun () -> Eio.Promise.await t.result))
      else Eio.Promise.peek t.result
    in
    (match settled with
     | Some (Ok () as delivered) -> delivered
     | Some (Error _) | None -> Printexc.raise_with_backtrace exn bt)
;;
