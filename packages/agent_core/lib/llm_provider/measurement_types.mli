type measurement_transport_stage =
  | Measurement_before_dispatch
  | Measurement_dispatch_started
  | Measurement_response_received of int

(** The count a count-tokens request was answered with. An error carries how
    far the request had got. A refusal whose body did not arrive in time is
    still the refusal. *)
val count_of_answer
  :  protocol:Input_token_count.protocol
  -> model_id:string
  -> (Http_client.sync_transport_receipt, Http_client.post_sync_once_error) result
  -> ( Input_token_count.count
       , Input_token_count.error * measurement_transport_stage )
       result

type completion_request_measurement =
  { input_count : Input_token_count.count
  ; output_token_receipt : Types.output_token_receipt
  }

type completion_request_error =
  | Input_count_failed of Input_token_count.error
  | Output_token_resolution_failed of Types.required_output_token_error
  | Invalid_completion_request of string

val supports_admission_measurement : Provider_config.t -> bool
val supports_exact_artifact_measurement : Provider_config.t -> bool
