(** Voice audio clip HTTP surface.

    Serves synthesized TTS clips to a connected dashboard browser by
    capability token, so the browser plays the utterance instead of relying
    on the server host's speakers ([Voice_bridge_core.run_local_playback]).

      GET /api/v1/voice/audio/<token>

    The token is the 128-bit [Random_id.hex] filename written by
    [Voice_bridge_transport.make_audio_file]. Token = filename = HTTP
    capability: no per-clip ACL table, no agent identity in the URL (the
    legacy [<ts>_<agent>.mp3] name was enumerable).

    Any caller reads the route ([Ready_read_anyone]): the unguessable token is the capability,
    and the browser <audio> element cannot send a bearer token in its request
    headers. Artifact digests are content identifiers, not authorization
    capabilities.

    Response (200): raw bytes, Content-Type audio/mpeg. NOT a JSON envelope:
    the dashboard fetches this URL directly from an [<audio>]/[Audio]
    element, which needs the media bytes, not a wrapped payload.

   Errors:
      400 — token malformed (not 32 hex chars)
      404 — clip not on disk (never synthesized, or reaped by the 24h TTL of
            [Voice_bridge.cleanup_old_audio_files])
      503 — base path unresolvable *)

open Server_utils
open Server_auth

module Http = Http_server_eio

(* The clip a token names, under the same audio dir
   [Voice_bridge_transport.make_audio_file] writes to. Reuses
   [Voice_bridge_core.find_clip] so this route and the synthesis side cannot
   drift apart — including on the container, which the endpoint that spoke
   decides: say writes WAVE, the HTTP providers answer MP3. *)
let find_clip ~token =
  Voice_bridge_core.find_clip ~dir:(Voice_bridge_core.audio_dir ()) ~token

let serve_clip ~token request reqd =
  match find_clip ~token with
  | None ->
    (* Never synthesized, or reaped by the 24h TTL reaper. Text-only render
       remains the dashboard fallback, so 404 is not a hard failure. *)
    respond_public_read_json_value ~status:`Not_found request reqd
      (`Assoc [ ("error", `String "not found"); ("token", `String token) ])
  | Some (path, format) -> (
    (* Raw bytes — the dashboard's <audio>/Audio element fetches this URL
       directly. [Fs_compat.load_file] returns the encoded bytes as a string;
       neither container has an OCaml-string encoding hazard. content-length
       is explicit to avoid chunked encoding, which some clients mishandle
       for media. The content type is the format found on disk, so a player
       is never told MP3 about WAVE bytes. *)
    let body = Fs_compat.load_file path in
    Http.Response.bytes ~content_type:(Voice_bridge_core.clip_content_type format)
      ~headers:(public_read_cors_headers request) body reqd)


(* Owner-route JSON respond helper. Unlike [respond_public_read_json_value],
   this adds no public-read capability headers: the transcribe route is
   owner-bearer-gated, not token-capability-gated. *)
