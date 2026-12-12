(* Reference counts include waiters. A cancelled waiter or the last holder
   drops its interest, so inactive Keepers do not populate the table forever.
   Only the directory of locks uses a system mutex. The protected work
   crosses SQLite worker threads and yielding outbox file operations. *)
let locks : (string, Cross_context_mutex.t * int) Hashtbl.t = Hashtbl.create 0
let guard = Mutex.create ()

let with_lock ~path f =
  let lock =
    Mutex.protect guard (fun () ->
      let lock, users = match Hashtbl.find_opt locks path with
        | None -> Cross_context_mutex.create (), 0
        | Some entry -> entry
      in
      Hashtbl.replace locks path (lock, users + 1);
      lock)
  in
  (* A cancelled holder must not release a grant while its I/O is pending.
     Waiting for the lock itself is still cancellable. *)
  Fun.protect (fun () -> Cross_context_mutex.with_durable_lock lock f)
    ~finally:(fun () ->
      Mutex.protect guard (fun () ->
        let _, users = Hashtbl.find locks path in
        if users = 1 then Hashtbl.remove locks path
        else Hashtbl.replace locks path (lock, users - 1)))
;;
