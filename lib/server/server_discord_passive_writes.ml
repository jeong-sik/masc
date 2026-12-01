type item = Message | Reaction of { user_id : string; emoji : string }

type scope =
  | All
  | One of { conversation_id : string; message_id : string; item : item }
  | Before of { conversation_id : string; trigger_message_id : string }

module Message = Map.Make (struct
    type t = string * string * item

    let compare = Stdlib.compare
  end)

type write =
  { added : int
  ; run : unit -> (unit, string) result
  }

type pending =
  { mutable writes : write Message.t
  ; mutable added : int
  ; writing : Eio.Mutex.t
  }

let lists : (string, pending) Hashtbl.t = Hashtbl.create 8

(* Guards the registry and each pending map. No I/O under this lock. *)
let lists_mutex = Stdlib.Mutex.create ()

let transcript ~base_path ~keeper_name =
  Keeper_chat_store.chat_path ~base_dir:base_path ~keeper_name
;;

let add ~base_path ~keeper_name ~conversation_id ~message_id ?(item = Message) run =
  let key = transcript ~base_path ~keeper_name in
  let message = conversation_id, message_id, item in
  Stdlib.Mutex.protect lists_mutex (fun () ->
    let pending =
      match Hashtbl.find_opt lists key with
      | Some pending -> pending
      | None ->
        let pending =
          { writes = Message.empty; added = 0; writing = Eio.Mutex.create () }
        in
        Hashtbl.add lists key pending;
        pending
    in
    if not (Message.mem message pending.writes) then (
      pending.added <- pending.added + 1;
      pending.writes <- Message.add message { added = pending.added; run } pending.writes))
;;

let writes_through pending ~last ~scope =
  let writes = Stdlib.Mutex.protect lists_mutex (fun () -> pending.writes) in
  let selected =
    match scope with
    | All -> Message.to_list writes
    | One { conversation_id; message_id; item } ->
      let key = conversation_id, message_id, item in
      (match Message.find_opt key writes with
       | None -> []
       | Some write -> [ key, write ])
    | Before { conversation_id; trigger_message_id } ->
      Message.to_list writes
      |> List.filter (fun ((conversation, message_id, _), _) ->
        String.equal conversation conversation_id
        && Keeper_passive_context.message_precedes_trigger ~trigger_message_id message_id)
  in
  selected
  |> List.filter (fun (_, (write : write)) -> write.added <= last)
  |> List.sort (fun (_, (a : write)) (_, (b : write)) -> Int.compare a.added b.added)
;;

let run_pending pending writes =
  List.fold_left
    (fun first_failure (message, write) ->
       let outcome =
         Eio.Cancel.protect (fun () ->
           match write.run () with
           | Error _ as error -> error
           | Ok () ->
             Stdlib.Mutex.protect lists_mutex (fun () ->
               pending.writes <- Message.remove message pending.writes);
             Ok ())
       in
       Eio.Fiber.check ();
       match first_failure with
       | Error _ -> first_failure
       | Ok () -> outcome)
    (Ok ())
    writes
;;

let write_pending ~base_path ~keeper_name ~scope =
  let key = transcript ~base_path ~keeper_name in
  let found =
    Stdlib.Mutex.protect lists_mutex (fun () ->
      Option.map
        (fun pending -> pending, pending.added)
        (Hashtbl.find_opt lists key))
  in
  match found with
  | None -> Ok ()
  | Some (pending, last) ->
    Eio.Mutex.lock pending.writing;
    Fun.protect
      ~finally:(fun () -> Eio.Mutex.unlock pending.writing)
      (fun () -> run_pending pending (writes_through pending ~last ~scope))
;;
