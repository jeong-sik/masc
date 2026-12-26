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

type 'answer unanswered =
  { message : Wire.to_server
  ; answer : 'answer Eio.Promise.u
  }

(* One domain runs the whole process, and no change of these fields spans a
   suspension point. *)
type t =
  { mutable connection : connection option
  ; own_run : string  (** Of the calls that no journal holds. *)
  ; mutable last : int
  ; calls : (Wire.call_id, Wire.call_answer unanswered) Hashtbl.t
  ; reads : (Wire.read_id, Wire.board_answer unanswered) Hashtbl.t
  ; unsettled : (Wire.call_id, unit) Hashtbl.t
        (** Journaled calls whose record the server is to keep: the journal does
            not hold their result yet. *)
  ; mutable settled : Wire.call_id list  (** Not said to a server yet. *)
  }

let create () =
  { connection = None
  ; own_run = Random_id.uuid_v7 ()
  ; last = 0
  ; calls = Hashtbl.create 8
  ; reads = Hashtbl.create 8
  ; unsettled = Hashtbl.create 8
  ; settled = []
  }
;;

let next t =
  t.last <- t.last + 1;
  t.last
;;

let say t message = Option.iter (fun { channel; _ } -> Channel.send channel message) t.connection

let say_after_hello t message =
  match t.connection with
  | Some { channel; introduced = true; replaced = _ } -> Channel.send channel message
  | Some { introduced = false; _ } | None -> ()
;;

let wait_for_answer t questions id ~message ~forgotten =
  let answered, answer = Eio.Promise.create () in
  Hashtbl.replace questions id { message; answer };
  say_after_hello t message;
  Fun.protect
    (fun () -> Eio.Promise.await answered)
    ~finally:(fun () ->
      Hashtbl.remove questions id;
      forgotten ())
;;

let call_settled t call_id =
  Hashtbl.remove t.unsettled call_id;
  match t.connection with
  | Some { channel; introduced = true; replaced = _ } ->
    Channel.send channel (Wire.Call_settled { call_id })
  | Some { introduced = false; _ } | None -> t.settled <- call_id :: t.settled
;;

let name_of_occurrence occurrence : Wire.call_id =
  Agent_core.Tool_contract.Occurrence.
    { run = run_id occurrence; call = node_id occurrence }
;;

let occurrence invocation = Option.bind invocation Agent_core.Tool_contract.Invocation.occurrence

let ask t ~invocation call =
  let call_id, forgotten =
    match occurrence invocation with
    | Some occurrence ->
      let journaled = name_of_occurrence occurrence in
      Hashtbl.replace t.unsettled journaled ();
      journaled, Fun.id
    | None ->
      let own : Wire.call_id = { run = t.own_run; call = string_of_int (next t) } in
      own, fun () -> call_settled t own
  in
  wait_for_answer t t.calls call_id ~forgotten ~message:(Wire.Call_server { call_id; call })
;;

let journal_holds_answer t invocation =
  Option.iter
    (fun occurrence -> call_settled t (name_of_occurrence occurrence))
    (occurrence (Some invocation))
;;

let cut_calls t =
  Hashtbl.fold
    (fun call_id () cut -> if Hashtbl.mem t.calls call_id then cut else call_id :: cut)
    t.unsettled []
;;

let read_board t read =
  let read_id = next t in
  wait_for_answer t t.reads read_id ~forgotten:Fun.id
    ~message:(Wire.Read_board { read_id; read })
;;

let take_answer questions id answer =
  match Hashtbl.find_opt questions id with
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
  let send_waiting questions = Hashtbl.iter (fun _ { message; _ } -> send message) questions in
  send hello;
  send_waiting t.calls;
  send_waiting t.reads;
  List.iter (fun call_id -> send (Call_settled { call_id })) t.settled;
  t.settled <- [];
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
