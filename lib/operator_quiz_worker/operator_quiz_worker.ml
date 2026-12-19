module Manifest = Operator_quiz_worker_manifest
module Tools = Operator_quiz_worker_tools
module State = Operator_quiz_worker_state
module S = Mcp_protocol.Mcp_types
module Stdio_server = Mcp_protocol_eio.Generic_server.Make (Mcp_protocol_eio.Stdio_transport)

let text_result ?structured ~is_error text : S.tool_result =
  { content = [ S.TextContent { type_ = "text"; text; annotations = None } ];
    is_error = Some is_error; structured_content = structured; _meta = None }

let count key output = match output with
  | `Assoc fields -> (match List.assoc_opt key fields with Some (`List values) -> List.length values | Some _ | None -> 0)
  | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null | `String _ -> 0

let status output = match output with
  | `Assoc fields -> (match List.assoc_opt "status" fields with Some (`String status) -> status | Some _ | None -> "")
  | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null | `String _ -> ""

(* json.dumps of the output, which is how server.py summed up a delivery. *)
let python_text output =
  match Addon_records.Json.dumps ~sort_keys:false ~separators:Addon_records.Json.Spaced ~allow_nan:false output with
  | Ok text -> text
  | Error _ -> Yojson.Safe.to_string output

let answer worker name arguments =
  let arguments = Option.value arguments ~default:`Null in
  let answered summary = function
    | Ok output -> text_result ~structured:output ~is_error:false (summary output)
    | Error refusal -> text_result ~is_error:true refusal in
  match name with
  | "lane_observe" ->
    answered (fun output -> Printf.sprintf "%d rows" (count "rows" output)) (State.observe worker arguments)
  | "lane_act" -> answered status (Ok (State.act worker arguments))
  | "lane_host_requests" ->
    answered (fun output -> Printf.sprintf "%d host requests" (count "requests" output))
      (State.host_requests worker arguments)
  | "lane_host_result" -> answered python_text (State.host_result worker arguments)
  | _ -> text_result ~is_error:true "unknown tool"

(* The reply line as the transport writes it, with the largest id the host
   sends, so the measure is an upper bound for the real reply. *)
let reply_bytes result =
  let line = `Assoc [ "jsonrpc", `String "2.0"; "id", `Intlit "9007199254740992";
                      "result", S.tool_result_to_yojson result ] in
  String.length (Yojson.Safe.to_string line) + 1

let call worker name arguments =
  let result = answer worker name arguments in
  if reply_bytes result <= State.max_reply_bytes worker then result
  else text_result ~is_error:true "the reply exceeds the declared max_reply_bytes; nothing was sent"

type options = { state_dir : string; manifest : Manifest.t }

let usage = "usage: masc-addon-worker operator-quiz --state-dir DIR"

let options_of_args = function
  | [ "--state-dir"; state_dir ] when state_dir <> "" ->
    (match Manifest.load () with
     | Ok manifest -> Ok { state_dir; manifest }
     | Error problem -> Error ("the operator quiz worker cannot start: " ^ problem))
  | _ -> Error usage

let server worker (manifest : Manifest.t) =
  List.fold_left (fun server (tool : S.tool) ->
    Stdio_server.add_tool tool (fun _context name arguments ->
      match call worker name arguments with
      | result -> Ok result
      | exception (Eio.Cancel.Cancelled _ as cancelled) -> raise cancelled
      | exception exn -> Ok (text_result ~is_error:true (name ^ " raised " ^ Printexc.to_string exn))) server)
    (Stdio_server.create ~name:"masc-operator-quiz" ~version:manifest.revision ()) Tools.all

(* The host bounds what it sends, so each line is read whole, as every
   add-on worker does (Addon_worker.run). No clock: the host owns
   cancellation. *)
let run options env =
  let clock = Eio.Stdenv.clock env in
  let worker = State.create ~state:options.state_dir options.manifest ~now:(fun () -> Eio.Time.now clock) in
  Stdio_server.run (server worker options.manifest)
    ~transport:(Mcp_protocol_eio.Stdio_transport.create ~stdin:(Eio.Stdenv.stdin env) ~stdout:(Eio.Stdenv.stdout env)
                  ~max_size:max_int ()) ()
