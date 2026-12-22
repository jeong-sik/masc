type ('frame, 'error, 'answer) event =
  | Frame of 'frame
  | Reading_ended of 'error
  | Answer of 'answer

type 'error reader =
  | Idle
  | Reading
  | Ended of 'error

type ('frame, 'error, 'answer) t =
  { sw : Eio.Switch.t
  ; read : unit -> ('frame, 'error) result
  ; events : ('frame, 'error, 'answer) event Eio.Stream.t
  ; mutable reader : 'error reader
  ; mutable unanswered : int
  ; mutable last_serial : unit Eio.Promise.t option
  ; mutable concurrent_since : unit Eio.Promise.t list
    (* The [Concurrent] calls admitted after [last_serial]. *)
  }

let create ~sw ~read =
  { sw
  ; read
  (* It never holds more than one frame and one answer per admitted call. *)
  ; events = Eio.Stream.create max_int
  ; reader = Idle
  ; unanswered = 0
  ; last_serial = None
  ; concurrent_since = []
  }
;;

let admit t (mode : Agent_core.Tool_contract.execution_mode) call =
  let answered, resolve = Eio.Promise.create () in
  let waits_for =
    match mode with
    | Concurrent ->
      t.concurrent_since <- answered :: t.concurrent_since;
      Option.to_list t.last_serial
    | Serial ->
      let earlier = Option.to_list t.last_serial @ t.concurrent_since in
      t.concurrent_since <- [];
      t.last_serial <- Some answered;
      earlier
  in
  t.unanswered <- t.unanswered + 1;
  Eio.Fiber.fork ~sw:t.sw (fun () ->
    List.iter Eio.Promise.await waits_for;
    let answer = call () in
    Eio.Stream.add t.events (Answer answer);
    Eio.Promise.resolve resolve ())
;;

let unanswered t = t.unanswered

let start_read t =
  t.reader <- Reading;
  Eio.Fiber.fork_daemon ~sw:t.sw (fun () ->
    Eio.Stream.add t.events
      (match t.read () with
       | Ok frame -> Frame frame
       | Error error -> Reading_ended error);
    `Stop_daemon)
;;

let take t =
  let event = Eio.Stream.take t.events in
  (match event with
   | Frame _ -> t.reader <- Idle
   | Reading_ended error -> t.reader <- Ended error
   | Answer _ -> t.unanswered <- t.unanswered - 1);
  event
;;

let next t =
  match t.reader with
  | Ended error when t.unanswered = 0 -> Reading_ended error
  | Ended _ | Reading -> take t
  | Idle ->
    start_read t;
    take t
;;

let rec next_answer t =
  if t.unanswered = 0
  then None
  else (
    match take t with
    | Answer answer -> Some answer
    | Frame _ | Reading_ended _ -> next_answer t)
;;
