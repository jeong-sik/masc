type 'a t =
  { sw : Eio.Switch.t
  ; pending : (string, ('a, exn) result Eio.Promise.t) Hashtbl.t
  ; lock : Eio.Mutex.t
  }

let create ~sw = { sw; pending = Hashtbl.create 0; lock = Eio.Mutex.create () }

let read { sw; pending; lock } ~key fetch =
  let locked f = Eio.Mutex.use_rw ~protect:true lock f in
  let lookup () =
    let finally () =
      Eio.Cancel.protect (fun () -> locked (fun () -> Hashtbl.remove pending key))
    in
    Fun.protect ~finally @@ fun () ->
    (* Let the caller publish the promise before starting the Web API call. *)
    Eio.Fiber.yield ();
    fetch ()
  in
  Eio.Switch.check sw;
  let answer =
    locked (fun () ->
      match Hashtbl.find_opt pending key with
      | Some answer -> answer
      | None ->
        let answer = Eio.Fiber.fork_promise ~sw lookup in
        Hashtbl.add pending key answer;
        answer)
  in
  Eio.Promise.await_exn answer
;;
