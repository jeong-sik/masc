type plan_fingerprint = Exact_output_plan.fingerprint

type output_normalization_error = Exact_output_plan.output_normalization_error =
  | Output_limit_stopped
  | Window_stopped of Exact_output_plan.window_output
  | Incomplete_structured_response of Exact_output_plan.incomplete_stop
  | Missing_structured_text
  | Ambiguous_structured_text of int
  | Unexpected_structured_content
  | Invalid_json of string

type normalized_output = Exact_output_plan.normalized_output =
  { value : Yojson.Safe.t
  ; validation : Exact_output_plan.json_validation_provenance
  }

type effect_phase =
  | Before_dispatch
  | Dispatch_started
  | Response_received
  | Terminal

type receipt_identity =
  { fingerprint : plan_fingerprint
  ; request_body_sha256 : string
  }

type response_receipt =
  { identity : receipt_identity
  ; http_status : int
  }

type one_dispatch_receipt =
  | Before_dispatch_receipt of receipt_identity
  | Dispatch_started_receipt of receipt_identity
  | Response_received_receipt of response_receipt
  | Terminal_receipt of response_receipt

type execute_once_error_cause =
  | Response_body_deadline_exceeded
  | Provider_error of Http_client.http_error
  | Output_normalization_failed of output_normalization_error

type pricing_provenance = Pricing_annotation_omitted

type normalized_outcome =
  { receipt : one_dispatch_receipt
  ; response_format : Types.response_format
  ; response : Types.api_response
  ; output : normalized_output
  ; pricing : pricing_provenance
  }

type raw_response_evidence =
  { raw_body : string
  ; raw_body_sha256 : string
  ; response_header_evidence : Http_client.response_header_evidence
  ; responses_lifecycle : Backend_openai_responses.lifecycle_observation option
  ; usage : Types.api_usage option
  }

type normalized_outcome_with_evidence =
  { outcome : normalized_outcome
  ; raw_response : raw_response_evidence
  }

type execute_once_error_with_evidence =
  { receipt : one_dispatch_receipt
  ; cause : execute_once_error_cause
  ; raw_response : raw_response_evidence option
  }

let receipt_phase = function
  | Before_dispatch_receipt _ -> Before_dispatch
  | Dispatch_started_receipt _ -> Dispatch_started
  | Response_received_receipt _ -> Response_received
  | Terminal_receipt _ -> Terminal
;;

let receipt_http_status = function
  | Before_dispatch_receipt _ | Dispatch_started_receipt _ -> None
  | Response_received_receipt receipt | Terminal_receipt receipt ->
    Some receipt.http_status
;;

let raw_response_evidence (raw : Http_client.raw_sync_response) response_header_evidence =
  { raw_body = raw.body
  ; raw_body_sha256 = Agent_core_sha256.(to_hex (digest_string raw.body))
  ; response_header_evidence
  ; responses_lifecycle = None
  ; usage = None
  }
;;

