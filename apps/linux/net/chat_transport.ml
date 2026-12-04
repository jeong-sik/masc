open Masc_desktop_chat

type server = Http_exchange.server = {
  base_uri : Uri.t;
  credential : Http_exchange.credential;
}

let stream_path = [ "api"; "v1"; "keepers"; "chat"; "stream" ]
let lookup_path ~keeper ~request_id = [ "api"; "v1"; "keepers"; keeper; "chat"; "operations"; request_id ]

type timeouts = {
  idle_s : float;
  read_s : float;
}

let default_timeouts = { idle_s = 60.0; read_s = 30.0 }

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

let post env ~timeouts server ~body pull_inputs =
  let clock = Eio.Stdenv.clock env in
  let headers =
    ("content-type", "application/json")
    :: Http_exchange.headers server ~exchange:Change ~accept:Http_answer.event_stream_type
  in
  Http_exchange.with_connection env server.base_uri ~timeout_s:timeouts.idle_s
    (fun client ->
      match
        Piaf.Client.post client ~headers ~body:(Piaf.Body.of_string body) (Http_exchange.target server stream_path)
      with
      | Ok response -> Ok response
      | Error error -> Http_exchange.unreachable error)
  @@ function
  | Error why -> pull_inputs (one (Chat_operation.Disconnected why))
  | Ok response -> (
    let status = Piaf.Status.to_code (Piaf.Response.status response) in
    let content_type = Piaf.Headers.get (Piaf.Response.headers response) "content-type" in
    match Http_answer.stream_input ~status ~content_type with
    | Some input -> pull_inputs (one input)
    | None -> pull_inputs (event_inputs clock ~idle_s:timeouts.idle_s (Piaf.Response.body response)))

let look_up env ~timeouts server ~keeper ~request_id =
  match
    Http_exchange.get env server ~timeout_s:timeouts.read_s
      (Http_exchange.target server (lookup_path ~keeper ~request_id))
  with
  | Error why -> Chat_operation.No_answer why
  | Ok (status, body) -> Http_answer.lookup ~keeper ~request_id ~status ~body

let make ?(timeouts = default_timeouts) env server : Operation_runner.transport =
  {
    with_post = (fun ~body pull_inputs -> post env ~timeouts server ~body pull_inputs);
    look_up = (fun ~keeper ~request_id -> look_up env ~timeouts server ~keeper ~request_id);
    sleep_ms = (fun ms -> Eio.Time.sleep (Eio.Stdenv.clock env) (float_of_int ms /. 1000.));
  }
