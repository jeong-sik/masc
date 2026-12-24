let to_message (err : Llm_provider.Http_client.http_error) =
  let labelled label message =
    match String_util.collapse_whitespace message with
    | "" -> label
    | message -> label ^ ": " ^ message
  in
  match err with
  | HttpError { code; body = Not_received_in_window; _ } ->
    Printf.sprintf "HTTP %d (response body not received)" code
  | HttpError { code; body = (Received _ | Received_not_json _) as body; _ } ->
    labelled
      (Printf.sprintf "HTTP %d" code)
      (Llm_provider.Http_client.refusal_body_text body)
  | NetworkError { message; _ } -> labelled "network error" message
  | Connect_failed { message; _ } -> labelled "connection failed" message
  | TimeoutError { message; phase } ->
    labelled
      (Printf.sprintf "timeout (%s)" (Llm_provider.Http_client.timeout_phase_to_label phase))
      message
  | AcceptRejected { reason } -> labelled "request rejected" reason
  | ProviderTerminal { message; _ } -> labelled "provider terminal" message
  | ProviderFailure { kind; message } ->
    Llm_provider.Http_client.provider_failure_to_string
      ~kind
      ~message:(String_util.collapse_whitespace message)
;;