let respond_json ?(status = `OK) ~request reqd json =
  Http.Response.json_value ~status ~compress:true ~request json reqd

(** Transcribe a recording.

    Raw audio bytes in the request body (audio/webm, audio/mp4, ...), the
    enabled [voice.stt] endpoints in order, and the whole transcribe record
    ({!Voice_bridge.transcription_json}) is returned so the dashboard can show
    the detected language. The dashboard renders only [text]. The query may
    carry {!Voice_transcription_hints}. A refusal is a
    {!Voice_transcription_failure}.

    Transcription spends an ElevenLabs API call per request, so this is
    admin/owner-gated with [CanAdmin]. [CanBroadcast] is intentionally too
    broad here: worker tokens have it for normal chat/broadcast writes, but
    they must not spend the operator's STT quota. This is the auth asymmetry
    with the GET audio route — that route is [with_ready_read_signed_in] because the
    token is an unguessable capability; transcribe has no capability, only the
    dashboard bearer.

    The recording is a file only while it is transcribed
    ({!Server_voice_probe.with_recording}); nothing is persisted (unlike TTS
    output clips, which are SSOT chat records). *)
let handle_transcribe _state request reqd body =
  let refuse failure =
    respond_json ~status:`Bad_request ~request reqd
      (Voice_transcription_failure.to_json failure)
  in
  let query = Uri.query (Uri.of_string request.Httpun.Request.target) in
  match Voice_transcription_hints.of_query query with
  | Error reason -> refuse (Voice_transcription_failure.Invalid_hints reason)
  | Ok (_ : Voice_transcription_hints.t) when String.length body = 0 ->
    refuse Voice_transcription_failure.Empty_audio
  | Ok hints ->
    let heard =
      Server_voice_probe.with_recording
        ~content_type:(Http.Request.header request "content-type")
        ~body
        (fun audio_file ->
           Result.bind (Voice_bridge.prepare_transcription ()) (fun prepared ->
             (* An admin route: the operator asks, so the key of the host may be
                sent. *)
             Voice_bridge.transcribe_prepared
               prepared
               ~account_request:Runtime_account_access.Operator_call
               ~audio_file
               ~hints
               ()))
    in
    (match heard with
     | Ok transcript -> respond_json ~request reqd (Voice_bridge.transcription_json transcript)
     | Error error -> refuse (Voice_transcription_failure.of_transcription_error error))


(* A voice setup failure carries its own sentence; the status says what kind of
   failure it was. A revision that moved under the caller is a conflict, not a
   bad request: the caller did nothing wrong, it just read before someone else
   wrote. *)
let respond_voice_setup_error request reqd error =
  let status =
    match error with
    | Server_voice_setup_actions.Invalid_request _ -> `Bad_request
    | Server_voice_setup_actions.Setup_failed
        (Voice_setup.Configuration_changed | Voice_setup.Standalone_source_active _) ->
      `Conflict
    | Server_voice_setup_actions.Setup_failed
        (Voice_setup.Configuration_unavailable _) -> `Internal_server_error
    | Server_voice_setup_actions.Setup_failed
        ( Voice_setup.Voice_section_invalid _
        | Voice_setup.Endpoint_path_unusable _
        | Voice_setup.Configuration_rejected _
        | Voice_setup.Voice_not_on_endpoint _
        | Voice_setup.Line_edit_refused _ ) -> `Bad_request
  in
  respond_json_value_with_cors ~status request reqd
    (`Assoc
      [ "error", `String (Server_voice_setup_actions.error_message error) ])

let handle_voice_setup ~base_path ~act request reqd body =
  match Yojson.Safe.from_string body with
  (* Narrowed to what the parser throws: a wildcard here would swallow
     Eio.Cancel.Cancelled and answer a cancelled fiber with a parse error. *)
  | exception Yojson.Json_error _ ->
    respond_json_value_with_cors ~status:`Bad_request request reqd
      (`Assoc [ "error", `String "the request body is not JSON" ])
  | json ->
    (match act ~base_path json with
     | Ok result -> respond_json_value_with_cors ~status:`OK request reqd result
     | Error error -> respond_voice_setup_error request reqd error)

