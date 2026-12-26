module Fiber = Eio.Fiber
module Promise = Eio.Promise
module Protocol = Design_studio_protocol
module Semaphore = Eio.Semaphore

open Result.Syntax

type trouble =
  | Not_here of string
  | Refused of Protocol.no
  | Starting
  | Not_yet
  | Took_too_long of float
  | Broke_off of string
  | Another_build of string

let words_of = function
  | Not_here (_ : string) -> "the engine does not start, and its log says why"
  | Refused no ->
    (match no.why with
     | Protocol.Fault -> "something in the engine is wrong. Its log says what"
     | No_browser -> "there is no browser to draw with"
     | Browser_ended -> "the browser did not start in time, or ended before the picture was there"
     | Bad_question | Unreadable | Not_applied | Unsettled | Too_heavy | No_place | Bytes_differ ->
       String.concat "; " no.say)
  | Starting -> "the engine is still starting, which can take a minute on a busy machine"
  | Not_yet -> "the engine has not answered yet"
  | Took_too_long seconds -> Printf.sprintf "the engine was ended after %.0f s" seconds
  | Broke_off why -> "the engine ended twice while it was at work, the last time because " ^ why
  | Another_build (_ : string) -> "this masc was updated and needs a restart"

let is_final = function
  | Error (Refused no) -> no.why = Protocol.Too_heavy
  | Error (Not_here _ | Starting | Not_yet | Took_too_long _ | Broke_off _ | Another_build _) | Ok _ -> false

type maker = { engine : string; browser : string }

(* What an open question hears: an answer or a refusal, or why the program has
   ended. *)
type heard = ((Yojson.Safe.t, Yojson.Safe.t) result, string) result

(* One run of the program. *)
type run = {
  program : Line_program.t;
  waiting : (int, heard Promise.u) Hashtbl.t;
  mutable asked : int;
  speaking : Semaphore.t;  (* A line is written as a whole. *)
  ending : string Promise.t;  (* Why it ends. No new question goes to it from then on. *)
  end_ : string Promise.u;
  over : unit Promise.t;
  is_over : unit Promise.u;
}

type ready = { run : run; hello : Protocol.hello }
type answer = { by : Protocol.hello; json : Yojson.Safe.t }

type t = {
  sw : Eio.Switch.t;
  sleep : float -> unit;
  start : unit -> (Line_program.t, string) result;
  hello : Protocol.hello Protocol.question;
  browser : Semaphore.t;  (* It does one thing at a time. *)
  open_ : (string, (answer, trouble) result Promise.t) Hashtbl.t;  (* By the text of the question. *)
  mutable now : (ready, trouble) result Promise.t option;
  mutable stopped : bool;
}

let create ~sw ~sleep ~start ~hello =
  { sw; sleep; start; hello; browser = Semaphore.make 1; open_ = Hashtbl.create 8; now = None; stopped = false }

let holding semaphore act =
  Semaphore.acquire semaphore;
  Fun.protect ~finally:(fun () -> Semaphore.release semaphore) act

let complain why = prerr_endline ("Design Studio's engine: " ^ why)

(* What {!words_of} keeps to itself: it names programs and folders of this
   machine, or says something only to those who made the engine. *)
let note_down = function
  | Refused no ->
    (match no.why with
     | Protocol.Fault | No_browser | Browser_ended -> complain (String.concat "\n" no.say)
     | Bad_question | Unreadable | Not_applied | Unsettled | Too_heavy | No_place | Bytes_differ -> ())
  | Not_here why -> complain ("it does not start: " ^ why)
  | Another_build why -> complain ("it answers in a way that this worker does not know: " ^ why)
  | Starting | Not_yet | Took_too_long _ | Broke_off _ -> ()

(* -- One run of the program. -- *)

let end_run run why = ignore (Promise.try_resolve run.end_ why : bool)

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

(* Whoever waits is told before the pipes are closed, and nobody is still
   writing by then. *)
let live run ~forget =
  let why = Fiber.first (fun () -> Promise.await run.ending) (fun () -> listen run) in
  end_run run why;
  let waiting = Hashtbl.to_seq_values run.waiting |> List.of_seq in
  Hashtbl.reset run.waiting;
  List.iter (fun tell -> Promise.resolve tell (Error why)) waiting;
  Semaphore.acquire run.speaking;
  run.program.stop ();
  forget ();
  Promise.resolve run.is_over ()

(* How long a question may stay open before the program counts as stuck. It
   ends a drawing itself after five minutes, and on a busy machine a text can
   wait for that. It gives up on a font by itself, too, which can take longer. *)
let longest = function
  | Protocol.Greeting -> Some 120.
  | Reading | Drawing -> Some 330.
  | Fetching -> None

type ending =
  | Answered of Yojson.Safe.t
  | Said_no of Protocol.no
  | Not_understood of string
  | It_ended of string
  | Open_too_long of float

let wait_for engine run question =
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
    let sent = holding run.speaking (fun () -> run.program.send (Protocol.line ~id question)) in
    Result.iter_error (end_run run) sent;
    Fiber.await_cancel () in
  let watch () = match longest (Protocol.kind question) with
    | None -> Fiber.await_cancel ()
    | Some seconds ->
      engine.sleep seconds;
      end_run run (Printf.sprintf "a question stayed open for %.0f s" seconds);
      Open_too_long seconds in
  Fiber.any [ listen; say; watch ]

