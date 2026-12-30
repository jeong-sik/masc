module Address = Design_studio_address
module By_a_person = Design_studio_by_a_person
module Bytes = Design_studio_bytes
module Carried = Design_studio_carried
module Decides = Design_studio_decides
module Designs = Design_studio_designs
module Drafts = Design_studio_drafts
module Drawings = Design_studio_drawings
module Engine = Design_studio_engine
module Exports = Design_studio_exports
module Fonts = Design_studio_fonts
module Foundation = Design_studio_foundation
module Hand = Design_studio_hand
module Jobs = Design_studio_jobs
module Judge = Design_studio_judge
module Kit = Design_studio_kit
module Mix = Design_studio_mix
module Names = Design_studio_names
module Operator = Design_studio_operator
module Pieces = Design_studio_pieces
module Ports = Design_studio_ports
module Protocol = Design_studio_protocol
module Releases = Design_studio_releases
module Reply = Design_studio_reply
module Report = Design_studio_report
module Rounds = Design_studio_rounds
module State = Design_studio_state
module Store = Design_studio_store
module Tools = Design_studio_tools
module Words = Design_studio_words

open Result.Syntax

(* -- How it is started. -- *)

type options = {
  state : string;
  browser : string option;
  folder : string option;
  manifest : Lane_worker_manifest.t;
  guide : string;
}

let usage =
  "usage: masc-addon-worker design-studio --state-dir DIR [--browser FILE] [--folder DIR], each with its whole path. \
   FILE is a Chromium to draw with, and the last DIR holds the files that Keepers hand over."

let carried name =
  Option.to_result (Design_studio_worker_files.read name) ~none:("the worker carries no " ^ name)

(* Each once, in any order. *)
let rec paths found = function
  | [] -> Some found
  | ("--state-dir" | "--browser" | "--folder") as option :: file :: more
    when not (Filename.is_relative file || List.mem_assoc option found) -> paths ((option, file) :: found) more
  | _ :: _ -> None

let options_of_args arguments =
  let given = Option.value (paths [] arguments) ~default:[] in
  match List.assoc_opt "--state-dir" given with
  | None -> Error usage
  | Some state ->
    Result.map_error (fun problem -> "the Design Studio worker cannot start: " ^ problem) (
      let* manifest = Result.bind (carried "lane.toml") Lane_worker_manifest.read in
      let+ guide = carried "guide.md" in
      { state; browser = List.assoc_opt "--browser" given; folder = List.assoc_opt "--folder" given; manifest; guide })

(* -- The program. -- *)

module Server = Lane_worker_server.Make (Mcp_protocol_eio.Stdio_transport)

let engine = "engine/engine.mjs"

(* The engine names bytes and does not send them, except for the text of a page
   that it has edited, or read a foundation off. *)
let longest_line = 4 * 1024 * 1024

let run { state; browser; folder; manifest; guide } env =
  let clock = Eio.Stdenv.clock env and max_reply_bytes = manifest.max_reply_bytes in
  Eio.Switch.run (fun sw ->
      (* The host starts the worker in its package folder. *)
      let package = Sys.getcwd () in
      let start () =
        let* { Line_program.node; program } =
          Line_program.with_node ~built_without:"the engine of Design Studio" (Filename.concat package engine) in
        Line_program.start ~sw env ~longest_line [ node; program ] in
      let kit = Kit.create ~sw ~state ~folder ~browser ~start ~now:(fun () -> Eio.Time.now clock)
          ~chance:(Random.State.int (Random.State.make_self_init ())) ~sleep:(Eio.Time.sleep clock) in
      let worker = State.create kit ~guide ~max_reply_bytes in
      Server.run ~name:"masc-design-studio" ~version:manifest.revision ~max_reply_bytes
        ~tools:(Operator.tool :: Ports.all)
        (* All that waits in these calls waits for the engine. The records are
           read and written without a pause, each change in one transaction. *)
        ~unfinished:{ Lane_worker_server.tools = [ Lane_addon_call_context.tool_name; Operator.tool.name ];
                      sleep = Eio.Time.sleep clock }
        (fun ?id name arguments -> State.answer ?id worker name arguments)
        ~transport:(Mcp_protocol_eio.Stdio_transport.create ~stdin:(Eio.Stdenv.stdin env)
                      ~stdout:(Eio.Stdenv.stdout env) ~max_size:max_int ());
      Engine.stop (kit ()).engine)
