module Dialogue = Radio_voices_dialogue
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

let answered status headers =
  let said = Printf.sprintf "ElevenLabs answered %d" status in
  if status < first_failure_of_a_server && not (List.mem status closing) then Error (Laws.N_line, said)
  else match Http_retry_after.of_headers headers with
    | Some (After seconds) -> Error (Laws.N_told seconds, said)
    | Some (At _) | None -> Error (Laws.N_closed, said)

let recorded t clock patience ~voice ~language words =
  let* key = key t in
  match
    Http.request ~clock ~timeout_sec:patience.whole ~max_body_bytes:most ~method_:`POST ~url:(url t ~voice "")
      ~headers:(headers key) ~body:(body ~model:t.model ~language ~settings:[ "voice_settings", settings ] words) ()
  with
  | Ok { status = 200; body = ""; _ } -> Error (Laws.N_line, "ElevenLabs sent an empty recording")
  | Ok { status = 200; body; _ } -> Ok body
  | Ok { status; headers; _ } -> answered status headers
  | Error failure -> Error (Laws.N_slow, Http.failure_to_string failure)

(* A listener waits, so half a line is no line. *)
let live clock patience act =
  let silent reason = Error (Laws.N_silent, reason) in
  let* sound =
    match Eio.Time.with_timeout clock patience.whole (fun () -> Ok (act ())) with
    | Ok sound -> sound
    | Error `Timeout -> silent "ElevenLabs took too long" in
  match Radio_sounds.Mp3.seconds ~live:true sound with
  | Ok (_ : float) -> Ok sound
  | Error reason -> silent reason

let flash t clock patience ~voice ~language words =
  let* key = key t in
  live clock patience (fun () ->
    let kept = Buffer.create 65_536 in
    (* What follows a too long recording is not kept. *)
    let on_chunk chunk = if Buffer.length kept <= most then Buffer.add_string kept chunk in
    match
      Http.request_stream ~retention:Masc_http_client.Pool.Discard_body ~clock ~idle_timeout_sec:patience.first
        ~header_timeout_seconds:patience.first ~method_:`POST ~url:(url t ~voice "/stream") ~headers:(headers key)
        ~body:(body ~model:flash_model ~language ~settings:[] words) ~on_chunk ()
    with
    | Ok (Streamed _) when Buffer.length kept > most -> Error (Laws.N_silent, "the recording is too long")
    | Ok (Streamed { status = 200; headers; _ }) ->
      (match Option.bind (header "content-length" headers) whole_number with
       | Some length when length <> Buffer.length kept -> Error (Laws.N_silent, "a part of the recording is missing")
       | Some _ | None -> Ok (Buffer.contents kept))
    | Ok (Streamed { status; headers; _ }) | Ok (Buffered { status; headers; _ }) -> answered status headers
    | Error failure -> Error (Laws.N_silent, Http.failure_to_string failure))

let turbo t clock patience ~voice words =
  let* key = key t in
  live clock patience (fun () ->
    let there, hear = Eio.Promise.create () in
    let ask () =
      Dialogue.ask t.connect ~address:t.dialogue_address ~key ~voice words ~heard:(Eio.Promise.resolve hear) in
    let watch () =
      match Eio.Time.with_timeout clock patience.first (fun () -> Ok (Eio.Promise.await there)) with
      | Ok () -> Eio.Fiber.await_cancel ()
      | Error `Timeout -> Error "ElevenLabs said nothing" in
    Result.map_error (fun reason -> Laws.N_silent, reason) (Eio.Fiber.first ask watch))
