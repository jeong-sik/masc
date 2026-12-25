open Agent_core_test_deps
open Llm_provider
open Http_retry_after

let rules =
  [ holds "parse_seconds: delay-seconds" (fun () ->
      parse_seconds ~now:1_700_000_000.0 "120" = Some 120.0)
  ; holds "parse_seconds: delay-seconds ignores surrounding whitespace" (fun () ->
      parse_seconds ~now:1_700_000_000.0 " 45 " = Some 45.0)
  ; holds "parse_seconds: negative delay-seconds is malformed" (fun () ->
      parse_seconds ~now:1_700_000_000.0 "-5" = None)
  ; holds "parse_seconds: HTTP-date in the future yields positive delay" (fun () ->
      (* now is 100s before the RFC 9110 S5.6.7 example date -> a 100s delay. *)
      parse_seconds ~now:784111677.0 "Sun, 06 Nov 1994 08:49:37 GMT" = Some 100.0)
  ; holds "parse_seconds: HTTP-date in the past clamps to zero" (fun () ->
      (* now is well after the example date; the naive delay would be
         negative, which must clamp to 0.0 rather than signal "retry in the
         past". *)
      parse_seconds ~now:1_700_000_000.0 "Sun, 06 Nov 1994 08:49:37 GMT"
      = Some 0.0)
  ; holds "parse_seconds: malformed value yields None" (fun () ->
      parse_seconds ~now:1_700_000_000.0 "not-a-value" = None)
  ; holds "parse_seconds: empty value yields None" (fun () ->
      parse_seconds ~now:1_700_000_000.0 "" = None)
  ; holds "parse_seconds: RFC 850 obsolete form is rejected" (fun () ->
      parse_seconds ~now:1_700_000_000.0 "Sunday, 06-Nov-94 08:49:37 GMT" = None)
  ]
;;

let suites = [ "http_retry_after", rules ]
