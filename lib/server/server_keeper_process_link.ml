module Wire = Keeper_process_wire
module Channel = Keeper_process_channel

type connection =
  { channel : (Wire.to_server, Wire.to_keeper) Channel.t
  ; replaced : unit Eio.Promise.u
  }

(* Sent on each new connection until it has its answer. *)
type 'answer unanswered =
  { message : Wire.to_server
  ; answer : 'answer Eio.Promise.u
  }

(* One domain runs the whole process, and no change of these fields spans a
   suspension point. *)
type t =
  { mutable connection : connection option
  ; calls : (Wire.call_id, Wire.call_answer unanswered) Hashtbl.t
  ; reads : (Wire.call_id, Wire.board_answer unanswered) Hashtbl.t
  }

let create () = { connection = None; calls = Hashtbl.create 8; reads = Hashtbl.create 8 }

let send channel message =
  match Channel.send channel message with
  | Ok () -> ()
  | Error closed ->
    (* The reader of the same connection ends on this and says so once. *)
    Log.Keeper.debug "keeper process: not sent: %s" (Channel.closed_to_string closed)
;;

let say t message = Option.iter (fun { channel; replaced = _ } -> send channel message) t.connection

let wait_for_answer t unanswered message_of_id =
  let id = Random_id.uuid_v7 () in
  let answered, answer = Eio.Promise.create () in
  let message = message_of_id id in
  Hashtbl.replace unanswered id { message; answer };
  say t message;
  Fun.protect
    (fun () -> Eio.Promise.await answered)
    ~finally:(fun () -> Hashtbl.remove unanswered id)
;;

let ask t call = wait_for_answer t t.calls (fun call_id -> Wire.Call_server { call_id; call })
let read_board t read = wait_for_answer t t.reads (fun read_id -> Wire.Read_board { read_id; read })

let hand_over unanswered id answer =
  match Hashtbl.find_opt unanswered id with
  | Some waiting -> ignore (Eio.Promise.try_resolve waiting.answer answer : bool)
  | None -> ()
;;

let answered t ~call_id answer =
  hand_over t.calls call_id answer;
  say t (Wire.Call_answer_kept { call_id })
;;

let board_read t ~read_id answer = hand_over t.reads read_id answer

let send_again channel unanswered =
  Hashtbl.to_seq_values unanswered
  |> List.of_seq
  |> List.iter (fun { message; answer = _ } -> send channel message)
;;

(* The Keeper may still be starting, on a message this connection brings, so
   [hello] waits beside the reader. *)
let converse t connection ~hello ~receive =
  let introduce () =
    send connection.channel (hello ());
    send_again connection.channel t.calls;
    send_again connection.channel t.reads;
    Eio.Fiber.await_cancel ()
  in
  let rec read () =
    match Channel.receive connection.channel with
    | Ok message ->
      receive message;
      read ()
    | Error closed -> Log.Keeper.info "keeper process: %s" (Channel.closed_to_string closed)
  in
  Eio.Fiber.first introduce read
;;

let handle t flow ~hello ~receive =
  match Channel.greet flow with
  | Channel.No_greeting closed ->
    Log.Keeper.warn "keeper process: no greeting: %s" (Channel.closed_to_string closed)
  | Channel.Other_wire digest ->
    (* The two builds share no message, so the server ends this process. The
       connection stays until then: its end tells the server. *)
    Log.Keeper.info "keeper process: the server speaks another wire (%s)" digest;
    Eio.Fiber.await_cancel ()
  | Channel.Same_wire ->
    let was_replaced, replaced = Eio.Promise.create () in
    let connection = { channel = Channel.keeper_end flow; replaced } in
    Option.iter
      (fun earlier -> ignore (Eio.Promise.try_resolve earlier.replaced () : bool))
      t.connection;
    t.connection <- Some connection;
    Fun.protect
      (fun () ->
         Eio.Fiber.first
           (fun () -> converse t connection ~hello ~receive)
           (fun () -> Eio.Promise.await was_replaced))
      ~finally:(fun () ->
        match t.connection with
        | Some current when current == connection -> t.connection <- None
        | Some _ | None -> ())
;;

let serve t ~sw ~listening ~hello ~receive =
  let rec accept () =
    Eio.Net.accept_fork ~sw listening
      ~on_error:(fun exn ->
        Log.Keeper.error "keeper process: connection failed: %s" (Printexc.to_string exn))
      (fun flow _address -> handle t flow ~hello ~receive);
    accept ()
  in
  accept ()
;;
