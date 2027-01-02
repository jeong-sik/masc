module Active = Active
module Aim = Aim
module Answer = Answer
module Apps = Apps
module Clock = Clock
module Desk = Desk
module Ending = Ending
module Eye = Eye
module Hand = Hand
module Hands = Hands
module Keys = Keys
module Looks = Looks
module Menus = Menus
module Part = Part
module Run = Run
module Session = Session
module Steps = Steps
module Tools = Tools
module Tree = Tree
module Typing = Typing
module View = View
module Windows = Windows
module Words = Words
module Worker = Worker

open Result.Syntax

(* -- How it is started. -- *)

type options = { picture : View.limits; longest_run : float; manifest : Lane_worker_manifest.t }

let edge = "--picture-edge"
let patches = "--picture-patches"
let longest_run = "--longest-run"

let usage =
  Printf.sprintf
    "usage: masc-addon-worker mac-apps %s PIXELS %s N %s SECONDS, each above 0. A picture has no longer side than \
     PIXELS and at most N squares of 28 pixels. A run begins no step after SECONDS. The last of several wins."
    edge patches longest_run

(* The host puts the arguments of a declaration behind those of lane.toml. *)
let rec given found = function
  | [] -> Some found
  | option :: number :: more when List.mem option [ edge; patches; longest_run ] ->
    (match int_of_string_opt number with
     | Some number when number > 0 -> given ((option, number) :: found) more
     | Some _ | None -> None)
  | _ :: _ -> None

let options_of_args arguments =
  let wanted = Option.value (given [] arguments) ~default:[] in
  match List.assoc_opt edge wanted, List.assoc_opt patches wanted, List.assoc_opt longest_run wanted with
  | Some edge, Some patches, Some longest_run ->
    Result.map_error (fun problem -> "the Mac Apps worker cannot start: " ^ problem) (
      let* text =
        Option.to_result (Mac_apps_worker_files.read "lane.toml") ~none:"the worker carries no lane.toml" in
      let+ manifest = Lane_worker_manifest.read text in
      { picture = { edge; patches }; longest_run = Float.of_int longest_run; manifest })
  | (Some _ | None), _, _ -> Error usage

(* -- The program. -- *)

let asks_for_the_keyboard = Mac_apps.Mac_native.asks_for_the_keyboard
let tell_the_keyboard = Mac_apps.Mac_native.tell_the_keyboard

module Stdio = Mcp_protocol_eio.Stdio_transport
module Of_this_mac = Worker.Make (Mac_apps.Mac_native)

(* masc ends the worker when somebody stops a Keeper in the middle of a call. *)
let run { picture; longest_run; manifest } env =
  let clock = Eio.Stdenv.clock env and mono = Eio.Stdenv.mono_clock env in
  let now () = Int64.to_float (Mtime.to_uint64_ns (Eio.Time.Mono.now mono)) /. 1e9 in
  let over = Atomic.make None and changed = Eio.Condition.create () in
  let end_it code =
    let (_ : bool) = Atomic.compare_and_set over None (Some code) in
    Eio.Condition.broadcast changed in
  List.iter (fun signal -> Eio_unix.set_signal signal (Sys.Signal_handle (fun _ -> end_it 0)))
    [ Sys.sigterm; Sys.sigint ];
  let module Server = Lane_worker_server.Make (struct
      include Stdio
      (* masc itself has ended when it says nothing more, or takes no answer. The server would wait for its runs. *)
      let read transport = match Stdio.read transport with
        | None -> end_it 0; None
        | Some _ as message -> message
      let write transport answer =
        let written = Stdio.write transport answer in
        if Result.is_error written then end_it 0;
        written
    end) in
  let worker =
    Of_this_mac.create { picture; longest_run; max_reply_bytes = manifest.max_reply_bytes }
      { now; sleep = Unix.sleepf } in
  let in_a_thread ~label what = Fs_compat.Systhread_host.run ~label what in
  let serve () =
    Server.run ~name:"masc-mac-apps" ~version:manifest.revision ~max_reply_bytes:manifest.max_reply_bytes
      ~tools:Worker.tools
      ~unfinished:{ Lane_worker_server.tools = [ Lane_addon_call_context.tool_name ]; sleep = Eio.Time.sleep clock }
      (fun ?id name arguments ->
         in_a_thread ~label:name (fun () -> Of_this_mac.answer ?id worker name arguments))
      ~transport:(Stdio.create ~stdin:(Eio.Stdenv.stdin env) ~stdout:(Eio.Stdenv.stdout env) ~max_size:max_int ()) in
  (* macOS tells only a program with a run loop that somebody has gone to another app. *)
  let rec look_after_apps () =
    Of_this_mac.until_told worker;
    Of_this_mac.look_after worker;
    Unix.sleepf Active.glance;
    look_after_apps () in
  let rec look_at_their_hands () =
    Of_this_mac.until_a_run worker;
    Of_this_mac.look_at_their_hands worker;
    Unix.sleepf Hands.glance;
    look_at_their_hands () in
  (* When masc has died there is no one to answer, nor to tell of that. *)
  let code_of what = match what () with
    | () -> 0
    | exception why ->
      (try prerr_endline (Printexc.to_string why) with Sys_error _ -> ());
      2 in
  let ends_it what () = end_it (code_of what) in
  let until_the_end () =
    let code = Eio.Condition.loop_no_mutex changed (fun () -> Atomic.get over) in
    let code = max code (code_of (fun () -> Of_this_mac.stop worker)) in
    (* Nothing ends a thread: neither those that look after the apps and at the hands, nor that of a call, which may
       wait for its app. *)
    Unix._exit code in
  Eio.Fiber.all
    [ ends_it serve; ends_it (fun () -> in_a_thread ~label:"look-after-apps" look_after_apps);
      ends_it (fun () -> in_a_thread ~label:"look-at-their-hands" look_at_their_hands); until_the_end ]
