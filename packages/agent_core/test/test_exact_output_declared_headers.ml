open Agent_core_test_deps
open Llm_provider
open Exact_output_declared_headers

let rules =
  [ holds "the plan's own entity headers are not carried, in any letter case" (fun () ->
      of_binding_headers
        [ "Content-Type", "application/json"
        ; "x-opencode-session", "fleet"
        ; "content-length", "2"
        ; "CONTENT-TYPE", "text/plain"
        ; "HTTP-Referer", "https://example.invalid"
        ]
      |> to_list
      = [ "x-opencode-session", "fleet"; "HTTP-Referer", "https://example.invalid" ])
  ]
;;

let suites = [ "exact_output_declared_headers", rules ]
