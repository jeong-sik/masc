open Agent_core_test_deps
open Llm_provider
open Http_response_headers

let header_evidence_fingerprint_for_test headers =
  headers
  |> Http.Header.of_list
  |> capture_response_header_evidence
  |> fst
  |> response_header_evidence_fingerprint
;;

let rules =
  [ holds "response header evidence is canonical, multiplicity-sensitive, and redacted" (fun () ->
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
      && String.equal auth_tok_one auth_tok_two)
  ]
;;

let suites = [ "http_response_headers", rules ]
