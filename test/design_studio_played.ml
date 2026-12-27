(* A folder for a test, a clock that is turned by hand and an engine that is
   played, for the tests of masc.design_studio_worker. *)

module Bytes = Design_studio_worker.Bytes
module Fiber = Eio.Fiber
module Promise = Eio.Promise

let in_a_folder act =
  let folder = Filename.temp_dir "design-studio" "" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree folder) (fun () -> act folder)

(* -- The clock. -- *)

type clock = { mutable time : float; mutable asleep : (float * unit Promise.u) list }

let clock () = { time = 0.; asleep = [] }

let sleep clock seconds =
  let woken, wake = Promise.create () in
  clock.asleep <- (clock.time +. seconds, wake) :: clock.asleep;
  Promise.await woken

let settle () = for _ = 1 to 50 do Fiber.yield () done

let pass clock seconds =
  clock.time <- clock.time +. seconds;
  let due, later = List.partition (fun (at, _) -> at <= clock.time) clock.asleep in
  clock.asleep <- later;
  List.iter (fun (_, wake) -> Promise.resolve wake ()) due;
  settle ()

(* What comes of something, in a fiber of its own. *)
let later ~sw act =
  let answer = Fiber.fork_promise ~sw act in
  settle ();
  fun () -> settle (); Option.map Result.get_ok (Promise.peek answer)

(* -- The engine. -- *)

type asked = { run : int; id : int; ask : string; question : Yojson.Safe.t }

type reply =
  | Answers of Yojson.Safe.t
  | Refuses of string
  | Waits  (* Until the test answers. *)

type browser = Version of string | Not_installed | Startup_timed_out

type t = {
  mutable runs : int;
  mutable engine : string;  (* Its name, which is another one for every change of it. *)
  mutable browser : browser;
  mutable reply : asked -> reply;
  mutable heard : asked list;  (* The last one first. Without the hellos. *)
  mutable says : (string, string) result Eio.Stream.t;  (* Of the run that is there. *)
  mutable stopped : int list;
}

let create reply =
  { runs = 0; engine = "engine-1"; browser = Version "Chromium/1"; reply; heard = []; says = Eio.Stream.create 0;
    stopped = [] }

let get key = function
  | `Assoc fields -> Option.value (List.assoc_opt key fields) ~default:`Null
  | _ -> Alcotest.failf "no object holds %s" key

let string text : Yojson.Safe.t = `String text
let tells played line = Eio.Stream.add played.says (Ok (Yojson.Safe.to_string (`Assoc line)))
let answers played id answer = tells played [ "id", `Int id; "ok", answer ]

let refuses ?say played id why =
  let say = Option.value say ~default:("it says " ^ why) in
  tells played [ "id", `Int id; "no", `Assoc [ "why", string why; "say", `List [ string say ] ] ]

let ends played = Eio.Stream.add played.says (Error "it ended")

let last played = match played.heard with
  | asked :: _ -> asked
  | [] -> Alcotest.fail "nothing was asked"

let hello played =
  let none why say = "none", `Assoc [ "why", string why; "say", `List [ string say ] ] in
  `Assoc [
    "engine", string played.engine;
    (match played.browser with
     | Version version -> "browser", string version
     | Not_installed -> none "no_browser" "there is no Chromium"
     | Startup_timed_out -> none "browser_ended" "try again when the machine is less busy") ]

let start played () =
  played.runs <- played.runs + 1;
  let run = played.runs and says = Eio.Stream.create max_int in
  played.says <- says;
  let send line =
    let question = Yojson.Safe.from_string line in
    (match get "id" question, get "ask" question with
     | `Int id, `String "hello" -> answers played id (hello played)
     | `Int id, `String ask ->
       let asked = { run; id; ask; question } in
       played.heard <- asked :: played.heard;
       (match played.reply asked with
        | Answers answer -> answers played id answer
        | Refuses why -> refuses played id why
        | Waits -> ())
     | _ -> Alcotest.fail "a question without a number");
    Ok () in
  Ok { Line_program.send; next_line = (fun () -> Eio.Stream.take says);
       stop = (fun () -> played.stopped <- run :: played.stopped) }

(* -- What it answers. -- *)

let share (parts, whole) : Yojson.Safe.t = `List [ `Int parts; `Int whole ]

let reading ?meant value say : Yojson.Safe.t =
  `Assoc ([ "value", share value; "say", string say ]
          @ Option.to_list (Option.map (fun why -> "meant", string why) meant))

let at_most ?(sort = "keep") text high readings : Yojson.Safe.t =
  `Assoc [ "text", string text; "sort", string sort; "high", share high; "readings", `List readings ]

(* A drawing at these frames. What it names is put into the folder first. *)
let drawing folder ?(whole = true) ?(bounds = []) page frames : Yojson.Safe.t =
  let put text = string (Result.get_ok (Bytes.put folder text)) in
  let shown frame : Yojson.Safe.t =
    let file what = what, put (Printf.sprintf "%s of %s at %s" what page frame) in
    `Assoc [ "frame", string frame; "width", `Int 390; "height", `Int 865;
             file "picture"; file "glance"; file "outline"; file "facts" ] in
  `Assoc [ "page", put page; "frames", `List (List.map shown frames); "bounds", `List bounds;
           "lacking", `List []; "notes", `List []; "whole", `Bool whole ]

(* How many tenths two drawings have in common. Eight are the same, and five are
   much the same build. *)
let alike ~build aspects : Yojson.Safe.t =
  let measured tenths = [ "share", share (tenths, 10); "from", share (8, 10) ] in
  `Assoc [
    "aspects", `List (List.map (fun (aspect, tenths) -> `Assoc (("aspect", string aspect) :: measured tenths)) aspects);
    "build", `Assoc (("near", share (5, 10)) :: ("say", string "a box 300px wide (e1)") :: measured build) ]
