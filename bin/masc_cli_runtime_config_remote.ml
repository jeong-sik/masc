(* RFC-0482 §3.2: while the workspace's server runs, it is the one writer of
   runtime.toml. A command that edits the file asks the server for the text it
   reads, edits that text, and saves it back with the revision it read, so the
   server commits, publishes and announces it like any other save. When no
   process holds the workspace's lease, the command writes the file itself:
   then there is no other writer and no reader to tell. A command never writes
   the file while a process holds the lease. *)

module Upgrade = Server_upgrade_preparation

type server =
  { owner : Upgrade.server_listener
  ; origin : string
  ; mutable headers : (string * string) list
  }

type target =
  | Running_server of server
  | No_server

type saved =
  | Unchanged
  | Saved of { path : string }

type unreachable =
  | Server_not_running
  | Server_unavailable of string
  | Session_unavailable

type voice_error =
  | Render_unreachable of unreachable
  | Request_failed of string
  | Render_failed of Masc.Voice_render_error.t
  | Http_status of int
  | Invalid_audio
  | Empty_audio

type transcribe_error =
  | Transcribe_unreachable of unreachable
  | Transcribe_not_sent of string
  | Transcribe_refused of { status : int; sentence : string }
  | Transcribe_unanswered of string
  | Transcribe_failed of Masc.Voice_transcription_failure.t
  | Transcribe_http_status of int
  | Transcribe_unreadable

let raw_path = "/api/v1/runtime/config/raw"
let voice_setup_path = "/api/v1/voice/setup"
let voice_transcribe_path = "/api/v1/voice/transcribe"

(* Which process gets the local-operator session cookie, and whether
   the command may write runtime.toml itself, is what the kernel says of the
   lease of [base_path]. Only the workspace server that the kernel
   names as lease owner and announcer of [port] gets a [Running_server]. The
   file is written locally only when nothing holds the lease; any other owner
   stops the command. The port is read without credentials only for
   [/health/ready]. *)
let find_owner ~unavailable ~no_session ~follow_port ~clock ~base_path ~port =
  let refused reason = Error (unavailable reason) in
  let root = (Host_config.host ()).base_path_lease_root in
  let owner =
    match Upgrade.owner_without_making root ~base_path ~port with
    | Ok (Upgrade.Server_elsewhere { port; _ }) when follow_port ->
      Upgrade.owner_without_making root ~base_path ~port
    | (Ok (Upgrade.Unowned | Upgrade.Server_here _ | Upgrade.Server_elsewhere _
          | Upgrade.Owner_unannounced _) | Error _) as result ->
      result
  in
  match owner with
  | Ok Upgrade.Unowned -> Ok No_server
  | Error unread ->
    refused
      (Printf.sprintf "The owner of %s could not be checked (%s)." base_path
         (Server_startup_takeover.owner_capture_error_to_string unread))
  | Ok (Upgrade.Server_here owner) ->
    let origin = Host_address.loopback_origin ~port:(Upgrade.listener_port owner) in
    (match
       Masc_http_client.get_sync ~clock ~timeout_sec:Masc_http_client.default_request_timeout_sec
         ~url:(origin ^ Server_health_paths.readiness) ~headers:[] ()
     with
     | Ok (200, (_ : string)) ->
       (match Authz_local_operator.read_session ~base_path with
        | Ok cookie ->
          Ok
            (Running_server
               { owner
               ; origin
               ; headers = Masc_cli_owner_upgrade.session_headers ~origin cookie
               })
        | Error _ ->
          (match Upgrade.confirm owner with
           | Error departure -> refused (Upgrade.departure_sentence owner departure)
           | Ok () ->
             (match Masc_cli_owner_upgrade.ensure_local_operator_session ~clock ~origin ~base_path with
              | Ok cookie ->
                Ok
                  (Running_server
                     { owner
                     ; origin
                     ; headers = Masc_cli_owner_upgrade.session_headers ~origin cookie
                     })
              | Error _ -> Error no_session)))
     | Ok ((_ : int), (_ : string)) -> refused "The workspace server is starting. Run this again when it is ready."
     | Error (_ : string) ->
       refused
         (Printf.sprintf
            "The server of %s (pid %d) announces port %d and does not answer there. Run this again \
             when it does."
            base_path (Upgrade.listener_pid owner) (Upgrade.listener_port owner)))
  | Ok ((Upgrade.Server_elsewhere _ | Upgrade.Owner_unannounced _) as owner) ->
    refused
      (Upgrade.owner_sentence ~lease_dir:(Upgrade.lease_directory root ~base_path) ~base_path ~port
         owner)

