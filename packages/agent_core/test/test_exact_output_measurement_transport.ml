open Agent_core_test_deps
open Llm_provider
open Http_error
open Http_client
open Result.Syntax
open Exact_output_measurement_transport

let rules =
  [ holds "ordinary unclassified transport exceptions remain typed" (fun () ->
      let is_unknown exn =
        match transport_exception_disposition exn with
        | Typed_transport_error (ProviderFailure { kind = Unknown_provider_failure _; _ }) ->
          true
        | Reserved_transport_exception | Typed_transport_error (HttpError _)
        | Typed_transport_error (NetworkError _) | Typed_transport_error (Connect_failed _)
        | Typed_transport_error (TimeoutError _)
        | Typed_transport_error (AcceptRejected _) | Typed_transport_error (ProviderTerminal _)
        | Typed_transport_error
            (ProviderFailure
               { kind =
                   ( Capacity_exhausted _
                   | Hard_quota _
                   | Capability_mismatch _
                   | Cli_policy_invalid _
                   | Cli_startup_failed _
                   | Provider_parse_error _
                   | Provider_wire_error _
                   | Provider_reported_error _
                   | Provider_interrupted
                   | Response_body_too_large _
                   | Empty_completion _
                   | Context_overflow _
                    )
               ; _
               }) -> false
      in
      is_unknown (Failure "opaque failure") && is_unknown (Sys_error "opaque sys error"))
  ]
;;

let suites = [ "exact_output_measurement_transport", rules ]