let probe_failed request reqd reason =
  respond_json ~status:`Bad_request ~request reqd (`Assoc [ "error", `String reason ])

let probe_answer request reqd = function
  | Ok json -> respond_json ~request reqd json
  | Error reason -> probe_failed request reqd reason

let handle_probe_tts request reqd body =
  probe_answer request reqd (Server_voice_probe.tts_report ~body)

let handle_render request reqd body =
  let respond_error ~status message =
    respond_json ~status ~request reqd (`Assoc [ "error", `String message ])
  in
  let render_failure reason =
    let status =
      match reason with
      | Voice_render_error.Empty_message -> `Bad_request
      | No_tts_configured | Invalid_configuration | Clip_unavailable | Provider _ ->
          `Service_unavailable
    in
    respond_json ~status ~request reqd (Voice_render_error.to_json reason)
  in
  match Yojson.Safe.from_string body with
  | exception Yojson.Json_error _ ->
      respond_error ~status:`Bad_request "Expected a JSON object with agent and message"
  | `Assoc fields -> (
      match List.assoc_opt "agent" fields, List.assoc_opt "message" fields with
      | Some (`String agent_id), Some (`String message)
        when String.trim agent_id <> "" -> (
          match Voice_bridge.render_audio ~account_request:Runtime_account_access.Operator_call
                  ~agent_id ~message with
          | Error reason -> render_failure reason
          | Ok path ->
              let clip = Fun.protect ~finally:(fun () -> try Sys.remove path with Sys_error _ -> ())
                (fun () ->
                  try Fs_compat.load_file_opt path with
                  | Sys_error _ | Unix.Unix_error _ -> None) in
              (match clip with
              | None | Some "" -> render_failure Clip_unavailable
              | Some bytes ->
                  Http.Response.bytes ~content_type:"audio/mpeg"
                    ~headers:[ "cache-control", "no-store" ] bytes reqd))
      | _ -> respond_error ~status:`Bad_request "Voice rendering needs an agent and a message")
  | _ -> respond_error ~status:`Bad_request "Expected a JSON object with agent and message"

let handle_probe_stt request reqd body =
  probe_answer request reqd
    (Server_voice_probe.stt_report
       ~content_type:(Http.Request.header request "content-type")
       ~body)

(* Which voices an endpoint has, asked before the endpoint is written.

   A voice id is provider vocabulary and the two kinds that publish a
   catalogue publish it differently -- ElevenLabs answers a URL, say answers a
   command -- so the kind decides which is asked rather than one being tried
   and the other used when it fails. Asked before the endpoint is saved so a
   wizard does not have to write a guess first and correct it after. *)
let catalogue_failed request reqd reason =
  respond_json ~status:`Bad_request ~request reqd (`Assoc [ "error", `String reason ])

let handle_voice_catalogue request reqd body =
  match Yojson.Safe.from_string body with
  (* Narrowed to what the parser throws, for the reason the probes are. *)
  | exception Yojson.Json_error _ ->
    catalogue_failed request reqd "the request body is not JSON"
  | json ->
    (match Server_voice_setup_actions.catalogue_endpoint_of_json json with
     | Error error ->
       catalogue_failed request reqd (Server_voice_setup_actions.error_message error)
     | Ok endpoint ->
       (match
          Voice_bridge.list_voices
            ~account_request:Runtime_account_access.Operator_call
            endpoint
        with
        | Error reason -> catalogue_failed request reqd reason
        | Ok voices ->
          respond_json ~request reqd
            (`Assoc
              [ "voices", `List (List.map Voice_bridge.catalogue_voice_json voices) ])))

