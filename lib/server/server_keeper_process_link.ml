module Wire = Keeper_process_wire
module Channel = Keeper_process_channel

type connection =
  { channel : (Wire.to_server, Wire.to_keeper) Channel.t
  ; replaced : unit Eio.Promise.u
  ; mutable introduced : bool
        (** Everything that waited when the hello went out has been sent. Until
            then a new question only joins those that wait, so each question goes
            out once on a connection. *)
  }

module Numbered = Map.Make (Int)

type 'answer unanswered =
  { message : Wire.to_server
  ; answer : 'answer Eio.Promise.u
  }

type 'answer questions =
  { mutable next : Wire.call_id
  ; mutable waiting : 'answer unanswered Numbered.t
  }

(* One domain runs the whole process, and no change of these fields spans a
   suspension point. *)
type t =
  { mutable connection : connection option
  ; calls : Wire.call_answer questions
  ; reads : Wire.board_answer questions
  }

let questions () = { next = 0; waiting = Numbered.empty }
let create () = { connection = None; calls = questions (); reads = questions () }
let say t message = Option.iter (fun { channel; _ } -> Channel.send channel message) t.connection

let say_after_hello t message =
  match t.connection with
  | Some { channel; introduced = true; replaced = _ } -> Channel.send channel message
  | Some { introduced = false; _ } | None -> ()
;;

let wait_for_answer t questions ~message ~forgotten =
  let id = questions.next in
  questions.next <- id + 1;
  let answered, answer = Eio.Promise.create () in
  let message = message id in
  questions.waiting <- Numbered.add id { message; answer } questions.waiting;
  say_after_hello t message;
  Fun.protect
    (fun () -> Eio.Promise.await answered)
    ~finally:(fun () ->
      questions.waiting <- Numbered.remove id questions.waiting;
      forgotten ())
;;

let say_settled t () =
  let below =
    match Numbered.min_binding_opt t.calls.waiting with
    | Some (oldest, _) -> oldest
    | None -> t.calls.next
  in
  say t (Calls_settled { below })
;;

let ask t call =
  wait_for_answer t t.calls ~forgotten:(say_settled t) ~message:(fun call_id ->
    Wire.Call_server { call_id; call })
;;

let read_board t read =
  wait_for_answer t t.reads ~forgotten:Fun.id ~message:(fun read_id ->
    Wire.Read_board { read_id; read })
;;

let take_answer questions id answer =
  match Numbered.find_opt id questions.waiting with
  | Some waiting -> ignore (Eio.Promise.try_resolve waiting.answer answer : bool)
  | None -> ()
;;

let answered t ~call_id answer = take_answer t.calls call_id answer
let board_read t ~read_id answer = take_answer t.reads read_id answer

(* The Keeper may still be starting, on a message this connection brings, so
   [hello] waits beside the reader. Nothing after it suspends. *)
let introduce t connection ~hello =
  let hello = hello () in
  let send message = Channel.send connection.channel message in
  let send_waiting questions = Numbered.iter (fun _ { message; _ } -> send message) questions.waiting in
  send hello;
  send_waiting t.calls;
  send_waiting t.reads;
  connection.introduced <- true;
  Eio.Fiber.await_cancel ()
;;

let converse t connection ~hello ~receive ~no_common_wire =
  match
    Eio.Fiber.first
      (fun () -> introduce t connection ~hello)
      (fun () -> Channel.run connection.channel ~receive)
  with
  | Channel.Peer_closed as closed ->
    Log.Keeper.info "keeper process: %s" (Channel.closed_to_string closed)
  | Channel.Frame_refused _ as closed -> no_common_wire (Channel.closed_to_string closed)
;;

let handle t flow ~hello ~receive ~no_common_wire =
  match Channel.greet flow with
  | Channel.No_greeting closed ->
    Log.Keeper.warn "keeper process: no greeting: %s" (Channel.closed_to_string closed)
  | Channel.Other_wire digest ->
    no_common_wire (Printf.sprintf "the server speaks another wire (%s)" digest);
    (* The connection ends with the process, which is how the server sees it. *)
    Eio.Fiber.await_cancel ()
  | Channel.Same_wire ->
    let was_replaced, replaced = Eio.Promise.create () in
    let connection = { channel = Channel.keeper_end flow; replaced; introduced = false } in
    Option.iter
      (fun earlier -> ignore (Eio.Promise.try_resolve earlier.replaced () : bool))
      t.connection;
    t.connection <- Some connection;
    Fun.protect
      (fun () ->
         Eio.Fiber.first
           (fun () -> converse t connection ~hello ~receive ~no_common_wire)
           (fun () -> Eio.Promise.await was_replaced))
      ~finally:(fun () ->
        match t.connection with
        | Some current when current == connection -> t.connection <- None
        | Some _ | None -> ())
;;

let serve t ~sw ~listening ~hello ~receive ~no_common_wire ~connection_ended =
  let rec accept () =
    Eio.Net.accept_fork ~sw listening
      ~on_error:(fun exn ->
        Log.Keeper.error "keeper process: connection failed: %s" (Printexc.to_string exn))
      (fun flow _address ->
         handle t flow ~hello ~receive ~no_common_wire;
         connection_ended ());
    accept ()
  in
  accept ()
;;
