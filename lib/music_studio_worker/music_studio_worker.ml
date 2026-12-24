module Companion = Music_studio_companion
module Diagnostics = Music_studio_diagnostics
module Request = Music_studio_request
module State = Music_studio_state
module Tools = Music_studio_tools

type options = { songs : string; manifest : Lane_worker_manifest.t }

let usage = "usage: masc-addon-worker music-studio --project-root DIR, with the whole path of the folder"

let options_of_args = function
  | [ "--project-root"; songs ] when not (Filename.is_relative songs) ->
    let manifest = match Music_studio_worker_files.read "lane.toml" with
      | Some text -> Lane_worker_manifest.read text
      | None -> Error "the worker carries no lane.toml" in
    (match manifest with
     | Ok manifest -> Ok { songs; manifest }
     | Error problem -> Error ("the Music Studio worker cannot start: " ^ problem))
  | _ -> Error usage

module Server = Lane_worker_server.Make (Mcp_protocol_eio.Stdio_transport)

let run { songs; manifest } env =
  let max_reply_bytes = manifest.max_reply_bytes in
  let clock = Eio.Stdenv.clock env in
  Eio.Switch.run (fun sw ->
      (* The host starts the worker in its package folder. *)
      let package = Sys.getcwd () in
      let companion = Companion.create ~find:(fun () -> Companion.in_package package)
          ~start:(Companion.start ~sw env ~songs ~max_reply_bytes) in
      let worker = State.create ~songs ~max_reply_bytes ~now:(fun () -> Eio.Time.now clock) ~companion in
      Server.run ~name:"masc-music-studio" ~version:manifest.revision ~max_reply_bytes ~tools:Tools.all
        (fun ?id name arguments -> State.answer ?id worker name arguments)
        ~transport:(Mcp_protocol_eio.Stdio_transport.create ~stdin:(Eio.Stdenv.stdin env)
                      ~stdout:(Eio.Stdenv.stdout env) ~max_size:max_int ());
      Companion.stop companion)

let diagnostic arguments sent ~now =
  let complain status why = prerr_endline why; status in
  match arguments with
  | [ songs ] when not (Filename.is_relative songs) ->
    let entry = match Yojson.Safe.from_channel sent with
      | value -> Diagnostics.entry_of_json value
      | exception Yojson.Json_error why -> Error why in
    (match entry with
     | Error why -> complain 2 why
     | Ok entry ->
       (match Diagnostics.record (Diagnostics.create ~songs) ~now entry with
        | Ok () -> print_endline {|{"ok":true}|}; 0
        | Error (_ : string) -> 1))
  | _ -> complain 1 "usage: masc-addon-worker music-diagnostic DIR, with the whole path of the folder"
