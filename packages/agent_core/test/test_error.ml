(** Tests for error.ml — structured agent-core error types *)

open Alcotest
open Agent_core
module Retry = Llm_provider.Retry

let category_testable =
  Alcotest.testable
    (fun fmt category -> Format.pp_print_string fmt (Error.category_label category))
    ( = )
;;

let category_cases : (string * Error.t * Error.category * string) list =
  [ "Api", Error.Api (Retry.AuthError { message = "bad key" }), Error.Api_category, "api"
  ; ( "Provider"
    , Error.Provider
        (Llm_provider.Error.InvalidConfig { field = "model"; detail = "invalid" })
    , Error.Provider_category
    , "provider" )
  ; ( "Agent"
    , Error.Agent (Error.UnrecognizedStopReason { reason = "unknown" })
    , Error.Agent_category
    , "agent" )
  ; ( "Mcp"
    , Error.Mcp (Error.InitializeFailed { detail = "handshake failed" })
    , Error.Mcp_category
    , "mcp" )
  ; ( "Config"
    , Error.Config (Error.MissingEnvVar { var_name = "API_KEY" })
    , Error.Config_category
    , "config" )
  ; ( "Serialization"
    , Error.Serialization (Error.JsonParseError { detail = "invalid JSON" })
    , Error.Serialization_category
    , "serialization" )
  ; ( "Io"
    , Error.Io (Error.ValidationFailed { detail = "invalid path" })
    , Error.Io_category
    , "io" )
  ; ( "Orchestration"
    , Error.Orchestration (Error.UnknownAgent { name = "missing" })
    , Error.Orchestration_category
    , "orchestration" )
  ; "Internal", Error.Internal "invariant failed", Error.Internal_category, "internal"
  ]
;;

