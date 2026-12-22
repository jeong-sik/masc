module Manifest = Operator_quiz_worker_manifest
module Tools = Operator_quiz_worker_tools
module State = Operator_quiz_worker_state
module Reply = Operator_quiz_worker_reply
module S = Mcp_protocol.Mcp_types

let text_result = Reply.text_result

let count key output = match output with
  | `Assoc fields -> (match List.assoc_opt key fields with Some (`List values) -> List.length values | Some _ | None -> 0)
  | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null | `String _ -> 0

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
    | Ok output -> text_result ~structured:output ~is_error:false (summary output)
    | Error refusal -> text_result ~is_error:true refusal in
  match name with
  | "lane_observe" ->
    answered (fun output -> Printf.sprintf "%d rows" (count "rows" output)) (State.observe worker arguments)
  | "lane_act" -> answered status (Ok (State.act worker arguments))
  | "lane_host_requests" ->
    (match State.host_requests ?id worker arguments with
     | Ok requests -> Reply.listing requests
     | Error refusal -> text_result ~is_error:true refusal)
  | "lane_host_result" -> answered python_text (State.host_result worker arguments)
  | _ -> text_result ~is_error:true "unknown tool"

let empty_error : S.tool_result =
  {content = []; structured_content = None; is_error = Some true; _meta = None}

let empty_error_bound = Reply.bytes empty_error
let oversized = text_result ~is_error:true
  "The reply exceeds max_reply_bytes. Check the recorded state before retrying."

let can_reply worker id =
  let limit = State.max_reply_bytes worker in
  match id with
  | (Mcp_protocol.Jsonrpc.Int _ | Null) when empty_error_bound <= limit -> true
  | Int _ | Null | String _ -> Lane_worker_reply.bytes ~id empty_error <= limit

(* All tool results, even refusal and exception text, use the same frame. *)
let bounded ?id worker result =
  let fits reply = Lane_worker_reply.bytes ?id reply <= State.max_reply_bytes worker in
  if fits result then result else if fits oversized then oversized else empty_error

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
  let run worker (manifest : Manifest.t) ~transport =
    (* Generic_server reads and dispatches one message at a time. The
       tool context omits the JSON-RPC id. Keep it local to this server
       invocation and replace it on every read, including notifications. *)
    let request_id = ref None in
    let module Framed = struct
      include T
      let read transport =
        match T.read transport with
        | Some (Ok (Mcp_protocol.Jsonrpc.Request request)) as message ->
            request_id := Some request.id;
            if can_reply worker request.id then message else None
        | (None | Some (Error _ | Ok (Notification _ | Response _ | Error _))) as message ->
            request_id := None;
            message
    end in
    let module Generic = Mcp_protocol_eio.Generic_server.Make (Framed) in
    let server = List.fold_left (fun server (tool : S.tool) ->
        Generic.add_tool tool (fun _context name arguments ->
          let id = !request_id in
          let result = match answer ?id worker name arguments with
            | result -> result
            | exception (Eio.Cancel.Cancelled _ as cancelled) -> raise cancelled
            | exception exn -> text_result ~is_error:true (name ^ " raised " ^ Printexc.to_string exn) in
          Ok (bounded ?id worker result)) server)
        (Generic.create ~name:"masc-operator-quiz" ~version:manifest.revision ()) Tools.all in
    Generic.run server ~transport ()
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
