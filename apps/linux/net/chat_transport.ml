open Masc_desktop_chat

type server = {
  base_uri : Uri.t;
  token : string;
}

let stream_path = [ "api"; "v1"; "keepers"; "chat"; "stream" ]
type timeouts = {
  idle_s : float;
  read_s : float;
}

let default_timeouts = { idle_s = 60.0; read_s = 30.0 }

let is_unreserved byte =
  (byte >= 'A' && byte <= 'Z')
  || (byte >= 'a' && byte <= 'z')
  || (byte >= '0' && byte <= '9')
  || byte = '-' || byte = '.' || byte = '_' || byte = '~'

let encode_segment segment =
  let encoded = Buffer.create (String.length segment) in
  String.iter
    (fun byte ->
      if is_unreserved byte then Buffer.add_char encoded byte
      else Buffer.add_string encoded (Printf.sprintf "%%%02X" (Char.code byte)))
    segment;
  Buffer.contents encoded

let lookup_path ~keeper ~request_id = [ "api"; "v1"; "keepers"; keeper; "chat"; "operations"; request_id ]

(* Built as a string: Uri.with_path decodes the path and encodes it again
   by its own rules, which sent a ":" out bare (review finding). Uri.path
   gives the base path already encoded. *)
let target server segments =
  let base = Uri.path server.base_uri in
  let base = if String.ends_with ~suffix:"/" base then String.sub base 0 (String.length base - 1) else base in
  String.concat "/" (base :: List.map encode_segment segments)

let headers server ~accept =
  [ ("authorization", "Bearer " ^ server.token); ("accept", accept) ]

(* The inputs of an event-stream body, pulled one at a time. *)
let event_inputs clock ~idle_s body =
  let chunks = Piaf.Body.to_string_stream body in
  let parser = Sse.create () in
  let pending = Queue.create () in
  let finished = ref false in
  let take_events chunk =
    (* A malformed event ends the response: nothing after it is read. *)
    List.iter
      (fun event ->
        if not !finished then
          match Received_frame.of_event event with
          | Ok (Frame received) -> Queue.push (Chat_operation.Frame received) pending
          | Ok (Unrecognized unrecognized) -> Queue.push (Chat_operation.Unrecognized_frame unrecognized) pending
          | Error error ->
            Queue.push (Chat_operation.Malformed_event error) pending;
            finished := true)
      (Sse.feed parser chunk)
  in
  let rec next () =
    match Queue.take_opt pending with
    | Some input -> Some input
    | None when !finished -> None
    | None -> (
      match Eio.Time.with_timeout clock idle_s (fun () -> Ok (Piaf.Stream.take chunks)) with
      | Ok (Some chunk) ->
        take_events chunk;
        next ()
      | Ok None -> (
        finished := true;
        (* The body ended: cleanly ends the pull, which the runner takes
           as Stream_ended; a broken one says how. *)
        match Piaf.Body.closed body with
        | Ok () -> None
        | Error error -> Some (Chat_operation.Disconnected (Unreachable (Piaf.Error.to_string error))))
      | Error `Timeout ->
        finished := true;
        Some (Chat_operation.Disconnected Went_quiet))
  in
  next

let one input =
  let given = ref false in
  fun () ->
    if !given then None
    else begin
      given := true;
      Some input
    end

(* Opens a connection to the server and runs [request] on it, the two
   within [timeout_s] together, then [use] on what came back.

   piaf keeps a fiber on the switch while a response body is left unread
   (a run ended mid-stream, or a 401 whose body nobody reads), and
   [Piaf.Client.shutdown] does not end it, so a normal return would wait
   on that fiber forever. Raising the answer out of the switch cancels
   every fiber on it and closes the socket; lib/masc_http_client/pool.ml
   closes a client's scope the same way (Client_scope_closed). An
   exception that a fiber raises while it is cancelled comes out with the
   answer as Eio.Exn.Multiple and is not caught here: a teardown that
   fails is a bug to see. *)
let with_connection (type answer) env server ~timeout_s request
    (use : (_, Chat_operation.interruption) result -> answer) : answer =
  let exception Finished of answer in
  let clock = Eio.Stdenv.clock env in
  match
    Eio.Switch.run @@ fun sw ->
    let reached =
      Eio.Time.with_timeout clock timeout_s (fun () ->
          match Piaf.Client.create ~sw env server.base_uri with
          | Error error -> Ok (Error (Chat_operation.Unreachable (Piaf.Error.to_string error)))
          | Ok client -> Ok (request client))
    in
    match reached with
    | Error `Timeout -> raise (Finished (use (Error Chat_operation.Went_quiet)))
    | Ok reached -> raise (Finished (use reached))
  with
  | answer -> answer
  | exception Finished answer -> answer

let unreachable error = Error (Chat_operation.Unreachable (Piaf.Error.to_string error))

let post env ~timeouts server ~body pull_inputs =
  let clock = Eio.Stdenv.clock env in
  let headers = ("content-type", "application/json") :: headers server ~accept:Http_answer.event_stream_type in
  with_connection env server ~timeout_s:timeouts.idle_s
    (fun client ->
      match Piaf.Client.post client ~headers ~body:(Piaf.Body.of_string body) (target server stream_path) with
      | Ok response -> Ok response
      | Error error -> unreachable error)
  @@ function
  | Error why -> pull_inputs (one (Chat_operation.Disconnected why))
  | Ok response -> (
    let status = Piaf.Status.to_code (Piaf.Response.status response) in
    let content_type = Piaf.Headers.get (Piaf.Response.headers response) "content-type" in
    match Http_answer.stream_input ~status ~content_type with
    | Some input -> pull_inputs (one input)
    | None -> pull_inputs (event_inputs clock ~idle_s:timeouts.idle_s (Piaf.Response.body response)))

let look_up env ~timeouts server ~keeper ~request_id =
  with_connection env server ~timeout_s:timeouts.read_s
    (fun client ->
      match
        Piaf.Client.get client ~headers:(headers server ~accept:"application/json")
          (target server (lookup_path ~keeper ~request_id))
      with
      | Error error -> unreachable error
      | Ok response -> (
        match Piaf.Body.to_string (Piaf.Response.body response) with
        | Error error -> unreachable error
        | Ok body -> Ok (Piaf.Status.to_code (Piaf.Response.status response), body)))
  @@ function
  | Error why -> Chat_operation.No_answer why
  | Ok (status, body) -> Http_answer.lookup ~keeper ~request_id ~status ~body

let make ?(timeouts = default_timeouts) env server : Operation_runner.transport =
  {
    with_post = (fun ~body pull_inputs -> post env ~timeouts server ~body pull_inputs);
    look_up = (fun ~keeper ~request_id -> look_up env ~timeouts server ~keeper ~request_id);
    sleep_ms = (fun ms -> Eio.Time.sleep (Eio.Stdenv.clock env) (float_of_int ms /. 1000.));
  }
