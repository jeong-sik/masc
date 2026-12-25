open Agent_core_test_deps
open Llm_provider
open Exact_output_generation_receipt
module Resolver = Exact_output_resolver

let catalog : Resolver.catalog_document =
  { source = "receipt fixture"
  ; contents =
      {|
[[providers]]
id = "receipt-fixture"
capabilities_base = "models_only"
kind = "openai_compat"
base_url = "https://receipt.example"
request_path = "/v1/chat/completions"
auth = "none"

[[models]]
model_id = "receipt-model"
provider_name = "receipt-fixture"
max_context_tokens = 8192
max_output_tokens = 1024
supports_response_format_json = true

[[targets]]
id = "receipt-target"
provider_ref = "receipt-fixture"
model_id = "receipt-model"
connect_timeout_s = 30.0
body_timeout_s = 30.0
|}
  }
;;

let admitted_target =
  lazy
    (match
       Resolver.load_resolver_snapshot ~catalog:(Resolver.Full_replacement catalog) ()
     with
     | Error _ -> failwith "the receipt fixture catalog should load"
     | Ok snapshot ->
       (match Resolver.admit_target_ref snapshot "receipt-target" with
        | Ok target -> target
        | Error _ -> failwith "the receipt fixture target should be admitted"))
;;

(* An attempt whose request has started to leave. *)
let dispatched () =
  let target = Lazy.force admitted_target in
  let receipt =
    create
      ~call_id:(Call_id "receipt-fixture")
      ~plan_fingerprint:"plan"
      ~request_body_sha256:"body"
      ~binding:
        (Exact_output_plan.binding_of_config (Resolver.projection_target target).config)
      ~response_family:Other_http_codec
      ~catalog_generation:(Resolver.admitted_target_catalog_generation target)
      ~catalog_evidence:(Resolver.admitted_target_catalog_evidence target)
      ~target_identity:(Resolver.admitted_target_identity target)
  in
  start receipt;
  observe_phase receipt Http_client_phase_observer.Dispatch_started;
  receipt
;;

let answered receipt status =
  observe_phase receipt (Http_client_phase_observer.Response_received status)
;;

let rules =
  [ holds "one attempt cannot hold two response statuses" (fun () ->
      let receipt = dispatched () in
      answered receipt 200;
      match answered receipt 503 with
      | exception Conflicting_response_evidence Http_status_field ->
        http_status receipt = Some 200
      | exception Conflicting_response_evidence Provider_trace_field -> false
      | () -> false)
  ; holds "an earlier phase seen late changes nothing" (fun () ->
      let receipt = dispatched () in
      answered receipt 200;
      observe_phase receipt Http_client_phase_observer.Dispatch_started;
      phase receipt = Response_received && http_status receipt = Some 200)
  ]
;;

let suites = [ "exact output generation receipt", rules ]
