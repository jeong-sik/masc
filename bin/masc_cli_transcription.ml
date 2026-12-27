module Exit = Voice_transcription_exit
module Failure = Masc.Voice_transcription_failure

type error =
  | Not_sent of string
  | Refused of { status : int; sentence : string }
  | Unanswered of string
  | Failed of Failure.t
  | Http_status of int
  | Unreadable

(* The server answers these before the route runs: it checks who asks, then
   reads the body up to its limit, and only then transcribes. *)
let refused ~refusal ~status body =
  match status with
  | 401 | 403 -> Refused { status; sentence = refusal ~status body }
  | 413 ->
    Refused
      { status
      ; sentence =
          "The recording is larger than the server takes in one request \
           (transport.max_body_bytes)."
      }
  | status -> Http_status status

let of_answer ~refusal ~status body =
  match status, Yojson.Safe.from_string body with
  | 200, json ->
    (match Masc.Voice_bridge.transcript_of_stt_json json with
     | Ok (_ : string) -> Ok json
     | Error (_ : string) -> Error Unreadable)
  | status, json ->
    (match Failure.of_json json with
     | Some failure -> Error (Failed failure)
     | None -> Error (refused ~refusal ~status body))
  | exception Yojson.Json_error _ ->
    Error (if status = 200 then Unreadable else refused ~refusal ~status body)

type ending =
  { code : string
  ; reason : string
  ; recording : Exit.t
  }

let ending = function
  | Not_sent reason -> { code = "not_sent"; reason; recording = Exit.Not_sent }
  | Refused { status; sentence } ->
    { code = Printf.sprintf "refused_%d" status; reason = sentence; recording = Exit.Not_sent }
  | Unanswered reason -> { code = "request_failed"; reason; recording = Exit.May_have_been_sent }
  | Failed failure ->
    { code = Failure.code failure
    ; reason =
        "The workspace could not transcribe the recording: " ^ Failure.message failure
    ; recording =
        (match failure with
         | Empty_audio | Invalid_hints _ | Not_set_up _ -> Exit.Not_sent
         | Services_failed _ -> Exit.May_have_been_sent)
    }
  | Http_status status ->
    { code = Printf.sprintf "http_%d" status
    ; reason = Printf.sprintf "The workspace could not transcribe the recording (HTTP %d)" status
    ; recording = Exit.May_have_been_sent
    }
  | Unreadable ->
    { code = "invalid_answer"
    ; reason = "The workspace did not return a transcript"
    ; recording = Exit.May_have_been_sent
    }
