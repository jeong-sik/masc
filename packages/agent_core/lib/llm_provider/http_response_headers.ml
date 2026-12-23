(* ── Retry-After response header ────────── *)

(* [Http.Header.get] is case-insensitive per cohttp's contract (mirrors the
   "server"/"cf-ray" lookups in [Http_client_diagnostics.profile_opaque_client_error]). *)
let retry_after_header_of_response_headers resp_headers =
  match Http.Header.get resp_headers "retry-after" with
  | None -> None
  | Some raw -> Http_retry_after.parse_seconds ~now:(Unix.gettimeofday ()) raw
;;

let content_type_of_response_headers resp_headers =
  match Http.Header.get resp_headers "content-type" with
  | None -> None
  | Some raw ->
    (match String.trim raw with
     | "" -> None
     | trimmed -> Some trimmed)
;;

(* ── Anthropic proactive rate-limit response headers ────────── *)
(* Ref: https://platform.claude.com/docs/en/api/rate-limits *)

type rate_limit_headers =
  { requests_limit : int option
  ; requests_remaining : int option
  ; requests_reset : string option
  ; input_tokens_limit : int option
  ; input_tokens_remaining : int option
  ; input_tokens_reset : string option
  ; output_tokens_limit : int option
  ; output_tokens_remaining : int option
  ; output_tokens_reset : string option
  ; tokens_limit : int option
  ; tokens_remaining : int option
  ; tokens_reset : string option
  }

let single_header_value resp_headers name =
  match Http.Header.get_multi resp_headers name with
  | [ raw ] -> Some raw
  | [] | _ :: _ :: _ -> None
;;

let nonneg_int_header resp_headers name =
  match single_header_value resp_headers name with
  | None -> None
  | Some raw ->
    (match int_of_string_opt (String.trim raw) with
     | Some n when n >= 0 -> Some n
     | Some _ | None -> None)
;;

let nonblank_string_header resp_headers name =
  match single_header_value resp_headers name with
  | None -> None
  | Some raw ->
    (match String.trim raw with
     | "" -> None
     | trimmed -> Some trimmed)
;;

let rate_limit_headers_of_response_headers resp_headers =
  let requests_limit =
    nonneg_int_header resp_headers "anthropic-ratelimit-requests-limit"
  in
  let requests_remaining =
    nonneg_int_header resp_headers "anthropic-ratelimit-requests-remaining"
  in
  let requests_reset =
    nonblank_string_header resp_headers "anthropic-ratelimit-requests-reset"
  in
  let input_tokens_limit =
    nonneg_int_header resp_headers "anthropic-ratelimit-input-tokens-limit"
  in
  let input_tokens_remaining =
    nonneg_int_header resp_headers "anthropic-ratelimit-input-tokens-remaining"
  in
  let input_tokens_reset =
    nonblank_string_header resp_headers "anthropic-ratelimit-input-tokens-reset"
  in
  let output_tokens_limit =
    nonneg_int_header resp_headers "anthropic-ratelimit-output-tokens-limit"
  in
  let output_tokens_remaining =
    nonneg_int_header resp_headers "anthropic-ratelimit-output-tokens-remaining"
  in
  let output_tokens_reset =
    nonblank_string_header resp_headers "anthropic-ratelimit-output-tokens-reset"
  in
  let tokens_limit = nonneg_int_header resp_headers "anthropic-ratelimit-tokens-limit" in
  let tokens_remaining =
    nonneg_int_header resp_headers "anthropic-ratelimit-tokens-remaining"
  in
  let tokens_reset =
    nonblank_string_header resp_headers "anthropic-ratelimit-tokens-reset"
  in
  if
    Option.is_none requests_limit
    && Option.is_none requests_remaining
    && Option.is_none requests_reset
    && Option.is_none input_tokens_limit
    && Option.is_none input_tokens_remaining
    && Option.is_none input_tokens_reset
    && Option.is_none output_tokens_limit
    && Option.is_none output_tokens_remaining
    && Option.is_none output_tokens_reset
    && Option.is_none tokens_limit
    && Option.is_none tokens_remaining
    && Option.is_none tokens_reset
  then None
  else
    Some
      { requests_limit
      ; requests_remaining
      ; requests_reset
      ; input_tokens_limit
      ; input_tokens_remaining
      ; input_tokens_reset
      ; output_tokens_limit
      ; output_tokens_remaining
      ; output_tokens_reset
      ; tokens_limit
      ; tokens_remaining
      ; tokens_reset
      }
;;

type response_header_evidence = Response_header_evidence of string

let response_header_evidence_fingerprint (Response_header_evidence fingerprint) =
  fingerprint
;;

let normalize_response_headers headers =
  headers
  |> List.map (fun (name, value) ->
    String.lowercase_ascii (String.trim name), String.trim value)
  |> List.sort (fun (left_name, left_value) (right_name, right_value) ->
    match String.compare left_name right_name with
    | 0 -> String.compare left_value right_value
    | order -> order)
;;

let capture_response_header_evidence headers =
  let raw_headers = Http.Header.to_list headers in
  let retry_after_header =
    match
      List.filter
        (fun (name, _) ->
           String.equal (String.lowercase_ascii (String.trim name)) "retry-after")
        raw_headers
    with
    | [ (_, value) ] ->
      Http.Header.of_list [ "retry-after", value ]
      |> retry_after_header_of_response_headers
    | [] | _ :: _ :: _ -> None
  in
  let redacted_headers =
    raw_headers
    |> normalize_response_headers
    |> List.map (fun (name, value) ->
      if Secret_redactor.is_sensitive_header_name name then name, "[REDACTED]" else name, value)
  in
  let fingerprint =
    `Assoc
      [ "version", `Int 1
      ; ( "headers"
        , `List
            (List.map
               (fun (name, value) -> `List [ `String name; `String value ])
               redacted_headers) )
      ]
    |> Yojson.Safe.to_string
    |> Agent_core_sha256.digest_string
    |> Agent_core_sha256.to_hex
  in
  Response_header_evidence fingerprint, retry_after_header