let find ~clock ~base_path ~port =
  find_owner ~unavailable:Fun.id
    ~no_session:"The workspace server is running, and this command goes through it. No local operator session is available for this workspace."
    ~follow_port:false ~clock ~base_path ~port

let find_to_save ~clock ~base_path ~port =
  find ~clock ~base_path ~port |> Result.map_error (fun why -> why ^ " Nothing was saved.")

let find_voice_server ~clock ~base_path ~port =
  let open Result.Syntax in
  let* target =
    find_owner ~unavailable:(fun why -> Server_unavailable why)
      ~no_session:Session_unavailable ~follow_port:true ~clock ~base_path ~port
  in
  match target with
  | No_server -> Error Server_not_running
  | Running_server server -> Ok server

(* Every send of the bearer asks the kernel again, right
   before it, whether it still names the server [find] found. A command that
   sends several requests, or sends after a long edit, sends nothing more to a
   process that took the port or the lease meanwhile. *)
let checked server ~refused send =
  match Upgrade.confirm server.owner with
  | Ok () -> send ()
  | Error departure ->
    refused (Upgrade.departure_sentence server.owner departure ^ " Nothing more was sent to it.")

let string_field json name =
  match Yojson.Safe.Util.member name json with
  | `String value -> Ok value
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `List _ | `Assoc _ ->
    Error (Printf.sprintf "The server's runtime.toml answer has no %s." name)

let refusal ~action ~status body =
  match Masc.Refusal_sentence.of_body body with
  | Some sentence -> Printf.sprintf "The server refused %s (HTTP %d): %s" action status sentence
  | None -> Printf.sprintf "The server refused %s (HTTP %d)." action status

let error_of_body ~status body = refusal ~action:"the save" ~status body

(* The runtime.toml text the server reads, with the revision and path it read
   it at. *)
type source =
  { text : string
  ; revision : Runtime_config_projection.config_source_revision
  ; path : string
  }

type send_error =
  | Not_acted of string
  | Unanswered of string

let send_error_message = function
  | Not_acted message | Unanswered message -> message

let with_session_refresh_typed ~clock ~status server send =
  let open Result.Syntax in
  let not_acted message = Error (Not_acted message) in
  let request () =
    checked server ~refused:not_acted @@ fun () ->
    send ~headers:server.headers
    |> Result.map_error (fun detail -> Unanswered ("The workspace server did not answer: " ^ detail))
  in
  let* answer = request () in
  let base_path = Upgrade.listener_base_path server.owner in
  if status answer = 401 && Authz_local_operator.has_key ~base_path
  then
    (* The 401 was a request the server did not act on, so a departure found
       here still means nothing was done. *)
    checked server ~refused:not_acted @@ fun () ->
    match
      Masc_cli_owner_upgrade.refresh_local_operator_session
        ~clock ~origin:server.origin ~base_path
    with
    | Error _ -> Ok answer
    | Ok cookie ->
      server.headers <- Masc_cli_owner_upgrade.session_headers ~origin:server.origin cookie;
      request ()
  else Ok answer

let with_session_refresh ~clock ~status server send =
  with_session_refresh_typed ~clock ~status server send |> Result.map_error send_error_message

let get_with_session_refresh ~clock ~url server =
  with_session_refresh ~clock ~status:fst server (fun ~headers ->
    Masc_http_client.get_sync ~clock ~url ~headers ())

let post_json ~clock server ~path body =
  let body = Yojson.Safe.to_string body in
  with_session_refresh_typed ~clock ~status:fst server (fun ~headers ->
    Masc_http_client.post_sync ~clock ~url:(server.origin ^ path) ~headers ~body ())

let render_voice ~clock server ~agent_id ~message =
  let open Result.Syntax in
  let body = Yojson.Safe.to_string (`Assoc [ "agent", `String agent_id; "message", `String message ]) in
  let url = server.origin ^ "/api/v1/voice/render" in
  let* response =
    with_session_refresh ~clock ~status:(fun (response : Masc_http_client.response) -> response.status)
      server (fun ~headers -> Masc_http_client.post_response_sync ~clock ~url ~headers ~body ())
    |> Result.map_error (fun reason -> Request_failed reason)
  in
  let audio =
    List.exists (fun (name, value) ->
      String.equal (String.lowercase_ascii name) "content-type"
      && String.starts_with ~prefix:"audio/" (String.lowercase_ascii value)) response.headers
  in
  match response.status with
  | 200 when not audio -> Error Invalid_audio
  | 200 when response.body = "" -> Error Empty_audio
  | 200 -> Ok response.body
  | (400 | 503) as status ->
    (* Only these route responses carry a typed render failure. A proxy
       response or an unknown error stays an HTTP failure, without its body. *)
    (match Yojson.Safe.from_string response.body with
     | exception Yojson.Json_error _ -> Error (Http_status status)
     | json ->
       (match Masc.Voice_render_error.of_json ~status json with
        | Some reason -> Error (Render_failed reason)
        | None -> Error (Http_status status)))
  | status -> Error (Http_status status)

