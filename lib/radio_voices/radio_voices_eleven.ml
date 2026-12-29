module Dialogue = Radio_voices_dialogue
module Health = Radio_voices_health
module Http = Masc_http_client
module Laws = Radio_voices_laws

open Result.Syntax

type t = {
  address : string;
  key_file : string option;
  model : string;
  connect : Dialogue.connect;
  dialogue_address : string;
}

type patience = { whole : float; first : float }
type refusal = Laws.trouble * string

let address = "https://api.elevenlabs.io"
let flash_model = Radio_station.Config.route_name (Eleven_flash None)
let most = Radio_sounds.Voice.most_bytes

(* -- What it is asked. -- *)

let longest_key = 4096
let key_variable = "ELEVENLABS_API_KEY"

(* Read again for each line, so a new key needs no restart. *)
let key t =
  let found = match t.key_file with
    | Some path -> Radio_station.File.secret path ~most:longest_key
    | None -> Ok (Sys.getenv_opt key_variable) in
  match Result.map (Option.map String.trim) found with
  | Ok (Some key) when key <> "" -> Ok key
  | Ok (Some _ | None) -> Error (Laws.N_line, "there is no key for ElevenLabs")
  | Error reason -> Error (Laws.N_line, reason)

let has_key t = Result.is_ok (key t)

type service = {
  config : t;
  health : Health.t;
  credentials : (string * Health.key, refusal) result;
}

let configured_key config = Result.to_option (key config) |> Option.map Health.fingerprint

let service health config =
  let credentials = Result.map
    (fun secret -> secret, Health.activate health (Health.fingerprint secret)) (key config) in
  { config; health; credentials }

let key_id service = Result.to_option service.credentials |> Option.map snd

let perform service reader make =
  let health = service.health in
  match service.credentials with
  | Error refusal ->
    Health.failed health reader Unavailable;
    Error refusal
  | Ok (secret, key) ->
    if not (Health.admit health key) then Error (Laws.N_line, "the service rejected this key")
    else
      match make service.config secret with
      | Ok sound ->
        Health.accepted health key;
        Ok sound
      | Error (trouble, reason, issue) ->
        Health.failed ~key health reader issue;
        Error (trouble, reason)

let settings : Yojson.Safe.t =
  `Assoc
    [ "stability", `Float 0.48; "similarity_boost", `Float 0.78; "style", `Float 0.2; "use_speaker_boost", `Bool true ]

(* The first part of a name like ko-KR, when it has two letters. *)
let language_code language =
  let dashed = String.map (function '_' -> '-' | other -> other) (String.lowercase_ascii language) in
  match String.split_on_char '-' dashed with
  | first :: _ when String.length first = 2 && String.for_all (function 'a' .. 'z' -> true | _ -> false) first ->
    Some first
  | _ :: _ | [] -> None

let body ~model ~language ~settings words =
  let code = match language_code language with Some code -> [ "language_code", `String code ] | None -> [] in
  Yojson.Safe.to_string (`Assoc ([ "text", `String words; "model_id", `String model ] @ settings @ code))

let headers key = [ "xi-api-key", key; "Content-Type", "application/json"; "Accept", "audio/mpeg" ]
let url t ~voice ending = Printf.sprintf "%s/v1/text-to-speech/%s%s?output_format=mp3_44100_128" t.address voice ending

(* -- What it answers. -- *)

let header name headers =
  let named (other, value) = if String.lowercase_ascii other = name then Some (String.trim value) else None in
  List.find_map named headers

let whole_number text =
  if text <> "" && String.for_all (function '0' .. '9' -> true | _ -> false) text then int_of_string_opt text else None

(* The key is wrong, the credit is used up or there were too many calls. *)
let closing = [ 401; 402; 403; 429 ]
let first_failure_of_a_server = 500

let answered status headers body =
  let said = Printf.sprintf "ElevenLabs answered %d" status in
  let trouble =
    if status < first_failure_of_a_server && not (List.mem status closing) then Laws.N_line
    else match Http_retry_after.of_headers headers with
      | Some (After seconds) -> Laws.N_told seconds
      | Some (At _) | None -> Laws.N_closed in
  Error (trouble, said, Health.http status body)

let failed_request : Http.failure -> Health.issue = function
  | Pool_unavailable -> Unavailable
  | Request_failed failure ->
    match failure with
    | Timed_out _ | Idle_timed_out _ -> Timeout
    | Connect_failed { failure; _ } | Connect_held_back { failure; _ } ->
      (match failure with
       | Establishment_timeout -> Timeout
       | No_addresses | Dns_failure _ | Tcp_failure _ | Client_failure _ -> Connection)
    | Body_limit_exceeded { status; _ } ->
      if status = 200 then Invalid_audio else Health.http status ""
    | Exchange_failed _ -> Connection
    | Invalid_request _ -> Unavailable

let recorded service clock patience ~voice ~language words =
  perform service Laws.R_paid (fun t key ->
    match
      Http.request ~clock ~timeout_sec:patience.whole ~max_body_bytes:most ~method_:`POST ~url:(url t ~voice "")
        ~headers:(headers key) ~body:(body ~model:t.model ~language ~settings:[ "voice_settings", settings ] words) ()
    with
    | Ok { status = 200; body = ""; _ } ->
        Error (Laws.N_line, "ElevenLabs sent an empty recording", Health.Invalid_audio)
    | Ok { status = 200; body; _ } -> Ok body
    | Ok { status; headers; body } -> answered status headers body
    | Error failure -> Error (Laws.N_slow, Http.failure_to_string failure, failed_request failure))

