module Manifest = Operator_quiz_worker_manifest
module Tools = Operator_quiz_worker_tools
module State = Operator_quiz_worker_state
module Reply = Operator_quiz_worker_reply

let status output = match output with
  | `Assoc fields -> (match List.assoc_opt "status" fields with Some (`String status) -> status | Some _ | None -> "")
  | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null | `String _ -> ""

(* json.dumps of the output, which is how the 0.6.x Python worker summed up
   a delivery. *)
let python_text output =
  match Addon_records.Json.dumps ~sort_keys:false ~separators:Addon_records.Json.Spaced ~allow_nan:false output with
  | Ok text -> text
  | Error _ -> Yojson.Safe.to_string output

let answer ?id worker name arguments =
  let arguments = Option.value arguments ~default:`Null in
  let answered summary = function
    | Ok output -> Lane_worker_reply.text ~structured:output ~is_error:false (summary output)
    | Error refusal -> Lane_worker_reply.text ~is_error:true refusal in
  match name with
  | "lane_observe" ->
    (match State.observe ?id worker arguments with
     | Ok output -> Reply.observation output
     | Error refusal -> Lane_worker_reply.text ~is_error:true refusal)
  | "lane_act" -> answered status (Ok (State.act worker arguments))
  | "lane_host_requests" ->
    (match State.host_requests ?id worker arguments with
     | Ok requests -> Reply.listing requests
     | Error refusal -> Lane_worker_reply.text ~is_error:true refusal)
  | "lane_host_result" -> answered python_text (State.host_result worker arguments)
  | _ -> Lane_worker_reply.text ~is_error:true "unknown tool"

let bounded ?id worker result = Lane_worker_server.bounded ?id ~max_reply_bytes:(State.max_reply_bytes worker) result

let call worker name arguments = bounded worker (answer worker name arguments)

type options = { state_dir : string; manifest : Manifest.t }

let usage = "usage: masc-addon-worker operator-quiz --state-dir DIR"

let options_of_args = function
  | [ "--state-dir"; state_dir ] when state_dir <> "" ->
    (match Manifest.load () with
     | Ok manifest -> Ok { state_dir; manifest }
     | Error problem -> Error ("the operator quiz worker cannot start: " ^ problem))
  | _ -> Error usage

module Server (T : Mcp_protocol.Transport.S) = struct
  module Bounded = Lane_worker_server.Make (T)

  let run worker (manifest : Manifest.t) ~transport =
    Bounded.run ~name:"masc-operator-quiz" ~version:manifest.revision
      ~max_reply_bytes:(State.max_reply_bytes worker) ~tools:Tools.all
      (fun ?id name arguments -> answer ?id worker name arguments) ~transport
end

module Stdio_server = Server (Mcp_protocol_eio.Stdio_transport)

(* The host bounds what it sends, so each line is read whole, as every
   add-on worker does (Addon_worker.run). No clock: the host owns
   cancellation. *)
let run options env =
  let clock = Eio.Stdenv.clock env in
  let worker = State.create ~state:options.state_dir options.manifest ~now:(fun () -> Eio.Time.now clock) in
  Stdio_server.run worker options.manifest
    ~transport:(Mcp_protocol_eio.Stdio_transport.create ~stdin:(Eio.Stdenv.stdin env) ~stdout:(Eio.Stdenv.stdout env)
                  ~max_size:max_int ())