(* A run that has ended, perhaps before it said hello, tells nobody any more. *)
let put_to engine run question = match Promise.peek run.ending with
  | Some why -> It_ended why
  | None -> wait_for engine run question

(* -- The program that runs, or a new one. -- *)

let read question json = Result.map_error (fun why -> Another_build why) (Protocol.read question json)

let greet engine run =
  let greeted = match put_to engine run engine.hello with
    | Answered json -> read engine.hello json
    | Said_no no when no.why = Protocol.Bad_question -> Error (Another_build (String.concat "; " no.say))
    | Said_no no -> Error (Refused no)
    | Not_understood why -> Error (Another_build why)
    | It_ended why -> Error (Not_here why)
    | Open_too_long seconds -> Error (Took_too_long seconds) in
  match greeted with
  | Ok hello -> Ok { run; hello }
  | Error _ as trouble ->
    end_run run "it did not say hello";
    Promise.await run.over;
    trouble

let begin_ engine ~forget =
  if engine.stopped then Error (Not_here "the worker ends")
  else
    let* program = Result.map_error (fun why -> Not_here why) (engine.start ()) in
    let ending, end_ = Promise.create () and over, is_over = Promise.create () in
    let run = { program; waiting = Hashtbl.create 8; asked = 0; speaking = Semaphore.make 1; ending; end_; over; is_over } in
    Fiber.fork_daemon ~sw:engine.sw (fun () -> live run ~forget; `Stop_daemon);
    greet engine run

let rec ready engine = match engine.now with
  | Some now ->
    (match Promise.await now with
     | Ok { run; hello = _ } when Promise.is_resolved run.ending -> Promise.await run.over; ready engine
     | (Ok _ | Error _) as found -> found)
  | None ->
    let now, tell = Promise.create () in
    engine.now <- Some now;
    let forget () = match engine.now with
      | Some later when later == now -> engine.now <- None
      | Some _ | None -> () in
    let found = begin_ engine ~forget in
    if Result.is_error found then forget ();
    Promise.resolve tell found;
    found

(* An engine without a browser is started again for a drawing: somebody may have
   installed one. Questions that it has open need none, so it stays for them. *)
let with_browser engine =
  let* found = ready engine in
  match found.hello.browser with
  | Ok (_ : string) -> Ok found
  | Error no when Hashtbl.length found.run.waiting > 0 -> Error (Refused no)
  | Error (_ : Protocol.no) ->
    end_run found.run "it has no browser";
    let* found = ready engine in
    (match found.hello.browser with
     | Ok (_ : string) -> Ok found
     | Error no -> Error (Refused no))

(* -- Questions. -- *)

let rec put engine question ~again =
  let* { run; hello } = match Protocol.kind question with
    | Protocol.Drawing -> with_browser engine
    | Greeting | Reading | Fetching -> ready engine in
  match put_to engine run question with
  | Answered json -> Ok { by = hello; json }
  | Said_no no when no.why = Protocol.Browser_ended && again ->
    (* It may be that another version has taken its place. This run would not
       draw with that one. *)
    end_run run "its browser has ended";
    put engine question ~again:false
  | Said_no no -> Error (Refused no)
  | Not_understood why -> Error (Another_build why)
  | It_ended (_ : string) when again -> put engine question ~again:false
  | It_ended why -> Error (Broke_off why)
  | Open_too_long seconds -> Error (Took_too_long seconds)

let asked engine question =
  let text = Protocol.text question in
  match Hashtbl.find_opt engine.open_ text with
  | Some answer -> answer
  | None ->
    let answer, tell = Promise.create () in
    Hashtbl.replace engine.open_ text answer;
    Fiber.fork_daemon ~sw:engine.sw (fun () ->
        let put () = put engine question ~again:true in
        let found = match Protocol.kind question with
          | Protocol.Drawing -> holding engine.browser put
          | Greeting | Reading | Fetching -> put () in
        Result.iter_error note_down found;
        Hashtbl.remove engine.open_ text;
        Promise.resolve tell found;
        `Stop_daemon);
    answer

(* -- Whoever waits for an answer. -- *)

let after engine seconds = lazy (
  let over, tell = Promise.create () in
  Fiber.fork_daemon ~sw:engine.sw (fun () -> engine.sleep seconds; Promise.resolve tell (); `Stop_daemon);
  over)

let is_starting engine = match engine.now with
  | Some now -> not (Promise.is_resolved now)
  | None -> false

let understood question json =
  let read = read question json in
  Result.iter_error note_down read;
  read

let ask engine ~until question =
  let answer = asked engine question in
  let* { by = _; json } = Fiber.first (fun () -> Promise.await answer) (fun () ->
      Promise.await (Lazy.force until);
      Error (if is_starting engine then Starting else Not_yet)) in
  understood question json

let made_by ({ engine; browser } : Protocol.hello) = match browser with
  | Ok browser -> Ok { engine; browser }
  | Error no -> Error (Refused no)

let drawn_by engine question =
  let* { by; json } = Promise.await (asked engine question) in
  let* value = understood question json in
  let+ maker = made_by by in
  value, maker

let stop engine =
  engine.stopped <- true;
  match Option.map Promise.peek engine.now with
  | Some (Some (Ok { run; hello = _ })) ->
    end_run run "the worker ends";
    Promise.await run.over
  | Some (Some (Error _) | None) | None -> ()
