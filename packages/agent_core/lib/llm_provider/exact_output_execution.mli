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
  | Provider_error of Http_error.http_error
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
  ; response_header_evidence : Http_response_headers.response_header_evidence
  ; responses_lifecycle : Backend_openai_responses.lifecycle_observation option
  ; usage : Types.api_usage option
    (** Report from this body’s response parser, before output normalization. *)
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

val receipt_phase : one_dispatch_receipt -> effect_phase
val receipt_http_status : one_dispatch_receipt -> int option

val execute_once_with_evidence
  :  net:[ `Generic | `Unix ] Eio.Net.ty Eio.Resource.t
  -> clock:_ Eio.Time.clock
  -> ?on_phase:(Http_client_phase_observer.phase -> unit)
  -> Exact_output_plan.t
  -> (normalized_outcome_with_evidence, execute_once_error_with_evidence) result