(* The server answers these before the route runs: it checks who asks, then
   reads the body up to its limit, and only then transcribes. *)
let transcribe_refusal ~status body =
  match status with
  | 401 | 403 ->
    Transcribe_refused { status; sentence = refusal ~action:"the recording" ~status body }
  | 413 ->
    Transcribe_refused
      { status
      ; sentence =
          "The recording is larger than the server takes in one request \
           (transport.max_body_bytes)."
      }
  | status -> Transcribe_http_status status

let transcribe_voice ~clock server ~hints ~content_type ~recording =
  let url =
    Uri.with_query
      (Uri.of_string (server.origin ^ voice_transcribe_path))
      (Voice_transcription_hints.to_query hints)
    |> Uri.to_string
  in
  let answer =
    with_session_refresh_typed ~clock ~status:fst server (fun ~headers ->
      let headers =
        ("content-type", content_type)
        :: List.filter (fun (name, _) -> not (String.equal name "content-type")) headers
      in
      Masc_http_client.post_sync ~clock ~url ~headers ~body:recording ())
  in
  match answer with
  | Error (Not_acted reason) -> Error (Transcribe_not_sent reason)
  | Error (Unanswered reason) -> Error (Transcribe_unanswered reason)
  | Ok (status, body) ->
    (match status, Yojson.Safe.from_string body with
     | 200, json ->
       (match Masc.Voice_bridge.transcript_of_stt_json json with
        | Ok (_ : string) -> Ok json
        | Error (_ : string) -> Error Transcribe_unreadable)
     | status, json ->
       (match Masc.Voice_transcription_failure.of_json json with
        | Some failure -> Error (Transcribe_failed failure)
        | None -> Error (transcribe_refusal ~status body))
     | exception Yojson.Json_error _ ->
       Error (if status = 200 then Transcribe_unreadable else transcribe_refusal ~status body))

