module Fiber = Eio.Fiber
module Promise = Eio.Promise
module Protocol = Design_studio_protocol
module Run = Design_studio_run
module Semaphore = Eio.Semaphore

open Result.Syntax

type trouble =
  | Not_here of string
  | Refused of Protocol.no
  | Starting
  | Not_yet
  | Took_too_long of float
  | Broke_off of string
  | Maker_changed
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
  | Maker_changed -> "the engine or browser changed while comparing the drawings"
  | Another_build (_ : string) -> "this masc was updated and needs a restart"

let is_final = function
  | Error (Refused no) -> no.why = Protocol.Too_heavy
  | Error (Not_here _ | Starting | Not_yet | Took_too_long _ | Broke_off _ | Maker_changed | Another_build _) | Ok _ -> false

type maker = { engine : string; browser : string }

type ready = { run : Run.t; hello : Protocol.hello }
type answer = { by : Protocol.hello; json : Yojson.Safe.t }

type t = {
  sw : Eio.Switch.t;
  sleep : float -> unit;
  start : unit -> (Line_program.t, string) result;
  hello : Protocol.hello Protocol.question;
  browser : Semaphore.t;  (* It does one thing at a time. *)
  open_ : (string * string option, (answer, trouble) result Promise.t) Hashtbl.t;
  mutable now : (ready, trouble) result Promise.t option;
  mutable stopped : bool;
}

let create ~sw ~sleep ~start ~hello =
  { sw; sleep; start; hello; browser = Semaphore.make 1; open_ = Hashtbl.create 8; now = None; stopped = false }

let holding semaphore act =
  Semaphore.acquire semaphore;
  Fun.protect ~finally:(fun () -> Semaphore.release semaphore) act

(* What {!words_of} keeps to itself: it names programs and folders of this
   machine, or says something only to those who made the engine. *)
let note_down = function
  | Refused no ->
    (match no.why with
     | Protocol.Fault | No_browser | Browser_ended -> Run.complain (String.concat "\n" no.say)
     | Bad_question | Unreadable | Not_applied | Unsettled | Too_heavy | No_place | Bytes_differ -> ())
  | Not_here why -> Run.complain ("it does not start: " ^ why)
  | Another_build why -> Run.complain ("it answers in a way that this worker does not know: " ^ why)
  | Starting | Not_yet | Took_too_long _ | Broke_off _ | Maker_changed -> ()

(* -- The program that runs, or a new one. -- *)

let read question json = Result.map_error (fun why -> Another_build why) (Protocol.read question json)

let greet engine run =
  let greeted = match Run.put run engine.hello with
    | Run.Answered json -> read engine.hello json
    | Said_no no when no.why = Protocol.Bad_question -> Error (Another_build (String.concat "; " no.say))
    | Said_no no -> Error (Refused no)
    | Not_understood why -> Error (Another_build why)
    | It_ended why -> Error (Not_here why)
    | Open_too_long seconds -> Error (Took_too_long seconds) in
  match greeted with
  | Ok hello -> Ok { run; hello }
  | Error _ as trouble ->
    Run.end_now run "it did not say hello";
    Run.wait_until_over run;
    trouble

let begin_ engine ~forget =
  if engine.stopped then Error (Not_here "the worker ends")
  else
    let* program = Result.map_error (fun why -> Not_here why) (engine.start ()) in
    greet engine (Run.start ~sw:engine.sw ~sleep:engine.sleep program ~forget)

let rec ready engine = match engine.now with
  | Some now ->
    (match Promise.await now with
     | Ok { run; hello = _ } when Run.is_ending run -> Run.wait_until_over run; ready engine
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

(* It starts in a fiber of its own: whoever waits for it can leave before it is
   there. *)
let coming engine =
  let found, tell = Promise.create () in
  Fiber.fork_daemon ~sw:engine.sw (fun () ->
      let now = ready engine in
      Result.iter_error note_down now;
      Result.iter (fun { run; hello = _ } -> Run.rest_later run) now;
      Promise.resolve tell now;
      `Stop_daemon);
  found

let wake engine = ignore (coming engine : (ready, trouble) result Promise.t)

(* An engine without a browser is started again for a drawing: somebody may have
   installed one. Questions that it has open need none, so it stays for them. *)
let with_browser engine =
  let* found = ready engine in
  match found.hello.browser with
  | Ok (_ : string) -> Ok found
  | Error no when Run.is_busy found.run -> Error (Refused no)
  | Error (_ : Protocol.no) ->
    Run.end_now found.run "it has no browser";
    let* found = ready engine in
    (match found.hello.browser with
     | Ok (_ : string) -> Ok found
     | Error no -> Error (Refused no))

(* -- Questions. -- *)

let rec put engine question ~source ~again =
  let* { run; hello } = match Protocol.kind question with
    | Protocol.Drawing -> with_browser engine
    | Greeting | Reading | Fetching -> ready engine in
  (* The engine can restart between preparing the drawings and sending the
     comparison, including on a retry of this very question. *)
  let* () = match source with
    | Some name when not (String.equal name hello.engine) -> Error Maker_changed
    | Some _ | None -> Ok () in
  match Run.put run question with
  | Run.Answered json -> Ok { by = hello; json }
  | Said_no no when no.why = Protocol.Browser_ended && again ->
    (* It may be that another version has taken its place. This run would not
       draw with that one. *)
    Run.end_now run "its browser has ended";
    put engine question ~source ~again:false
  | Said_no no -> Error (Refused no)
  | Not_understood why -> Error (Another_build why)
  | It_ended (_ : string) when again -> put engine question ~source ~again:false
  | It_ended why -> Error (Broke_off why)
  | Open_too_long seconds -> Error (Took_too_long seconds)

let asked engine question ~source =
  let key = Protocol.text question, source in
  match Hashtbl.find_opt engine.open_ key with
  | Some answer -> answer
  | None ->
    let answer, tell = Promise.create () in
    Hashtbl.replace engine.open_ key answer;
    Fiber.fork_daemon ~sw:engine.sw (fun () ->
        let put () = put engine question ~source ~again:true in
        let found = match Protocol.kind question with
          | Protocol.Drawing -> holding engine.browser put
          | Greeting | Reading | Fetching -> put () in
        Result.iter_error note_down found;
        Hashtbl.remove engine.open_ key;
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

let within engine ~until answer =
  Fiber.first (fun () -> Promise.await answer) (fun () ->
      Promise.await (Lazy.force until);
      Error (if is_starting engine then Starting else Not_yet))

let ask ?drawn_by engine ~until question =
  let source = Option.map (fun (by : maker) -> by.engine) drawn_by in
  let* { by = _; json } = within engine ~until (asked engine question ~source) in
  understood question json

let name engine ~until =
  let+ found = within engine ~until (coming engine) in
  found.hello.engine

let answered engine question =
  let* { by = _; json } = Promise.await (asked engine question ~source:None) in
  understood question json

let made_by ({ engine; browser } : Protocol.hello) = match browser with
  | Ok browser -> Ok { engine; browser }
  | Error no -> Error (Refused no)

let drawn_by engine question =
  let* { by; json } = Promise.await (asked engine question ~source:None) in
  let* value = understood question json in
  let+ maker = made_by by in
  value, maker

let stop engine =
  engine.stopped <- true;
  match Option.map Promise.peek engine.now with
  | Some (Some (Ok { run; hello = _ })) ->
    Run.end_now run "the worker ends";
    Run.wait_until_over run
  | Some (Some (Error _) | None) | None -> ()
