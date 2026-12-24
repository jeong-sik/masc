module State = Candle_appraiser_worker_state
module Tools = Candle_appraiser_worker_tools

type options = { state : string; manifest : Lane_worker_manifest.t }

let usage = "usage: masc-addon-worker candle-appraiser --state-dir DIR"

let options_of_args = function
  | [ "--state-dir"; state ] when state <> "" ->
    let manifest = match Candle_appraiser_worker_files.read "lane.toml" with
      | Some text -> Lane_worker_manifest.read text
      | None -> Error "the worker carries no lane.toml" in
    (match manifest with
     | Ok manifest -> Ok { state; manifest }
     | Error problem -> Error ("the candle appraisal worker cannot start: " ^ problem))
  | _ -> Error usage

module Server = Lane_worker_server.Make (Mcp_protocol_eio.Stdio_transport)

let run { state; manifest } env =
  let clock = Eio.Stdenv.clock env in
  let worker = State.create ~state ~max_reply_bytes:manifest.max_reply_bytes ~now:(fun () -> Eio.Time.now clock) () in
  Server.run ~name:"masc-candle-appraiser" ~version:manifest.revision ~max_reply_bytes:manifest.max_reply_bytes
    ~tools:Tools.all (fun ?id name arguments -> State.answer ?id worker name arguments)
    ~transport:(Mcp_protocol_eio.Stdio_transport.create ~stdin:(Eio.Stdenv.stdin env)
                  ~stdout:(Eio.Stdenv.stdout env) ~max_size:max_int ())
