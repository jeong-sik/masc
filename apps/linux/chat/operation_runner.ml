module C = Chat_operation

type transport = {
  with_post : 'a. body:string -> ((unit -> C.input option) -> 'a) -> 'a;
  look_up : keeper:string -> request_id:string -> C.lookup;
  sleep_ms : int -> unit;
}

type event =
  | Show of Keeper_chat_wire_t.frame
  | Reload_history
  | Record_changed of C.record
  | Sign_in of C.shown
  | Ended of C.ending
  | Interrupted of C.interruption

(* What to do after a batch of commands. *)
type next =
  | Keep_reading  (** The open POST goes on. *)
  | Post of { since_seq : int option; after_ms : int }
  | Look_up of { after_ms : int }
  | Stop

let carry_out ~on_event (operation : C.t) commands =
  List.fold_left
    (fun next (command : C.command) ->
      match (next, command) with
      | Stop, (Show _ | Reload_history | Post _ | Look_up _ | Sign_in | End _) ->
        (* The operation ended or asked for sign-in; it sends nothing after. *)
        Stop
      | (Keep_reading | Post _ | Look_up _), Show frame ->
        on_event (Show frame);
        next
      | (Keep_reading | Post _ | Look_up _), Reload_history ->
        on_event Reload_history;
        next
      | (Keep_reading | Post _ | Look_up _), Post { since_seq; after_ms } -> Post { since_seq; after_ms }
      | (Keep_reading | Post _ | Look_up _), Look_up { after_ms } -> Look_up { after_ms }
      | (Keep_reading | Post _ | Look_up _), Sign_in ->
        on_event (Sign_in operation.shown);
        Stop
      | (Keep_reading | Post _ | Look_up _), End ending ->
        on_event (Ended ending);
        Stop)
    Keep_reading commands

let run transport ~body ~on_event (operation, commands) =
  let handle (operation : C.t) input =
    (match input with
     | C.Disconnected why | Looked_up (No_answer why) -> on_event (Interrupted why)
     | Frame _ | Unrecognized_frame _ | Malformed_event _ | Unauthorized | Refused
     | Looked_up (Known | Unknown | Token_refused | Lookup_refused) ->
       ());
    let after, commands = C.handle operation input in
    if after.record <> operation.record then on_event (Record_changed after.record);
    (after, carry_out ~on_event after commands)
  in
  let rec read pull operation =
    let input =
      match pull () with
      | Some input -> input
      | None -> C.Disconnected Stream_ended
    in
    match handle operation input with
    | operation, Keep_reading -> read pull operation
    | (_, (Post _ | Look_up _ | Stop)) as moved_on -> moved_on
  in
  let rec loop (operation : C.t) = function
    | Stop -> ()
    | Keep_reading ->
      (* Only a POST's inputs keep reading, and they are read inside it. At
         this level no POST is open: every lookup answer and every first
         command of Chat_operation asks for work or ends, so reaching here
         is a bug in its table, and stopping quietly would leave the
         message waiting forever. *)
      invalid_arg "Operation_runner.run: the operation waits with no POST or lookup open"
    | Post { since_seq; after_ms } ->
      if after_ms > 0 then transport.sleep_ms after_ms;
      let operation, next = transport.with_post ~body:(body since_seq) (fun pull -> read pull operation) in
      loop operation next
    | Look_up { after_ms } ->
      if after_ms > 0 then transport.sleep_ms after_ms;
      let answer =
        transport.look_up ~keeper:operation.record.keeper ~request_id:operation.record.request_id
      in
      let operation, next = handle operation (Looked_up answer) in
      loop operation next
  in
  loop operation (carry_out ~on_event operation commands)