let fetch ~clock server =
  let open Result.Syntax in
  let* status, body = get_with_session_refresh ~clock ~url:(server.origin ^ raw_path) server in
  let* json =
    if status = 200 then
      match Yojson.Safe.from_string body with
      | json -> Ok json
      | exception Yojson.Json_error detail -> Error ("The server's runtime.toml answer is not JSON: " ^ detail)
    else Error (error_of_body ~status body)
  in
  let* text = string_field json "source_text" in
  let* revision = string_field json "source_revision" in
  let* revision =
    Runtime_config_projection.config_source_revision_of_hex revision
    |> Result.map_error (fun (_ : Agent_core_sha256.hex_error) ->
      "The server's runtime.toml answer has no readable source_revision.")
  in
  let* path = string_field json "path" in
  Ok { text; revision; path }

type store_error =
  | Changed_on_server
  | Not_stored of string
  | Unanswered of string

let store_error_message = function
  | Changed_on_server ->
    "runtime.toml changed on the server while this command ran. Nothing was saved; run it again."
  | Not_stored message -> message
  | Unanswered detail ->
    "The server's answer to the save did not arrive, so whether it was stored is unknown: " ^ detail

(* Save [edited] over [source] with the revision and path it was read at. A
   save that finds the file changed since is refused by the server (409); the
   command says so rather than retrying a stale edit. *)
let store_source ~clock server source ~edited =
  if String.equal edited source.text then Ok Unchanged
  else
    checked server ~refused:(fun message -> Error (Not_stored message)) @@ fun () ->
    let request =
      Yojson.Safe.to_string
        (`Assoc
           [ "source_text", `String edited
           ; ( "expected_source_revision"
             , `String (Runtime_config_projection.config_source_revision_to_string source.revision) )
           ; "expected_source_path", `String source.path
           ])
    in
    match
      Masc_http_client.post_sync ~clock ~url:(server.origin ^ raw_path) ~headers:server.headers ~body:request ()
    with
    | Error detail -> Error (Unanswered detail)
    | Ok (200, _) -> Ok (Saved { path = source.path })
    | Ok (409, _) -> Error Changed_on_server
    | Ok (status, body) -> Error (Not_stored (error_of_body ~status body))

let store ~clock server source ~edited =
  Result.map_error store_error_message (store_source ~clock server source ~edited)

let save ~clock server ~edit =
  let open Result.Syntax in
  let* source = fetch ~clock server in
  let* edited = edit source.text in
  store ~clock server source ~edited

(* What voice-local-setup decides its changes against: the revision of the
   configuration, the path of voice_config.json when that file is the active
   voice source, and the speaking and listening endpoints by id and kind. A kind
   this binary does not name is [None]: it is still an endpoint the placement has
   to count, and one to write nothing over. *)
type voice_ground =
  { revision : Runtime_config_projection.config_source_revision
  ; standalone : string option
  ; speaking : (string * Voice_config.endpoint_kind option) list
  ; hearing : (string * Voice_config.endpoint_kind option) list
  }

let answer_field name = function
  | `Assoc fields -> List.assoc_opt name fields
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ -> None

let voice_answer_unread what = Error ("The server's voice setup answer has no readable " ^ what ^ ".")

let voice_source json =
  match answer_field "source" json with
  | None | Some `Null -> Ok None
  | Some source ->
    (match answer_field "kind" source with
     | Some (`String "runtime_toml") -> Ok None
     | Some (`String "standalone_json") ->
       (match answer_field "path" source with
        | Some (`String path) -> Ok (Some path)
        | None | Some (`Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `List _ | `Assoc _) ->
          voice_answer_unread "voice_config.json path")
     | None | Some (`Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ | `Assoc _) ->
       voice_answer_unread "source")

let voice_endpoint ~what entry =
  match answer_field "id" entry with
  | Some (`String id) ->
    (match answer_field "kind" entry with
     | Some (`String kind) -> Ok (id, Voice_config.endpoint_kind_of_name kind)
     | None | Some (`Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `List _ | `Assoc _) ->
       voice_answer_unread (what ^ " endpoint kind"))
  | None | Some (`Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `List _ | `Assoc _) ->
    voice_answer_unread (what ^ " endpoint id")

