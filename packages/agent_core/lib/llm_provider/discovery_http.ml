(* See discovery_http.mli for module rationale. *)

let http_error_detail = function
  | Http_error.HttpError { code; _ } -> Printf.sprintf "HTTP %d" code
  | Http_error.AcceptRejected { reason } -> reason
  | Http_error.NetworkError { message; _ } -> message
  | Http_error.Connect_failed { message; _ } -> message
  | Http_error.TimeoutError { message; _ } -> message
  | Http_error.ProviderTerminal { message; _ } -> message
  | Http_error.ProviderFailure { kind; message } ->
    Http_error.provider_failure_to_string ~kind ~message
;;

let get_json ?clock ?timeout_s ?(headers=[]) ~sw ~net url =
  match Http_client.get_sync ?clock ?timeout_s ~sw ~net ~url ~headers () with
  | Ok { status; body; _ } when status >= 200 && status < 300 ->
    Json_util.from_string_bounded body
  | Ok { status; _ } -> Error (Printf.sprintf "HTTP %d" status)
  | Error error -> Error (http_error_detail error)
;;

let probe_liveness ?clock ?timeout_s ?(headers=[]) ~sw ~net url =
  match Http_client.get_sync ?clock ?timeout_s ~sw ~net ~url ~headers () with
  | Ok { status; _ } when status >= 200 && status < 300 -> Ok ()
  | Ok { status; _ } -> Error (Printf.sprintf "HTTP %d" status)
  | Error error -> Error (http_error_detail error)
;;
