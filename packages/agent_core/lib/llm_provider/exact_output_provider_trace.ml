module Exec = Exact_output_execution

(* The v1 fingerprint binds transport and raw-body evidence. The separately
   retained parse observation is compared as well, but is not added to that
   existing fingerprint contract. *)
type t =
  { fingerprint : string
  ; raw_body_sha256 : string
  ; responses_lifecycle : Backend_openai_responses.lifecycle_observation option
  ; usage : Types.api_usage option
  }

type raw_response =
  { body : string
  ; body_sha256 : string
  }

let fingerprint trace = trace.fingerprint
let equal left right =
  String.equal left.fingerprint right.fingerprint
  && String.equal left.raw_body_sha256 right.raw_body_sha256
  && Option.equal ( = ) left.responses_lifecycle right.responses_lifecycle
  && Option.equal ( = ) left.usage right.usage
let raw_body_sha256 trace = trace.raw_body_sha256
let responses_lifecycle trace = trace.responses_lifecycle
let usage trace = trace.usage

let raw_response (evidence : Exec.raw_response_evidence) =
  { body = evidence.raw_body; body_sha256 = evidence.raw_body_sha256 }
;;

let of_evidence ?response receipt (evidence : Exec.raw_response_evidence) =
  let http_status =
    match Exec.receipt_http_status receipt with
    | Some status -> status
    | None -> invalid_arg "Exact_output: response evidence without HTTP status"
  in
  let response_id, response_model =
    match response with
    | None -> None, None
    | Some (response : Types.api_response) -> Some response.id, Some response.model
  in
  let response_header_evidence_fingerprint =
    Http_response_headers.response_header_evidence_fingerprint evidence.response_header_evidence
  in
  let payload =
    `Assoc
      [ "version", `Int 1
      ; "http_status", `Int http_status
      ; ( "response_header_evidence_fingerprint"
        , `String response_header_evidence_fingerprint )
      ; "raw_response_body_sha256", `String evidence.raw_body_sha256
      ; ( "response_id"
        , match response_id with
          | None -> `Null
          | Some value -> `String value )
      ; ( "response_model"
        , match response_model with
          | None -> `Null
          | Some value -> `String value )
      ]
  in
  let fingerprint =
    payload
    |> Yojson.Safe.to_string
    |> Agent_core_sha256.digest_string
    |> Agent_core_sha256.to_hex
  in
  { fingerprint; raw_body_sha256 = evidence.raw_body_sha256
  ; responses_lifecycle = evidence.responses_lifecycle; usage = evidence.usage }
;;
