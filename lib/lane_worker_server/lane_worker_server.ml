module Context = Lane_addon_call_context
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

(* An exception of the answer becomes an error result that names it. *)
let settled name act = match act () with
  | result -> result
  | exception (Eio.Cancel.Cancelled _ as cancelled) -> raise cancelled
  | exception exn -> error (name ^ " raised " ^ Printexc.to_string exn)

(* -- Calls that take long. -- *)

type unfinished = { tools : string list; sleep : float -> unit }

(* The others wait for so long at most while a call goes on, and most calls end sooner. *)
let seconds_at_once = 0.05

(* The question that ends such a call has another id than the call. No id that
   is a number is longer than this one. *)
let longest_id = Mcp_protocol.Jsonrpc.Int max_int

module Calls = struct
  type t = {
    sw : Eio.Switch.t;
    sleep : float -> unit;
    open_ : (int, S.tool_result Eio.Promise.t) Hashtbl.t;
    mutable last : int;
  }

  let create ~sw ~sleep = { sw; sleep; open_ = Hashtbl.create 8; last = 0 }

  let look calls ticket ending =
    match Eio.Fiber.first (fun () -> Some (Eio.Promise.await ending))
            (fun () -> calls.sleep seconds_at_once; None) with
    | Some result -> Hashtbl.remove calls.open_ ticket; result
    | None -> Context.unfinished ticket

  let begin_ calls act =
    let ending, tell = Eio.Promise.create () in
    calls.last <- calls.last + 1;
    let ticket = calls.last in
    Hashtbl.replace calls.open_ ticket ending;
    Eio.Fiber.fork ~sw:calls.sw (fun () -> Eio.Promise.resolve tell (act ()));
    look calls ticket ending

  let wait calls arguments = match Context.ticket_of_arguments arguments with
    | Error why -> error (Context.wait_tool ^ " " ^ why)
    | Ok ticket ->
      (match Hashtbl.find_opt calls.open_ ticket with
       | Some ending -> look calls ticket ending
       | None -> error (Printf.sprintf "%s: no call goes on under ticket %d" Context.wait_tool ticket))
end

let wait = S.make_tool ~name:Context.wait_tool ~input_schema:Context.wait_input_schema
    ~description:"Wait for the end of a call that the host has a ticket for." ()

module Make (T : Mcp_protocol.Transport.S) = struct
  let serve ~before_read ~name ~version ~max_reply_bytes ~tools answer ~transport =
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
          Ok (bounded ?id ~max_reply_bytes (settled name (fun () -> answer id name arguments)))) server)
        (Generic.create ~name ~version ()) tools in
    Generic.run server ~transport ()

  let run ?(before_read = Fun.id) ?unfinished ~name ~version ~max_reply_bytes ~tools
      (answer : ?id:Mcp_protocol.Jsonrpc.id -> string -> Yojson.Safe.t option -> S.tool_result) ~transport =
    let at_once id called arguments = answer ?id called arguments in
    match unfinished with
    | None -> serve ~before_read ~name ~version ~max_reply_bytes ~tools at_once ~transport
    | Some { tools = long; sleep } ->
      (* The switch ends after the last of these calls, also when nobody can hear
         any more what came of it. *)
      Eio.Switch.run (fun sw ->
          let calls = Calls.create ~sw ~sleep in
          let answer id called arguments =
            if String.equal called Context.wait_tool then Calls.wait calls arguments
            else if List.mem called long then
              Calls.begin_ calls (fun () -> settled called (fun () -> at_once (Some longest_id) called arguments))
            else at_once id called arguments in
          serve ~before_read ~name ~version ~max_reply_bytes ~tools:(wait :: tools) answer ~transport)
end