let execute_once_with_evidence ~net ~clock ?on_phase plan =
  let fingerprint = Exact_output_plan.fingerprint plan in
  let request_body_sha256 = Exact_output_plan.request_body_sha256 plan in
  let identity = { fingerprint; request_body_sha256 } in
  let before_dispatch_receipt () = Before_dispatch_receipt identity in
  let dispatch_started_receipt () = Dispatch_started_receipt identity in
  let response_received_receipt http_status =
    Response_received_receipt { identity; http_status }
  in
  let terminal_receipt http_status = Terminal_receipt { identity; http_status } in
  let error ?raw_response receipt cause = Error { receipt; cause; raw_response } in
  let transport_error_receipt = function
    | Http_client.Before_dispatch_error provider_error ->
      before_dispatch_receipt (), provider_error
    | Http_client.Dispatch_started_error provider_error ->
      dispatch_started_receipt (), provider_error
    | Http_client.Response_received_error { status; error = provider_error } ->
      response_received_receipt status, provider_error
  in
  let dispatch = Exact_output_plan.generation_dispatch plan in
  let post_once () =
    Http_client.dispatch_sync_request
      ?before_send:(Complete_common.generation_before_send dispatch)
      ~clock
      ?connect_timeout_s:(Exact_output_plan.connect_timeout_s plan)
      ?body_timeout_s:(Exact_output_plan.body_timeout_s plan)
      ~net
      (Exact_output_plan.dispatch_request plan)
      ()
  in
  (* Transport exceptions are handled upstream: post_sync_once's [fail_exn]
     returns a typed [Unknown_provider_failure] instead of re-raising, which is
     where that belongs because two unrelated call paths hit it. What remains here
     is the observer: [with_observer] runs a caller-supplied [on_phase] callback,
     and a raise from that callback is not a transport error and never reaches
     [fail_exn]. This function returns a result, so that raise must not leave it
     either. Reserved exceptions (cancellation) are re-raised first, the same
     idiom as complete_common.ml:172 and five other edges.

     Dispatch_started is a floor, not a claim: the public receipt is advanced
     separately by the phase observer and Generation_receipt.advance only moves
     forward, so an already-observed Response_received is not lowered by it. *)
  let post_result =
    try
      match on_phase with
      | None -> post_once ()
      | Some observe -> Http_client_phase_observer.with_observer observe post_once
    with
    | exn ->
      Reserved_exn.reraise_if_reserved exn;
      Error
        (Http_client.Dispatch_started_error
           (Http_client.ProviderFailure
              { kind =
                  Http_client.Unknown_provider_failure
                    { reason = Some (Printexc.to_string exn) }
              ; message = "unclassified transport exception"
              }))
  in
  (match post_result with
   | Error
       (Http_client.Response_received_error
          { status
          ; error = Http_client.TimeoutError { phase = Http_client.Wall_clock; _ }
          })
     when Http_client.is_success_status status ->
     (* The transport closes the incomplete response before returning this
        owned deadline. Non-success statuses retain their separate
        Not_received_in_window refusal contract. Observer exceptions are
        Unknown_provider_failure, not this typed transport outcome. *)
     error (response_received_receipt status) Response_body_deadline_exceeded
   | Error
       (( Http_client.Before_dispatch_error _
        | Http_client.Dispatch_started_error _
        | Http_client.Response_received_error
            { status = _
            ; error =
                ( Http_client.HttpError _
                | Http_client.NetworkError _ | Http_client.Connect_failed _
                | Http_client.TimeoutError
                    { message = _
                    ; phase =
                        ( Http_client.Queue
                        | Http_client.First_token
                        | Http_client.Wall_clock
                        | Http_client.Capacity_backpressure
                        | Http_client.Http_operation
                        | Http_client.Non_streaming_body
                        | Http_client.Stream_body
                        | Http_client.Stream_idle _
                        | Http_client.Provider_step
                        | Http_client.Cli_stdout_idle
                        | Http_client.Unknown_timeout )
                    }
                | Http_client.AcceptRejected _
                | Http_client.ProviderTerminal _
                | Http_client.ProviderFailure _ )
            } ) as transport_error) ->
     let receipt, provider_error = transport_error_receipt transport_error in
     error receipt (Provider_error provider_error)
   | Ok receipt when not (Http_client.is_success_status receipt.response.status) ->
     let raw = receipt.response in
     let raw_response =
       match receipt.body_receipt with
       | Http_client.Received _ | Http_client.Received_not_json _ ->
         Some (raw_response_evidence raw receipt.response_header_evidence)
       | Http_client.Not_received_in_window -> None
     in
     let provider_error =
       Complete_common.provider_refusal
         ~http_codec:(Exact_output_plan.response_codec plan)
         (Http_client.HttpError
            { code = raw.status;
              body =
                Http_client.refusal_body_of_response
                  ~content_type:raw.content_type receipt.body_receipt;
              retry_after_header = raw.retry_after_header })
     in
     error ?raw_response (response_received_receipt raw.status)
       (Provider_error provider_error)
   | Ok { response = raw; body_receipt = Http_client.Not_received_in_window; _ } ->
     (* A successful status without its complete body cannot produce raw-body
        evidence or a parsed lifecycle, even if a transport returned it. *)
     error (response_received_receipt raw.status) Response_body_deadline_exceeded
   | Ok
       ({ body_receipt = Http_client.Received _ | Http_client.Received_not_json _; _ }
        as receipt) ->
     let raw = receipt.response in
     let raw_response =
       raw_response_evidence raw receipt.response_header_evidence
     in
     (match
        Exact_output_attempt_usage.parse ?generation_dispatch:dispatch ~http_status:raw.status
          ~http_codec:(Exact_output_plan.response_codec plan)
          ~provider_kind:(Exact_output_plan.provider_kind plan)
          raw.body
      with
      | Error (provider_error, responses_lifecycle, usage) ->
        let raw_response = { raw_response with responses_lifecycle; usage } in
        error
          ~raw_response
          (response_received_receipt raw.status)
          (Provider_error provider_error)
      | Ok ((response, usage), responses_lifecycle) ->
        let raw_response = { raw_response with responses_lifecycle; usage } in
        (* Before normalization: the provider spent these tokens even when the
           answer is then rejected. The provider label is the kind's name, as
           [Provider_registry.provider_name_of_config] gives it elsewhere. *)
        Complete_common.emit_token_usage_metrics
          (Metrics.get_global ())
          ~provider:
            (Provider_config.string_of_provider_kind
               (Exact_output_plan.provider_kind plan))
          ~model_id:(Exact_output_plan.binding_observation plan).Exact_output_plan.model_id
          response;
        (match Exact_output_plan.normalize plan response with
         | Error normalization_error ->
           error
             ~raw_response
             (response_received_receipt raw.status)
             (Output_normalization_failed normalization_error)
         | Ok output ->
           Ok
             { outcome =
                 { receipt = terminal_receipt raw.status
                 ; response_format = Exact_output_plan.response_format plan
                 ; response
                 ; output
                 ; pricing = Pricing_annotation_omitted
                 }
             ; raw_response
             })))
;;