let add_routes router =
  router
  |> Server_route.prefix_get Server_route.Ready_read_anyone Voice_bridge_core.voice_audio_path_prefix
       (fun _state request reqd ->
           let path = Http.Request.path request in
           match
             extract_path_param
               ~prefix:Voice_bridge_core.voice_audio_path_prefix path
           with
           | None ->
               respond_public_read_json_value ~status:`Bad_request request reqd
                 (`Assoc [ ("error", `String "token path parameter required") ])
           | Some raw when not (Voice_bridge_core.is_audio_token raw) ->
               respond_public_read_json_value ~status:`Bad_request request reqd
                 (`Assoc
                    [ ("error", `String "invalid token")
                    ; ("reason", `String "expected 32-char hex (128-bit)")
                    ])
           | Some token -> serve_clip ~token request reqd)
  (* model-generated media (image/audio/document) fetched by an
     authenticated content locator. Content hashes are not capabilities.
     Reads [Attachment_store] only, by [att_<64hex>] or bare [<64hex>]. *)
  |> Server_route.prefix_get (Server_route.Permission Masc_domain.CanReadState) Media_ref_scan.media_path_prefix (fun state request reqd ->
           let base_path = (Mcp_server.workspace_config state).base_path in
           let path = Http.Request.path request in
           match extract_path_param ~prefix:Media_ref_scan.media_path_prefix path with
           | None ->
               respond_json_value_with_cors ~status:`Bad_request request reqd
                 (`Assoc [ ("error", `String "token path parameter required") ])
           | Some raw ->
               (match Attachment_store.parse_id_or_sha256 raw with
                | Error _ ->
                    respond_json_value_with_cors ~status:`Bad_request request reqd
                      (`Assoc
                         [ ("error", `String "invalid token")
                         ; ("reason", `String "expected att_<64hex> or 64-char lowercase hex (SHA-256)")
                         ])
                | Ok sha256 ->
                    if
                      Server_routes_http_routes_attachments.serve_attachment_by_sha256
                        ~base_path ~sha256 request reqd
                    then ()
                    else
                      respond_json_value_with_cors ~status:`Not_found request reqd
                        (`Assoc [ ("error", `String "not found"); ("token", `String raw) ])))
  (* browser-captured speech -> text. Admin/owner-only
     ([CanAdmin]) — each call spends an ElevenLabs STT credit, so unlike
     the GET audio route this carries no public capability. *)
  |> Server_route.post (Server_route.Token_permission Masc_domain.CanAdmin) "/api/v1/voice/transcribe" (fun state _agent_name request reqd ->
           Http.Request.read_body_async reqd (fun body ->
             handle_transcribe state request reqd body))
  (* Probing a TTS endpoint spends a credit on a metered provider, the same
     reason /voice/transcribe is admin-gated rather than carrying a public
     capability. *)
  |> Server_route.post (Server_route.Token_permission Masc_domain.CanAdmin) "/api/v1/voice/probe/tts" (fun _state _agent_name request reqd ->
           Http.Request.read_body_async reqd (fun body ->
             handle_probe_tts request reqd body))
  |> Server_route.post (Server_route.Token_permission Masc_domain.CanAdmin) "/api/v1/voice/render" (fun _state _agent_name request reqd ->
           Http.Request.read_body_async reqd (fun body ->
             handle_render request reqd body))
  |> Server_route.post (Server_route.Token_permission Masc_domain.CanAdmin) "/api/v1/voice/probe/stt" (fun _state _agent_name request reqd ->
           Http.Request.read_body_async reqd (fun body ->
             handle_probe_stt request reqd body))
  (* Asking a provider for its catalogue spends nothing but reaches out with
     the operator's credential, so it is gated like the rest of setup. *)
  |> Server_route.post (Server_route.Token_permission Masc_domain.CanAdmin) "/api/v1/voice/voices" (fun _state _agent_name request reqd ->
           Http.Request.read_body_async reqd (fun body ->
             handle_voice_catalogue request reqd body))
  (* Voice setup: read what is configured, commit a change. Both are CanAdmin --
     they read and rewrite the workspace's runtime.toml, which GET
     /api/v1/voice/config deliberately does not expose (it answers three
     booleans and no endpoint identity, because it is a public read). *)
  |> Server_route.get (Server_route.Token_permission Masc_domain.CanAdmin) "/api/v1/voice/setup" (fun state _agent_name request reqd ->
           let base_path = (Mcp_server.workspace_config state).base_path in
           (* Parses the whole runtime.toml. *)
           match
             Domain_pool_ref.submit_cpu_or_inline ~name:__FUNCTION__ (fun () ->
               Server_voice_setup_actions.observe ~base_path)
           with
           | Ok json -> respond_json_value_with_cors ~status:`OK request reqd json
           | Error error -> respond_voice_setup_error request reqd error)
  |> Server_route.post (Server_route.Token_permission Masc_domain.CanAdmin) "/api/v1/voice/setup" (fun state _agent_name request reqd ->
           let base_path = (Mcp_server.workspace_config state).base_path in
           Http.Request.read_body_async reqd (fun body ->
             handle_voice_setup ~base_path
               ~act:
                 (Server_voice_setup_actions.apply
                    ~check_command_voices:Voice_bridge.check_command_voices)
               request reqd body))
