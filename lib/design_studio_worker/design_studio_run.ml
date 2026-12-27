module Fiber = Eio.Fiber
module Promise = Eio.Promise
module Protocol = Design_studio_protocol
module Semaphore = Eio.Semaphore

(* What an open question hears: an answer or a refusal, or why the program has
   ended. *)
type heard = ((Yojson.Safe.t, Yojson.Safe.t) result, string) result

type t = {
  program : Line_program.t;
  sleep : float -> unit;
  waiting : (int, heard Promise.u) Hashtbl.t;
  mutable asked : int;
  speaking : Semaphore.t;  (* A line is written as a whole. *)
  ending : string Promise.t;  (* Why it ends. No new question goes to it from then on. *)
  end_ : string Promise.u;
  over : unit Promise.t;
  is_over : unit Promise.u;
}

let complain why = prerr_endline ("Design Studio's engine: " ^ why)

let end_now run why = ignore (Promise.try_resolve run.end_ why : bool)
let is_ending run = Promise.is_resolved run.ending
let wait_until_over run = Promise.await run.over
let is_busy run = Hashtbl.length run.waiting > 0

(* -- Its life. -- *)

let rec listen run = match run.program.next_line () with
  | Error why -> why
  | Ok line ->
    (match Protocol.answer line with
     | Error why -> "it sent a line that cannot be read: " ^ why
     | Ok (id, answer) ->
       (match Hashtbl.find_opt run.waiting id with
        | Some tell ->
          Hashtbl.remove run.waiting id;
          Promise.resolve tell (Ok answer)
        | None -> complain (Printf.sprintf "it answers a question %d that nobody asked" id));
       listen run)

let seconds_of_rest = 900.

(* No question gets this number. *)
let rest_later run = run.asked <- run.asked + 1

(* Somebody may ask just while it ends. That question hears of the end, as any
   open one does, and can be put again. *)
let rec rest run =
  let asked = run.asked in
  run.sleep seconds_of_rest;
  if run.asked = asked && not (is_busy run) then "nobody asked it anything for 15 minutes" else rest run

(* Whoever waits is told before the pipes are closed, and nobody is still
   writing by then. *)
let live run ~forget =
  let why = Fiber.any [ (fun () -> Promise.await run.ending); (fun () -> listen run); (fun () -> rest run) ] in
  end_now run why;
  let waiting = Hashtbl.to_seq_values run.waiting |> List.of_seq in
  Hashtbl.reset run.waiting;
  List.iter (fun tell -> Promise.resolve tell (Error why)) waiting;
  Semaphore.acquire run.speaking;
  run.program.stop ();
  forget ();
  Promise.resolve run.is_over ()

let start ~sw ~sleep program ~forget =
  let ending, end_ = Promise.create () and over, is_over = Promise.create () in
  let run = { program; sleep; waiting = Hashtbl.create 8; asked = 0; speaking = Semaphore.make 1; ending; end_; over;
              is_over } in
  Fiber.fork_daemon ~sw (fun () -> live run ~forget; `Stop_daemon);
  run

(* -- Questions. -- *)

(* How long a question may stay open before the program counts as stuck. It
   ends a drawing itself after five minutes, and on a busy machine a text can
   wait for that. It gives up on a font by itself, too, which can take longer. *)
let longest = function
  | Protocol.Greeting -> Some 120.
  | Reading | Drawing -> Some 330.
  | Fetching -> None

type outcome =
  | Answered of Yojson.Safe.t
  | Said_no of Protocol.no
  | Not_understood of string
  | It_ended of string
  | Open_too_long of float

let wait_for run question =
  run.asked <- run.asked + 1;
  let id = run.asked in
  let answer, tell = Promise.create () in
  Hashtbl.replace run.waiting id tell;
  let listen () = match Promise.await answer with
    | Ok (Ok answer) -> Answered answer
    | Ok (Error refusal) ->
      (match Protocol.refusal refusal with
       | Ok no -> Said_no no
       | Error why -> Not_understood why)
    | Error why -> It_ended why in
  let say () =
    Semaphore.acquire run.speaking;
    let sent = Fun.protect ~finally:(fun () -> Semaphore.release run.speaking)
        (fun () -> run.program.send (Protocol.line ~id question)) in
    Result.iter_error (end_now run) sent;
    Fiber.await_cancel () in
  let watch () = match longest (Protocol.kind question) with
    | None -> Fiber.await_cancel ()
    | Some seconds ->
      run.sleep seconds;
      end_now run (Printf.sprintf "a question stayed open for %.0f s" seconds);
      Open_too_long seconds in
  Fiber.any [ listen; say; watch ]

(* It can have ended before the question came, perhaps before it said hello. *)
let put run question = match Promise.peek run.ending with
  | Some why -> It_ended why
  | None -> wait_for run question
