open Agent_core_test_deps
open Llm_provider
open Secret_redactor

let rules =
  [ holds "redact_string masks Bearer token" (fun () ->
      redact_string "Authorization: Bearer opaque-token" = "Authorization: Bearer [REDACTED]")
  ; holds "redact_string masks api-key header" (fun () ->
      redact_string "x-api-key: opaque-token" = "x-api-key: [REDACTED]")
  ; holds "redact_string masks URL userinfo" (fun () ->
      redact_string "https://user:secret@api.example.com/v1"
      = "https://[REDACTED]@api.example.com/v1")
  ; holds "redact_string masks private key block" (fun () ->
      let s = "-----BEGIN PRIVATE KEY-----\nABCD\n-----END PRIVATE KEY-----" in
      String.starts_with ~prefix:"[REDACTED]" (redact_string s))
  ; holds "redact_json preserves structure" (fun () ->
      redact_json (`Assoc [ "key", `String "Bearer tok" ])
      = `Assoc [ "key", `String "Bearer [REDACTED]" ])
  ; holds "redact_json masks sensitive keys and redacts credentialed keys" (fun () ->
      redact_json
        (`Assoc
           [ "api_key", `String "raw-secret-123"
           ; "Authorization", `String "raw-header-value"
           ; "https://user:pass@example.com", `Bool true
           ; "note", `String "plain"
           ])
      = `Assoc
          [ "api_key", `String "[REDACTED]"
          ; "Authorization", `String "[REDACTED]"
          ; "https://[REDACTED]@example.com", `Bool true
          ; "note", `String "plain"
          ])
  ; holds "redact_string collapses base64 media data url" (fun () ->
      let payload = String.make (128 * 1024) 'A' in
      redact_string ("data:image/png;base64," ^ payload)
      = "data:image/png;base64,[REDACTED_MEDIA]")
  ; holds "redact_string preserves ordinary media metadata" (fun () ->
      let payload = String.make (128 * 1024) 'A' in
      redact_string ("data:image/png;name=opaque-label;base64," ^ payload)
      = "data:image/png;name=opaque-label;base64,[REDACTED_MEDIA]")
  ; holds "redact_string collapses embedded base64 media data url" (fun () ->
      let payload = String.make (128 * 1024) 'A' in
      redact_string ("prefix data:image/png;base64," ^ payload ^ " suffix")
      = "prefix data:image/png;base64,[REDACTED_MEDIA] suffix")
  ; holds "redact_string collapses media data url inside json text" (fun () ->
      let payload = String.make (128 * 1024) 'A' in
      redact_string ("{\"url\":\"data:image/png;base64," ^ payload ^ "\",\"ok\":true}")
      = "{\"url\":\"data:image/png;base64,[REDACTED_MEDIA]\",\"ok\":true}")
  ; holds "redact_string does not treat metadata key as data url" (fun () ->
      redact_string "metadata:text/plain;base64,AAAA" = "metadata:text/plain;base64,AAAA")
  ; holds "redact_json collapses image_url data url" (fun () ->
      let payload = String.make (128 * 1024) 'A' in
      redact_json
        (`Assoc
            [ "image_url", `Assoc [ "url", `String ("data:image/png;base64," ^ payload) ] ])
      = `Assoc
          [ "image_url", `Assoc [ "url", `String "data:image/png;base64,[REDACTED_MEDIA]" ] ])
  ; holds "redact_string preserves large non-secret payload" (fun () ->
      let payload = String.make (128 * 1024) 'A' in
      redact_string payload = payload)
  ; holds "redact_string leaves ordinary text alone" (fun () ->
      redact_string "hello world" = "hello world")
  ; holds "redact_string does not infer credential meaning from a bare identifier" (fun () ->
      redact_string "opaque_prefix_0123456789" = "opaque_prefix_0123456789")
  ]
;;

let suites = [ "secret_redactor", rules ]
