module S = Mcp_protocol.Mcp_types

let empty_error : S.tool_result =
  { content = []; structured_content = None; is_error = Some true; _meta = None }

let error text : S.tool_result =
  { empty_error with content = [ S.TextContent { type_ = "text"; text; annotations = None } ] }

let empty_error_bound = Lane_worker_reply.bytes empty_error
let oversized = error "The reply exceeds max_reply_bytes. Check the recorded state before retrying."

let can_reply ~max_reply_bytes id =
  match id with
  | (Mcp_protocol.Jsonrpc.Int _ | Null) when empty_error_bound <= max_reply_bytes -> true
  | Int _ | Null | String _ -> Lane_worker_reply.bytes ~id empty_error <= max_reply_bytes

let bounded ?id ~max_reply_bytes result =
  let fits reply = Lane_worker_reply.bytes ?id reply <= max_reply_bytes in
  if fits result then result else if fits oversized then oversized else empty_error

module Make (T : Mcp_protocol.Transport.S) = struct
  let run ?(before_read = Fun.id) ~name ~version ~max_reply_bytes ~tools answer ~transport =
    (* Generic_server reads and dispatches one message at a time. The
       tool context omits the JSON-RPC id. Keep it local to this server
       invocation and replace it on every read, including notifications. *)
    let request_id = ref None in
    let module Framed = struct
      include T
      let read transport =
        before_read ();
        match T.read transport with
        | Some (Ok (Mcp_protocol.Jsonrpc.Request request)) as message ->
            request_id := Some request.id;
            if can_reply ~max_reply_bytes request.id then message else None
        | (None | Some (Error _ | Ok (Notification _ | Response _ | Error _))) as message ->
            request_id := None;
            message
    end in
    let module Generic = Mcp_protocol_eio.Generic_server.Make (Framed) in
    let server = List.fold_left (fun server (tool : S.tool) ->
        Generic.add_tool tool (fun _context name arguments ->
          let id = !request_id in
          let result = match answer ?id name arguments with
            | result -> result
            | exception (Eio.Cancel.Cancelled _ as cancelled) -> raise cancelled
            | exception exn -> error (name ^ " raised " ^ Printexc.to_string exn) in
          Ok (bounded ?id ~max_reply_bytes result)) server)
        (Generic.create ~name ~version ()) tools in
    Generic.run server ~transport ()
end