(* A listener waits, so half a line is no line. *)
let live clock patience act =
  let* sound =
    match Eio.Time.with_timeout clock patience.whole (fun () -> Ok (act ())) with
    | Ok sound -> sound
    | Error `Timeout -> Error (Laws.N_silent, "ElevenLabs took too long", Health.Timeout) in
  match Radio_sounds.Mp3.seconds ~live:true sound with
  | Ok (_ : float) -> Ok sound
  | Error reason -> Error (Laws.N_silent, reason, Health.Invalid_audio)

let flash service clock patience ~voice ~language words =
  perform service Laws.R_flash (fun t key ->
    live clock patience (fun () ->
      let kept = Buffer.create 65_536 in
      let on_chunk chunk = if Buffer.length kept <= most then Buffer.add_string kept chunk in
      match
        Http.request_stream ~retention:Masc_http_client.Pool.Discard_body ~clock ~idle_timeout_sec:patience.first
          ~header_timeout_seconds:patience.first ~method_:`POST ~url:(url t ~voice "/stream") ~headers:(headers key)
          ~body:(body ~model:flash_model ~language ~settings:[] words) ~on_chunk ()
      with
      | Ok (Streamed _) when Buffer.length kept > most ->
        Error (Laws.N_silent, "the recording is too long", Health.Invalid_audio)
      | Ok (Streamed { status = 200; headers; _ }) ->
        (match Option.bind (header "content-length" headers) whole_number with
         | Some length when length <> Buffer.length kept ->
           Error (Laws.N_silent, "a part of the recording is missing", Health.Invalid_audio)
         | Some _ | None -> Ok (Buffer.contents kept))
      | Ok (Streamed { status; headers; _ }) -> answered status headers ""
      | Ok (Buffered { status; headers; body }) -> answered status headers body
      | Error failure -> Error (Laws.N_silent, Http.failure_to_string failure, failed_request failure)))

let turbo service clock patience ~voice words =
  perform service Laws.R_turbo (fun t key ->
    live clock patience (fun () ->
      let there, hear = Eio.Promise.create () in
      let close_code = ref None in
      let ask () =
        Dialogue.ask t.connect ~address:t.dialogue_address ~key ~voice words ~heard:(Eio.Promise.resolve hear)
          ~closed:(fun code -> close_code := Some code)
        |> Result.map_error (fun reason -> Laws.N_silent, reason, Health.Websocket !close_code) in
      let watch () =
        match Eio.Time.with_timeout clock patience.first (fun () -> Ok (Eio.Promise.await there)) with
        | Ok () -> Eio.Fiber.await_cancel ()
        | Error `Timeout -> Error (Laws.N_silent, "ElevenLabs said nothing", Health.Timeout) in
      Eio.Fiber.first ask watch))