let voice_endpoints ~section ~what json =
  match answer_field section json with
  | None | Some `Null -> Ok []
  | Some answer ->
    (match answer_field "endpoints" answer with
     | Some (`List entries) ->
       List.fold_right
         (fun entry acc ->
            let open Result.Syntax in
            let* rest = acc in
            let* endpoint = voice_endpoint ~what entry in
            Ok (endpoint :: rest))
         entries (Ok [])
     | None | Some (`Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `Assoc _) ->
       voice_answer_unread (what ^ " endpoints"))

(* The ground as the running server holds it, read from its voice route: the
   changes are applied to the server's. *)
let fetch_voice_ground ~clock server =
  let open Result.Syntax in
  let* status, body =
    get_with_session_refresh ~clock ~url:(server.origin ^ voice_setup_path) server
  in
  let* json =
    if status = 200 then
      match Yojson.Safe.from_string body with
      | json -> Ok json
      | exception Yojson.Json_error detail -> Error ("The server's voice setup answer is not JSON: " ^ detail)
    else Error (error_of_body ~status body)
  in
  let* revision =
    match answer_field "revision" json with
    | Some (`String revision) ->
      (match Runtime_config_projection.config_source_revision_of_hex revision with
       | Ok revision -> Ok revision
       | Error (_ : Agent_core_sha256.hex_error) -> voice_answer_unread "revision")
    | None | Some (`Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `List _ | `Assoc _) ->
      voice_answer_unread "revision"
  in
  let* standalone = voice_source json in
  let* speaking = voice_endpoints ~section:"tts" ~what:"speaking" json in
  let* hearing = voice_endpoints ~section:"stt" ~what:"listening" json in
  Ok { revision; standalone; speaking; hearing }

(* Voice setup goes to the server's voice route, not the text route: voice
   also reads voice_config.json, which the text route does not hold. The server
   applies [changes] under its lock against [revision], the revision they were
   decided on, and refuses (409) when the file moved since. *)
let apply_voice_setup ~clock server ~revision changes =
  checked server ~refused:Result.error @@ fun () ->
  let body = Yojson.Safe.to_string (Voice_wizard.request_json ~revision changes) in
  match
    Masc_http_client.post_sync ~clock ~url:(server.origin ^ voice_setup_path) ~headers:server.headers ~body ()
  with
  | Error detail ->
    Error ("The server's answer to the setup did not arrive, so whether it was stored is unknown: " ^ detail)
  | Ok (200, _) -> Ok ()
  | Ok (status, body) -> Error (error_of_body ~status body)

(* The running server as a table edit's store (browser-lane-setup): it reads
   the text the server holds and commits through the text route. The path is
   the one the server read when the store was made; it names the file in
   messages. *)
let table_store ~clock server =
  let open Result.Syntax in
  let* first = fetch ~clock server in
  let observation_of (source : source) = Runtime_config_projection.config_observation ~path:source.path source.text in
  Ok
    { Masc.Runtime_table_edit.path = first.path
    ; observe =
        (fun () ->
          fetch ~clock server
          |> Result.map observation_of
          |> Result.map_error (fun reason -> Masc.Runtime_table_edit.Unreadable { path = first.path; reason }))
    ; commit =
        (fun ~revision ~edit ->
          match fetch ~clock server with
          | Error reason -> Error (Masc.Runtime_table_edit.Not_written reason)
          | Ok source ->
            if not
                 (Runtime_config_projection.equal_config_source_revision
                    (observation_of source).source_revision
                    revision)
            then Error Masc.Runtime_table_edit.Changed_meanwhile
            else (
              match edit source.text with
              | Error error -> Error (Masc.Runtime_table_edit.Edit_refused error)
              | Ok edited ->
                (match store_source ~clock server source ~edited with
                 | Ok (Saved _ | Unchanged) -> Ok ()
                 | Error Changed_on_server -> Error Masc.Runtime_table_edit.Changed_meanwhile
                 | Error (Not_stored message) -> Error (Masc.Runtime_table_edit.Not_written message)
                 (* The answer was lost: what the server holds now says whether
                    the edit landed. *)
                 | Error (Unanswered detail) ->
                   (match fetch ~clock server with
                    | Ok now when String.equal now.text edited -> Ok ()
                    | Ok now when String.equal now.text source.text ->
                      Error (Masc.Runtime_table_edit.Not_written ("the server did not answer the save: " ^ detail))
                    | Ok (_ : source) ->
                      Error
                        (Masc.Runtime_table_edit.Outcome_unknown
                           ("the server did not answer the save, and runtime.toml has changed since: " ^ detail))
                    | Error reason ->
                      Error
                        (Masc.Runtime_table_edit.Outcome_unknown
                           ("the server did not answer the save, and could not be read again: " ^ reason))))))
    }

(* The Eio context the HTTP client needs, for a command that otherwise runs
   without one. *)
let with_client f =
  Eio_main.run (fun env ->
    Eio.Switch.run (fun sw ->
      Eio_context.set_env env;
      Eio_context.set_switch sw;
      Eio_context.set_net (Eio.Stdenv.net env);
      Eio_context.set_clock (Eio.Stdenv.clock env);
      Masc_http_client.with_scoped_pool ~sw ~env (fun () -> f ~clock:(Eio.Stdenv.clock env))))

module Sample = Masc.Runtime_token_sample
module Sample_client = Masc.Runtime_sample_client

let receipt_body ~clock server id =
  let open Result.Syntax in
  let* status, body = get_with_session_refresh ~clock ~url:(server.origin ^ Sample.receipt_url id) server in
  match status with
  | 200 -> Ok body
  | 404 -> Error "The workspace has no recorded sample for this request ID."
  | _ -> Error (Printf.sprintf "The workspace could not read the sample receipt (HTTP %d)." status)

let sample_receipt ~clock server id =
  Result.bind (receipt_body ~clock server id) (Sample_client.parse_receipt id)

(* A request whose answer streams is sent once: the cached cookie is refreshed
   on a read before it. *)
let with_confirmed_session ~clock server send =
  let open Result.Syntax in
  let* status, _ =
    get_with_session_refresh ~clock ~url:(server.origin ^ "/auth/session") server
  in
  let* () =
    if status = 200 then Ok ()
    else Error (Printf.sprintf "The workspace server did not confirm the local operator session (HTTP %d)." status)
  in
  checked server ~refused:Result.error send

let post_events ~clock server ~path ~body ~on_chunk =
  Masc_http_client.request_stream ~clock ~idle_timeout_sec:Float.infinity
    ~retention:Masc_http_client.Pool.Discard_body ~method_:`POST
    ~url:(server.origin ^ path)
    ~headers:(("accept", "text/event-stream") :: server.headers)
    ~body ~on_chunk ()

let sample ~clock server ~request_id ~request ~emit =
  with_confirmed_session ~clock server (fun () ->
    Sample_client.submit ~request_id ~request ~emit ~lookup:(receipt_body ~clock server)
      ~post:(post_events ~clock server ~path:Sample.path))

let post_json_events ~clock server ~path body ~emit =
  with_confirmed_session ~clock server (fun () ->
    let decoder = Sse_wire.create_decoder () in
    let on_chunk chunk =
      List.iter
        (fun ({ data; id = _ } : Sse_wire.frame) -> emit (Yojson.Safe.from_string data))
        (Sse_wire.feed decoder chunk)
    in
    match post_events ~clock server ~path ~body:(Yojson.Safe.to_string body) ~on_chunk with
    | Ok (Masc_http_client.Pool.Streamed _) -> Ok ()
    | Ok (Masc_http_client.Pool.Buffered { status; body; _ }) ->
      Error (refusal ~action:"the request" ~status body)
    | Error failure -> Error (Masc_http_client.failure_to_string failure)
    | exception Yojson.Json_error detail ->
      Error ("The workspace server sent an event that is not JSON: " ^ detail))
