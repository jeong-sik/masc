type pending =
  { writes : (int * (unit -> unit)) Queue.t
    (* each with its place in the order of [add] calls *)
  ; mutable added : int
  ; writing : Eio.Mutex.t  (* held by the fiber that is running writes *)
  }

(* One list per transcript, kept once made: there is one per Keeper. *)
let lists : (string, pending) Hashtbl.t = Hashtbl.create 8

(* Guards [lists] and each list's [writes] and [added]. Nothing suspends while
   it is held. *)
let lists_mutex = Stdlib.Mutex.create ()

let transcript ~base_path ~keeper_name =
  Keeper_chat_store.chat_path ~base_dir:base_path ~keeper_name
;;

let add ~base_path ~keeper_name write =
  let key = transcript ~base_path ~keeper_name in
  Stdlib.Mutex.protect lists_mutex (fun () ->
    let pending =
      match Hashtbl.find_opt lists key with
      | Some pending -> pending
      | None ->
        let pending =
          { writes = Queue.create (); added = 0; writing = Eio.Mutex.create () }
        in
        Hashtbl.add lists key pending;
        pending
    in
    pending.added <- pending.added + 1;
    Queue.push (pending.added, write) pending.writes)
;;

let take_through pending ~last =
  Stdlib.Mutex.protect lists_mutex (fun () ->
    match Queue.peek_opt pending.writes with
    | Some (place, write) when place <= last ->
      ignore (Queue.pop pending.writes : int * (unit -> unit));
      Some write
    | Some _ | None -> None)
;;

let rec run_through pending ~last =
  match take_through pending ~last with
  | Some write ->
    (* A write in progress is not cut short. Between writes the caller can be
       cancelled, and what it has not taken stays listed. *)
    Eio.Cancel.protect write;
    Eio.Fiber.check ();
    run_through pending ~last
  | None -> ()
;;

let write_pending ~base_path ~keeper_name =
  let key = transcript ~base_path ~keeper_name in
  let found =
    Stdlib.Mutex.protect lists_mutex (fun () ->
      Option.map
        (fun pending -> pending, pending.added)
        (Hashtbl.find_opt lists key))
  in
  match found with
  (* No passive message reached this Keeper in this process. *)
  | None -> ()
  | Some (pending, last) ->
    Eio.Mutex.lock pending.writing;
    Fun.protect
      ~finally:(fun () -> Eio.Mutex.unlock pending.writing)
      (fun () -> run_through pending ~last)
;;