;;

(* Inline-test-only; the release profile strips the tests that call it. *)
let[@warning "-32"] header_evidence_fingerprint_for_test headers =
  headers
  |> Http.Header.of_list
  |> capture_response_header_evidence
  |> fst
  |> response_header_evidence_fingerprint
;;

let%test "response header evidence is canonical, multiplicity-sensitive, and redacted" =
  let first =
    header_evidence_fingerprint_for_test [ "X-Trace-B", " beta "; "X-Trace-A", "alpha" ]
  in
  let reordered =
    header_evidence_fingerprint_for_test [ "x-trace-a", "alpha"; "x-trace-b", "beta" ]
  in
  let one = header_evidence_fingerprint_for_test [ "x-trace", "same" ] in
  let duplicate =
    header_evidence_fingerprint_for_test [ "x-trace", "same"; "X-Trace", "same" ]
  in
  let secret_one =
    header_evidence_fingerprint_for_test [ "set-cookie", "session=secret-one" ]
  in
  let secret_two =
    header_evidence_fingerprint_for_test [ "Set-Cookie", "session=secret-two" ]
  in
  let goog_one =
    header_evidence_fingerprint_for_test [ "x-goog-api-key", "AIza-secret-one" ]
  in
  let goog_two =
    header_evidence_fingerprint_for_test [ "X-Goog-Api-Key", "AIza-secret-two" ]
  in
  let auth_tok_one =
    header_evidence_fingerprint_for_test [ "x-auth-token", "tok-secret-one" ]
  in
  let auth_tok_two =
    header_evidence_fingerprint_for_test [ "X-Auth-Token", "tok-secret-two" ]
  in
  String.equal first reordered
  && (not (String.equal one duplicate))
  && String.equal secret_one secret_two
  && String.equal goog_one goog_two
  && String.equal auth_tok_one auth_tok_two
;;
