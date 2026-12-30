open Masc_tui_core
open Masc_tui_net
open Masc_tui_protocol
open Masc_tui_store

let chat_stream_header_timeout_sec = 45.0

let is_terminal_setup_login_status status =
  Wire_setup_login.is_terminal_setup_login_status
    (Wire_setup_login.classify_setup_login_status status)

let run_setup_login_stream
    ?(on_output = fun ~text:_ ~auth_url:_ ~device_code:_ -> ())
    ?(on_input_ready = fun ~login_id:_ -> ())
    ~on_interrupted
    ~(publish :
       (Wire_setup_login.setup_login_receipt, Msg.http_error) result -> unit)
    ~(stream : on_chunk:(string -> unit) -> (unit, Msg.http_error) result) () :
    unit =
  let sse_decoder = Sse_wire.create_decoder () in
  let terminal_published = ref false in
  let last_login_id = ref None in
  let interrupt error =
    match !last_login_id with
    | Some login_id -> on_interrupted ~login_id error
    | None -> publish (Error error)
  in
  let string_field fields key =
    match List.assoc_opt key fields with
    | Some (`String s) when not (String.equal (String.trim s) "") ->
        Some (String.trim s)
    | Some _ | None -> None
  in
  let first_string_field fields keys =
    List.find_map (fun k -> string_field fields k) keys
  in
  (* Where to sign in: what the server names, or else what the text holds. *)
  let page fields keys ~text =
    Option.bind
      (match first_string_field fields keys with
      | Some _ as address -> address
      | None -> Wire_setup_login.extract_https_url text)
      External_url.of_string
  in
  let update_login_id fields =
    match string_field fields "login_id" with
    | Some id -> last_login_id := Some id
    | None -> ()
  in
  let on_chunk raw =
    let frames = Sse_wire.feed_named sse_decoder raw in
    List.iter
      (fun (event, (frame : Sse_wire.frame)) ->
        if !terminal_published then () else
        let ev_name =
          Option.map
            (fun s -> String.lowercase_ascii (String.trim s))
            event
        in
        match ev_name with
        | Some "input_ready" ->
            (* The server sends {} on the stream of the login it belongs
               to. A damaged frame cannot release an outstanding write. *)
            (match Yojson.Safe.from_string frame.data with
            | `Assoc [] -> on_input_ready ~login_id:!last_login_id
            | `Assoc [ ("login_id", `String id) ]
              when Option.equal String.equal !last_login_id (Some id) ->
                on_input_ready ~login_id:(Some id)
            | _ -> ()
            | exception Yojson.Json_error _ -> ())
        | Some "auth_url" -> (
            match Yojson.Safe.from_string frame.data with
            | `Assoc fields ->
                update_login_id fields;
                let text =
                  Option.value (string_field fields "text") ~default:""
                in
                let auth_url = page fields [ "url"; "auth_url" ] ~text in
                if (not (String.equal text "")) || Option.is_some auth_url then
                  on_output ~text ~auth_url ~device_code:None
            | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _
            | `List _ ->
                ()
            | exception Yojson.Json_error _ -> ())
        | Some "device_code" -> (
            match Yojson.Safe.from_string frame.data with
            | `Assoc fields ->
                update_login_id fields;
                let text =
                  Option.value (string_field fields "text") ~default:""
                in
                let device_code =
                  match first_string_field fields [ "code"; "device_code" ] with
                  | Some _ as c -> c
                  | None -> Wire_setup_login.extract_device_code text
                in
                let auth_url =
                  page fields [ "verification_uri"; "url"; "auth_url" ] ~text
                in
                if
                  (not (String.equal text ""))
                  || Option.is_some auth_url
                  || Option.is_some device_code
                then on_output ~text ~auth_url ~device_code
            | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _
            | `List _ ->
                ()
            | exception Yojson.Json_error _ -> ())
        | Some _ | None -> (
            match Yojson.Safe.from_string frame.data with
            | json -> (
                match Wire_setup_login.decode_setup_login_receipt json with
                | Ok receipt ->
                    last_login_id := Some receipt.login_id;
                    if is_terminal_setup_login_status receipt.status then (
                      terminal_published := true;
                      publish (Ok receipt))
                    else publish (Ok receipt)
                | Error _ -> (
                    match json with
                    | `Assoc fields -> (
                        update_login_id fields;
                        match
                          ( ev_name
                          , first_string_field fields [ "error"; "message" ] )
                        with
                        | Some "error", Some err_msg ->
                            terminal_published := true;
                            interrupt (Msg.Transport (Health.Other_io err_msg))
                        | (Some _ | None), (Some _ | None) ->
                            (* Rely exclusively on server-side auth_url and
                               device_code SSE events so partial PTY/pipe
                               chunks never race ahead with truncated URLs or
                               false-positive device codes. *)
                            let text =
                              Option.value (string_field fields "text")
                                ~default:""
                            in
                            if not (String.equal text "") then
                              on_output ~text ~auth_url:None ~device_code:None)
                    | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _
                    | `String _ | `List _ ->
                        ()))
            | exception Yojson.Json_error _ -> ()))
      frames
  in
  let stream_res = stream ~on_chunk in
  if not !terminal_published then
    match stream_res, !last_login_id with
    | Error err, _ -> interrupt err
    | Ok (), Some _ -> interrupt (Msg.Transport Health.Stream_eof)
    | Ok (), None ->
        publish (Error (Msg.Decode_error "setup login stream closed without a login receipt"))

(* A chat operation keeps running when its stream drops: the server journals
   every event and answers a re-POST of the same request with the frames
   from [since_seq] on, that event included, before going live
   (Server_routes_http_keeper_stream serve_accepted_chat). The re-POST sends
   the seq of the last frame's position, and the store drops the frames at
   or before positions it already applied. Every acceptance allows this
   replay, including a settled operation whose response was cut before the
   terminal. A failure before acceptance stays the submit's own error. *)
let chat_reattach_backoff_s = [| 1.0; 2.0; 4.0; 8.0; 15.0 |]

let chat_reattach_delay ~(acceptance : Keeper_chat_operation.State_name.t option)
    ~terminal_seen ~reattaches (result : (unit, Msg.http_error) result) =
  if Option.is_none acceptance || terminal_seen
     || reattaches >= Array.length chat_reattach_backoff_s
  then None
  else
    match result with
    | Ok () -> Some chat_reattach_backoff_s.(reattaches)
    | Error err when Msg.http_error_retryable err ->
        Some chat_reattach_backoff_s.(reattaches)
    | Error _ -> None

(* The guard names the server process that accepted a request. A reattach
   goes out only while the endpoint still names the same instance: a
   restarted server is another instance and a new epoch, where the store asks
   how the request stands. Until /health names the new instance the guard
   still names the old one, so a reattach can reach the restarted server; it
   answers 409, which moves the epoch the same way. A request sent before
   /health named an instance is not reattached. *)
let chat_reattach_same_instance ~(submitted_to : Http_client.workspace_guard)
    (current : Http_client.workspace_guard) =
  match
    ( submitted_to.Http_client.expected_instance,
      current.Http_client.expected_instance )
  with
  | Some held, Some now -> String.equal held now
  | Some _, None | None, Some _ | None, None -> false

let run_chat_stream_result fn =
  try fn () with
  | Eio.Cancel.Cancelled _ as ex -> raise ex
  | Io_domain.Closed as ex -> raise ex
  | ex -> Error (Msg.Transport (Health.Other_io (Printexc.to_string ex)))

let run_github_login_stream ~publish_chunk ~publish_done ~stream =
  let sse_decoder = Sse_wire.create_decoder () in
  let final_obs = ref None in
  let final_err = ref None in
  let on_chunk raw =
    let frames = Sse_wire.feed sse_decoder raw in
    List.iter
      (fun (frame : Sse_wire.frame) ->
        match Yojson.Safe.from_string frame.data with
        | json -> (
            let has_key k =
              match json with
              | `Assoc fields -> List.mem_assoc k fields
              | _ -> false
            in
            if has_key "observation" || has_key "stored" then (
              let obs_json =
                match json with
                | `Assoc fields -> (
                    match List.assoc_opt "observation" fields with
                    | Some o -> o
                    | None -> json)
                | _ -> json
              in
              match
                Wire_keeper_oauth.decode_github_identity obs_json
              with
              | Ok obs -> final_obs := Some obs
              | Error reason ->
                  final_err :=
                    Some ("github identity decode: " ^ reason))
            else if has_key "text" then (
              match Wire_common.optional_nonblank_string json "text" with
              | Ok (Some text) -> publish_chunk text
              | Ok None | Error _ -> ())
            else if has_key "message" || has_key "error" then
              let msg =
                match
                  Wire_common.optional_nonblank_string json "message"
                with
                | Ok (Some m) -> m
                | Ok None | Error _ -> (
                    match
                      Wire_common.optional_nonblank_string json "error"
                    with
                    | Ok (Some m) -> m
                    | Ok None | Error _ -> "github login error")
              in
              final_err := Some msg
            else ())
        | exception Yojson.Json_error _ ->
            if not (String.equal (String.trim frame.data) "") then
              publish_chunk frame.data)
      frames
  in
  let res = run_chat_stream_result (fun () -> stream ~on_chunk) in
  let error =
    match !final_err, res with
    | Some e, _ -> Some e
    | None, Error err -> Some (Msg.http_error_detail err)
    | None, Ok () -> None
  in
  publish_done ~observation:!final_obs ~error

(* Reads the named events of a posted stream until it ends. One that cannot be
   read ends it. *)
let follow_events t ~path ~body ~decode ~told =
  let exception Unreadable of string in
  let decoder = Sse_wire.create_decoder () in
  let read (event, (frame : Sse_wire.frame)) =
    let event = Option.to_result ~none:"an event without a name" event in
    Result.bind event (fun event ->
        match Yojson.Safe.from_string frame.data with
        | json -> decode ~event json
        | exception Yojson.Json_error problem -> Error problem)
  in
  let on_chunk raw =
    List.iter
      (fun frame ->
        match read frame with
        | Ok news -> told news
        | Error problem -> raise (Unreadable problem))
      (Sse_wire.feed_named decoder raw)
  in
  match
    Http_client.post_stream ~io:t.Executor_state.io ~clock:t.Executor_state.clock ~content_type:"application/json"
      ~body:(Yojson.Safe.to_string body)
      ~on_response:(fun ~status:_ ~headers:_ -> ())
      ~on_chunk (Executor_state.current_endpoint t) ~path
  with
  | result -> Result.map_error Executor_http.msg_error_of_http result
  | exception Unreadable problem -> Error (Msg.Decode_error problem)

let hang_up_models t =
  Option.iter
    (fun stop -> Eio.Promise.resolve stop ())
    (Atomic.exchange t.Executor_state.models_stream_stop None)

(* The Models screen follows one stream at a time. *)
let follow_for_models t ~epoch ~attempt ~path ~body ~decode ~told ~ended =
  hang_up_models t;
  let stopped, stop = Eio.Promise.create () in
  Atomic.set t.Executor_state.models_stream_stop (Some stop);
  let publish news =
    Ui_bus.publish_stream_receipt t.Executor_state.bus (Msg.Models_told { epoch; attempt; news })
  in
  Executor_state.fork_safe t (fun () ->
      Eio.Fiber.first
        (fun () ->
          publish
            (ended
               (follow_events t ~path ~body ~decode ~told:(fun news ->
                    publish (told news)))))
        (fun () -> Eio.Promise.await stopped))

let execute_post_stream t ~epoch req =
  match req with
  | Cmd.Stream_keeper_chat { request; is_btw } ->
      let submitted_to = Executor_state.current_endpoint t in
      Executor_state.fork_safe t (fun () ->
          (* Written from the stream's chunk callback, read between attempts. *)
          let acceptance = Atomic.make None in
          let terminal_seen = Atomic.make false in
          let last_position = Atomic.make None in
          let note_frame_position = function
            | None -> ()
            | Some position -> (
                match Atomic.get last_position with
                | Some held when Chat_frame_position.compare held position >= 0 -> ()
                | Some _ | None -> Atomic.set last_position (Some position))
          in
          let resume_seq () =
            match Atomic.get last_position with
            | Some (position : Chat_frame_position.t) -> Some position.seq
            | None -> request.since_seq
          in
          (* A chat frame's id is its position; any other id is refused
             with the frame. *)
          let frame_position (frame : Sse_wire.frame) =
            match frame.id with
            | None -> Ok None
            | Some id -> (
                match Chat_frame_position.of_sse_id id with
                | Some position -> Ok (Some position)
                | None -> Error "SSE frame id is not a chat frame position")
          in
          let publish_chunk ?(receipt = false) ~position chunk =
            let publish =
              if receipt then Ui_bus.publish_stream_receipt else Ui_bus.publish_stream
            in
            publish t.Executor_state.bus
              (Msg.Chat_stream_chunk
                 {
                   epoch;
                   keeper = request.keeper_name;
                   request_id = request.request_id;
                   is_btw;
                   position;
                   chunk;
                 })
          in
          let publish_warning reason =
            Ui_bus.publish_stream t.Executor_state.bus
              (Msg.Chat_stream_decode_warning
                 {
                   epoch;
                   keeper = request.keeper_name;
                   request_id = request.request_id;
                   reason;
                 })
          in
          let on_response ~status:_ ~headers:_ = () in
          let on_chunk sse_decoder raw =
            let frames = Sse_wire.feed sse_decoder raw in
            List.iter
              (fun (frame : Sse_wire.frame) ->
                match frame_position frame with
                | Error reason -> publish_warning reason
                | Ok position -> (
                  note_frame_position position;
                  match Yojson.Safe.from_string frame.data with
                  | json -> (
                      match Wire_chat_stream.decode_chat_stream_chunk json with
                      | Ok Wire_chat_stream.Chunk_ignored -> ()
                      | Ok (Wire_chat_stream.Chunk_accepted { state; _ } as chunk) ->
                          Atomic.set acceptance (Some state);
                          publish_chunk ~position chunk
                      (* A refused re-POST also arrives as an error frame. It
                         shows as the request's failure, and the history read
                         the store sends with it clears that failure once the
                         reply is persisted. *)
                      | Ok
                          (( Wire_chat_stream.Chunk_turn_done _
                           | Wire_chat_stream.Chunk_run_cancelled _
                           | Wire_chat_stream.Chunk_error _ )
                           as chunk) ->
                          Atomic.set terminal_seen true;
                          publish_chunk ~receipt:true ~position chunk
                      | Ok
                          (( Wire_chat_stream.Chunk_run_started _
                           | Wire_chat_stream.Chunk_runtime_attempt_started _
                           | Wire_chat_stream.Chunk_provider_retry _
                           | Wire_chat_stream.Chunk_continuation_checkpoint _
                           | Wire_chat_stream.Chunk_native_tool_progress _
                           | Wire_chat_stream.Chunk_tool_approval_event _
                           | Wire_chat_stream.Chunk_stream_protocol_error _
                           | Wire_chat_stream.Chunk_text_delta _
                           | Wire_chat_stream.Chunk_thinking_delta _
                           | Wire_chat_stream.Chunk_thinking_snapshot _
                           | Wire_chat_stream.Chunk_model_content _
                           | Wire_chat_stream.Chunk_model_response_start _
                           | Wire_chat_stream.Chunk_model_response_stop _
                           | Wire_chat_stream.Chunk_tool_start _
                           | Wire_chat_stream.Chunk_tool_args _
                           | Wire_chat_stream.Chunk_tool_block_end _
                           | Wire_chat_stream.Chunk_tool_end _
                           | Wire_chat_stream.Chunk_tool_quarantined _
                           | Wire_chat_stream.Chunk_batch_bound _
                           | Wire_chat_stream.Chunk_external_effect_completed _
                           | Wire_chat_stream.Chunk_reply_details _
                           | Wire_chat_stream.Chunk_attachment _
                           | Wire_chat_stream.Chunk_media_delta _ ) as chunk) ->
                          publish_chunk ~position chunk
                      | Error reason -> publish_warning reason)
                  | exception Yojson.Json_error msg ->
                      publish_warning ("invalid JSON SSE frame: " ^ msg)))
              frames
          in
          let attempt ep ~since_seq =
            let body =
              Wire_chat_submit.encode_chat_submit_request { request with since_seq }
              |> Yojson.Safe.to_string
            in
            Http_client.post_stream ~io:t.Executor_state.io ~clock:t.Executor_state.clock
              ~header_timeout_sec:chat_stream_header_timeout_sec
              ~content_type:"application/json" ~body ~on_response
              ~on_chunk:(on_chunk (Sse_wire.create_decoder ()))
              ep ~path:Wire_chat_submit.keeper_chat_stream_path
            |> Result.map_error Executor_http.msg_error_of_http
          in
          let rec run ep ~reattaches ~since_seq =
            let result = attempt ep ~since_seq in
            match
              chat_reattach_delay ~acceptance:(Atomic.get acceptance)
                ~terminal_seen:(Atomic.get terminal_seen) ~reattaches result
            with
            | None -> result
            | Some delay_s ->
                Eio.Time.sleep t.Executor_state.clock delay_s;
                let retry current =
                  if chat_reattach_same_instance
                       ~submitted_to:submitted_to.Http_client.guard
                       current.Http_client.guard
                  then run current ~reattaches:(reattaches + 1) ~since_seq:(resume_seq ())
                  else result
                in
                Option.value ~default:result
                  (Executor_state.with_sender t ~epoch ~sender:submitted_to retry)
          in
          let result =
            run_chat_stream_result (fun () ->
                run submitted_to ~reattaches:0 ~since_seq:request.since_seq)
          in
          Ui_bus.publish_stream_receipt t.Executor_state.bus
            (Msg.Chat_stream_done
               {
                 epoch;
                 keeper = request.keeper_name;
                 request_id = request.request_id;
                 is_btw;
                 result;
               }))
  | Cmd.Stream_github_login { keeper } ->
      Executor_state.fork_safe t (fun () ->
          let ep = Executor_state.current_endpoint t in
          let path = Wire_keeper_oauth.github_login_path ~keeper in
          let on_response ~status:_ ~headers:_ = () in
          run_github_login_stream
            ~publish_chunk:(fun text ->
              Ui_bus.publish_stream t.Executor_state.bus
                (Msg.Github_login_chunk { epoch; keeper; text }))
            ~publish_done:(fun ~observation ~error ->
              Ui_bus.publish_stream_receipt t.Executor_state.bus
                (Msg.Github_login_done { epoch; keeper; observation; error }))
            ~stream:(fun ~on_chunk ->
              Http_client.post_stream ~io:t.Executor_state.io ~clock:t.Executor_state.clock
                ~content_type:"application/json" ~body:"{}" ~on_response
                ~on_chunk ep ~path
              |> Result.map_error Executor_http.msg_error_of_http))
  | Cmd.Stream_model_login { attempt; start } ->
      follow_for_models t ~epoch ~attempt ~path:Wire_model_login.start_path
        ~body:(Wire_model_login.start_body start) ~decode:Wire_model_login.decode
        ~told:(fun told -> Msg.Login_told told)
        ~ended:(fun result -> Msg.Login_ended result)
  | Cmd.Stream_model_check { attempt; steps } ->
      follow_for_models t ~epoch ~attempt ~path:Wire_model_check.path
        ~body:(Wire_model_check.body steps) ~decode:Wire_model_check.decode
        ~told:(fun event -> Msg.Check_told event)
        ~ended:(fun result -> Msg.Check_ended result)