let category_tests =
  List.map
    (fun (name, error, expected_category, expected_label) ->
       test_case name `Quick (fun () ->
         check
           category_testable
           (name ^ " category")
           expected_category
           (Error.category error);
         check
           string
           (name ^ " label")
           expected_label
           (Error.category_label expected_category)))
    category_cases
;;

(* ── of_raised_exn tests ──────────────────────────────────────────── *)

(* The observed failure: two runtimes reported [Unhandled exception: Cancelled:
   Eio__Time.Timeout] on 2026-08-12, an expected timeout wearing the wording
   reserved for an unreachable invariant failure. Eio wraps the timeout in
   [Cancel.Cancelled] when the expiry cancels a surrounding fiber rather than
   the sleep itself, so this is the form a handler matching only the bare
   exception misses. *)
let test_wrapped_timeout_is_typed () =
  match Error.of_raised_exn (Eio.Cancel.Cancelled Eio.Time.Timeout) with
  | Error.Api (Retry.Timeout { phase; _ }) ->
    check bool "no HTTP phase is claimed for a fiber timeout" true (phase = None);
    check bool "is retryable" true
      (Error.is_retryable (Error.of_raised_exn (Eio.Cancel.Cancelled Eio.Time.Timeout)))
  | other ->
    failf "expected Api (Timeout _), got %s" (Error.to_string other)
;;

let test_bare_timeout_is_typed () =
  match Error.of_raised_exn Eio.Time.Timeout with
  | Error.Api (Retry.Timeout _) -> ()
  | other -> failf "expected Api (Timeout _), got %s" (Error.to_string other)
;;

(* A cancellation carrying anything else has no typed variant here, and
   inventing one to absorb it would be worse than reporting it plainly. This
   pins that only the timeout was reclassified. *)
let test_other_cancellation_keeps_internal_wording () =
  match Error.of_raised_exn (Eio.Cancel.Cancelled Not_found) with
  | Error.Internal message ->
    check bool "keeps the unhandled-exception wording" true
      (String.length message > 0
       && String.starts_with ~prefix:"Unhandled exception:" message)
  | other -> failf "expected Internal, got %s" (Error.to_string other)
;;

let test_ordinary_exception_keeps_internal_wording () =
  match Error.of_raised_exn (Failure "boom") with
  | Error.Internal message ->
    check string "unchanged for a non-timeout" "Unhandled exception: Failure(\"boom\")"
      message
  | other -> failf "expected Internal, got %s" (Error.to_string other)
;;

(* ── is_retryable tests ───────────────────────────────────────────── *)

let test_retryable_api_rate_limited () =
  let err = Error.Api (Retry.RateLimited { retry_after = None; message = "" }) in
  check bool "rate limited is retryable" true (Error.is_retryable err)
;;

let test_retryable_api_auth () =
  let err = Error.Api (Retry.AuthError { message = "" }) in
  check bool "auth is not retryable" false (Error.is_retryable err)
;;

let test_retryable_api_server_error () =
  let err = Error.Api (Retry.ServerError { status = 500; message = "" }) in
  check bool "server error is retryable" true (Error.is_retryable err)
;;

let test_retryable_agent () =
  let err =
    Error.Agent (UnrecognizedStopReason { reason = "typed-input" })
  in
  check bool "agent error not retryable" false (Error.is_retryable err)
;;

let test_retryable_provider_timeout () =
  let err =
    Error.Provider
      (Llm_provider.Error.Timeout
         { provider = "openai"
         ; timeout_phase =
             Some
               (Llm_provider.Http_error.Stream_idle
                  Llm_provider.Http_error.Streaming_answer)
         ; detail = "stream stalled"
         })
  in
  check bool "provider timeout is retryable" true (Error.is_retryable err)
;;

let test_retryable_mcp_init () =
  let err = Error.Mcp (InitializeFailed { detail = "" }) in
  check bool "mcp init is retryable" true (Error.is_retryable err)
;;

let test_retryable_mcp_start () =
  let err = Error.Mcp (ServerStartFailed { command = "x"; detail = "" }) in
  check bool "mcp start not retryable" false (Error.is_retryable err)
;;

let test_retryable_mcp_http_transport () =
  let err = Error.Mcp (HttpTransportFailed { url = "http://x"; detail = "" }) in
  check bool "mcp http transport is retryable" true (Error.is_retryable err)
;;

let test_retryable_config () =
  let err = Error.Config (MissingEnvVar { var_name = "X" }) in
  check bool "config not retryable" false (Error.is_retryable err)
;;

let test_retryable_internal () =
  let err = Error.Internal "x" in
  check bool "internal not retryable" false (Error.is_retryable err)
;;

let () =
  run
    "Error"
    [ "category", category_tests
    ; ( "is_retryable"
      , [ test_case "Api RateLimited" `Quick test_retryable_api_rate_limited
        ; test_case "Api AuthError" `Quick test_retryable_api_auth
        ; test_case "Api ServerError" `Quick test_retryable_api_server_error
        ; test_case "Provider timeout" `Quick test_retryable_provider_timeout
        ; test_case "Agent" `Quick test_retryable_agent
        ; test_case "Mcp InitializeFailed" `Quick test_retryable_mcp_init
        ; test_case "Mcp ServerStartFailed" `Quick test_retryable_mcp_start
        ; test_case "Mcp HttpTransportFailed" `Quick test_retryable_mcp_http_transport
        ; test_case "Config" `Quick test_retryable_config
        ; test_case "Internal" `Quick test_retryable_internal
        ] )
    ; ( "of_raised_exn"
      , [ test_case "cancel-wrapped timeout is typed" `Quick test_wrapped_timeout_is_typed
        ; test_case "bare timeout is typed" `Quick test_bare_timeout_is_typed
        ; test_case "other cancellation keeps Internal" `Quick
            test_other_cancellation_keeps_internal_wording
        ; test_case "ordinary exception keeps Internal" `Quick
            test_ordinary_exception_keeps_internal_wording
        ] )
    ]
;;
