type network_error_kind =
  | Connection_refused
  | Dns_failure
  | Unreachable
  | Tls_error
  | Timeout
  | Local_resource_exhaustion
  | Connection_reset
  | End_of_file
  | Unknown

type stream_production =
  | Streaming_answer
  | Streaming_thinking
  | Streaming_tool_call
  | Streaming_heartbeat
  | Streaming_substrate
  | Streaming_done
  | Streaming_unknown
[@@deriving yojson, show, enumerate]

type stream_idle_state =
  | Awaiting_first_event
  | Awaiting_first_delta
  | Producing of stream_production
[@@deriving yojson, show]

type timeout_phase =
  | Queue
  | First_token
  | Wall_clock
  | Capacity_backpressure
  | Http_operation
  | Non_streaming_body
  | Stream_body
  | Stream_idle of stream_production
  | Provider_step
  | Unknown_timeout
[@@deriving yojson, show, enumerate]

type provider_terminal_kind =
  | Session_conflict
  | Other of string

type provider_failure_scope =
  | Failure_scope_model
  | Failure_scope_account
  | Failure_scope_region
  | Failure_scope_provider
  | Failure_scope_unknown

type cli_startup_failure_reason =
  | Executable_unavailable
  | Authentication_unavailable
  | Session_conflict_at_startup
  | Configuration_invalid
  | Unknown_cli_startup_failure
[@@deriving yojson, show]

type provider_wire_format =
  | Sse
  | Ndjson

type provider_wire_error_kind =
  | Malformed_payload
  | Unknown_event
  | Incomplete_stream
  | Oversized_payload

let cli_startup_failure_reason_to_string = function
  | Executable_unavailable -> "executable_unavailable"
  | Authentication_unavailable -> "authentication_unavailable"
  | Session_conflict_at_startup -> "session_conflict"
  | Configuration_invalid -> "configuration_invalid"
  | Unknown_cli_startup_failure -> "unknown"
;;

let provider_wire_format_to_string = function
  | Sse -> "sse"
  | Ndjson -> "ndjson"
;;

let provider_wire_error_kind_to_string = function
  | Malformed_payload -> "malformed_payload"
  | Unknown_event -> "unknown_event"
  | Incomplete_stream -> "incomplete_stream"
  | Oversized_payload -> "oversized_payload"
;;

type provider_failure_kind =
  | Capacity_exhausted of
      { scope : provider_failure_scope
      ; retry_after : float option
      ; model : string option
      }
  | Hard_quota of { retry_after : float option }
  | Capability_mismatch of { capability : string option }
  | Cli_policy_invalid of
      { tool_name : string option
      ; rule : int option
      }
  | Cli_startup_failed of { reason : cli_startup_failure_reason }
  | Provider_parse_error of { parser : string option }
  | Provider_wire_error of
      { format : provider_wire_format
      ; kind : provider_wire_error_kind
      }
  | Provider_reported_error of { error_type : string option }
  | Provider_interrupted
  | Response_body_too_large of { limit_bytes : int }
  (* agent-core boundary: the provider returned a 200 with no deliverable content (no
     thinking, text, or tool_calls). Distinct from a parse error. Preserve the
     typed stop reason so policy remains outside this transport fact. *)
  | Empty_completion of { stop_reason : Types.stop_reason }
  (* agent-core boundary: provider-reported context-window overflow (e.g. glm 1261),
     kept typed so consumers reach their compaction/shrink path instead of
     seeing a generic invalid-request. *)
  | Context_overflow of { limit : int option }
  | Unknown_provider_failure of { reason : string option }

type declared_media =
  | Json_media
  | Other_media of string
  | Undeclared_media

let json_media_type = "application/json"

(* RFC 6839 §3.1: a [+json] structured syntax suffix names a JSON body. *)
let json_structured_syntax_suffix = "+json"

let declared_media_of_content_type = function
  | None -> Undeclared_media
  | Some raw ->
    let media_type =
      (match String.index_opt raw ';' with
       | Some idx -> String.sub raw 0 idx
       | None -> raw)
      |> String.trim
      |> String.lowercase_ascii
    in
    if String.equal media_type ""
    then Undeclared_media
    else if
      String.equal media_type json_media_type
      || String.ends_with ~suffix:json_structured_syntax_suffix media_type
    then Json_media
    else Other_media media_type
;;

type refusal_body =
  | Received of string
  | Received_not_json of
      { media_type : string
      ; bytes : int
      }
  | Not_received_in_window

let refusal_body_text = function
  | Received body -> body
  | Received_not_json { media_type; bytes } ->
    Printf.sprintf "%s body of %d bytes, not kept because it is not JSON" media_type bytes
  | Not_received_in_window -> ""
;;

let refusal_body_of_response ~content_type body =
  match body with
  | Received text when String.length text > 0 ->
    (match declared_media_of_content_type content_type with
     | Other_media media_type ->
       Received_not_json { media_type; bytes = String.length text }
     | Json_media | Undeclared_media -> body)
  | Received _ | Received_not_json _ | Not_received_in_window -> body
;;

type http_error =
  | HttpError of
      { code : int
      ; body : refusal_body
      ; retry_after_header : float option
      }
  | NetworkError of
      { message : string
      ; kind : network_error_kind
      }
  (* Only the connection functions ([resolve_origin], [make_connection] and the
     exact-output measurement transport's pair) build this, before dispatch
     (RFC #52028 §2.3). *)
  | Connect_failed of
      { message : string
      ; kind : network_error_kind
      }
  | TimeoutError of
      { message : string
      ; phase : timeout_phase
      }
  | AcceptRejected of { reason : string }
  (* Signals that a provider kind requires a non-HTTP transport (e.g. a
     CLI subprocess transport for
     [Claude_code]/[Codex]/[Gemini]/[Kimi])
     but the caller did not wire one.  Distinct from [NetworkError] so
     callers can skip the candidate without counting it as a flaky
     network failure, and so callers see a clear "configuration/wiring
     bug" rather than a cohttp [Unknown scheme None]. *)
  | ProviderTerminal of
      { kind : provider_terminal_kind
      ; message : string
      }
  | ProviderFailure of
      { kind : provider_failure_kind
      ; message : string
      }

(* ── Internal helpers ──────────────────────────────────────── *)

let provider_failure_scope_to_string = function
  | Failure_scope_model -> "model"
  | Failure_scope_account -> "account"
  | Failure_scope_region -> "region"
  | Failure_scope_provider -> "provider"
  | Failure_scope_unknown -> "unknown"
;;

let provider_failure_kind_to_string = function
  | Capacity_exhausted { scope; _ } ->
    Printf.sprintf "capacity_exhausted:%s" (provider_failure_scope_to_string scope)
  | Hard_quota _ -> "hard_quota"
  | Capability_mismatch { capability = Some capability } ->
    Printf.sprintf "capability_mismatch:%s" capability
  | Capability_mismatch { capability = None } -> "capability_mismatch"
  | Cli_policy_invalid { tool_name = Some tool_name; rule = Some rule } ->
    Printf.sprintf "cli_policy_invalid:rule_%d:%s" rule tool_name
  | Cli_policy_invalid { tool_name = Some tool_name; rule = None } ->
    Printf.sprintf "cli_policy_invalid:%s" tool_name
  | Cli_policy_invalid { tool_name = None; rule = Some rule } ->
    Printf.sprintf "cli_policy_invalid:rule_%d" rule
  | Cli_policy_invalid { tool_name = None; rule = None } -> "cli_policy_invalid"
  | Cli_startup_failed { reason } ->
    Printf.sprintf "cli_startup_failed:%s" (cli_startup_failure_reason_to_string reason)
  | Provider_parse_error { parser = Some parser } ->
    Printf.sprintf "provider_parse_error:%s" parser
  | Provider_parse_error { parser = None } -> "provider_parse_error"
  | Provider_wire_error { format; kind } ->
    Printf.sprintf
      "provider_wire_error:%s:%s"
      (provider_wire_format_to_string format)
      (provider_wire_error_kind_to_string kind)
  | Provider_reported_error { error_type = Some error_type } ->
    Printf.sprintf "provider_reported_error:%s" error_type
  | Provider_reported_error { error_type = None } -> "provider_reported_error"
  | Provider_interrupted -> "provider_interrupted"
  | Response_body_too_large { limit_bytes } ->
    Printf.sprintf "response_body_too_large:%d" limit_bytes
  | Empty_completion { stop_reason } ->
    Printf.sprintf "empty_completion:%s" (Types.stop_reason_to_string stop_reason)
  | Context_overflow { limit = Some limit } ->
    Printf.sprintf "context_overflow:limit_%d" limit
  | Context_overflow { limit = None } -> "context_overflow"
  | Unknown_provider_failure { reason = Some reason } ->
    Printf.sprintf "unknown_provider_failure:%s" reason
  | Unknown_provider_failure { reason = None } -> "unknown_provider_failure"
;;

let provider_failure_to_string ~kind ~message =
  let name = provider_failure_kind_to_string kind in
  if String.trim message = "" then name else Printf.sprintf "%s: %s" name message
;;

let empty_completion_error ~stop_reason =
  ProviderFailure
    { kind = Empty_completion { stop_reason }
    ; message =
        "provider returned an empty assistant turn (no thinking, text, or tool calls)"
    }
;;


let stream_production_to_label = function
  | Streaming_answer -> "streaming_answer"
  | Streaming_thinking -> "streaming_thinking"
  | Streaming_tool_call -> "streaming_tool_call"
  | Streaming_heartbeat -> "streaming_heartbeat"
  | Streaming_substrate -> "streaming_substrate"
  | Streaming_done -> "streaming_done"
  | Streaming_unknown -> "streaming_unknown"
;;

let stream_idle_state_to_label = function
  | Awaiting_first_event -> "awaiting_first_event"
  | Awaiting_first_delta -> "awaiting_first_delta"
  | Producing production -> stream_production_to_label production
;;

let timeout_phase_to_label = function
  | Queue -> "queue"
  | First_token -> "first_token"
  | Wall_clock -> "wall_clock"
  | Capacity_backpressure -> "capacity_backpressure"
  | Http_operation -> "http_operation"
  | Non_streaming_body -> "non_streaming_body"
  | Stream_body -> "stream_body"
  | Stream_idle state ->
    Printf.sprintf "stream_idle:%s" (stream_production_to_label state)
  | Provider_step -> "provider_step"
  | Unknown_timeout -> "unknown_timeout"
;;

let timeout_phase_of_label label =
  List.find_opt
    (fun phase -> String.equal (timeout_phase_to_label phase) label)
    all_of_timeout_phase
;;

(* ── Exception → network_error_kind classification ───────── *)

(* Whether the connection that an errno is about had opened. Only
   [EADDRNOTAVAIL] reads differently. It says that this host has no address for
   the connection. One that was being opened found no free port or address to
   open from. One that had opened lost the address it had, as when this host
   joins another network. *)
type connection_phase =
  | Opening
  | Opened

let classify_unix_error ~phase = function
  | Unix.ECONNREFUSED -> Connection_refused
  | Unix.ECONNRESET -> Connection_reset
  | Unix.EPIPE -> End_of_file
  | Unix.ETIMEDOUT -> Timeout
  | Unix.ENETUNREACH | Unix.EHOSTUNREACH | Unix.ENETDOWN | Unix.EHOSTDOWN -> Unreachable
  | Unix.EMFILE | Unix.ENFILE | Unix.ENOBUFS -> Local_resource_exhaustion
  | Unix.EADDRNOTAVAIL ->
    (match phase with
     | Opening -> Local_resource_exhaustion
     | Opened -> Unreachable)
  | (Unix.E2BIG | Unix.EACCES | Unix.EAGAIN | Unix.EBADF | Unix.EBUSY | Unix.ECHILD | Unix.EDEADLK | Unix.EDOM | Unix.EEXIST | Unix.EFAULT | Unix.EFBIG | Unix.EINTR | Unix.EINVAL | Unix.EIO | Unix.EISDIR | Unix.EMLINK | Unix.ENAMETOOLONG | Unix.ENODEV | Unix.ENOENT | Unix.ENOEXEC | Unix.ENOLCK | Unix.ENOMEM | Unix.ENOSPC | Unix.ENOSYS | Unix.ENOTDIR | Unix.ENOTEMPTY | Unix.ENOTTY | Unix.ENXIO | Unix.EPERM | Unix.ERANGE | Unix.EROFS | Unix.ESPIPE | Unix.ESRCH | Unix.EXDEV | Unix.EWOULDBLOCK | Unix.EINPROGRESS | Unix.EALREADY | Unix.ENOTSOCK | Unix.EDESTADDRREQ | Unix.EMSGSIZE | Unix.EPROTOTYPE | Unix.ENOPROTOOPT | Unix.EPROTONOSUPPORT | Unix.ESOCKTNOSUPPORT | Unix.EOPNOTSUPP | Unix.EPFNOSUPPORT | Unix.EAFNOSUPPORT | Unix.EADDRINUSE | Unix.ENETRESET | Unix.ECONNABORTED | Unix.EISCONN | Unix.ENOTCONN | Unix.ESHUTDOWN | Unix.ETOOMANYREFS | Unix.ELOOP | Unix.EOVERFLOW | Unix.EUNKNOWNERR _) as unclassified_unix_error -> let (_ : Unix.error) = unclassified_unix_error in
    Unknown
;;

let network_error_kind_to_string = function
  | Connection_refused -> "connection_refused"
  | Dns_failure -> "dns_failure"
  | Unreachable -> "unreachable"
  | Tls_error -> "tls_error"
  | Timeout -> "timeout"
  | Local_resource_exhaustion -> "local_resource_exhaustion"
  | Connection_reset -> "connection_reset"
  | End_of_file -> "end_of_file"
  | Unknown -> "unknown"
;;

let network_error_kind_of_string = function
  | "connection_refused" -> Some Connection_refused
  | "dns_failure" -> Some Dns_failure
  | "unreachable" -> Some Unreachable
  | "tls_error" -> Some Tls_error
  | "timeout" -> Some Timeout
  | "local_resource_exhaustion" -> Some Local_resource_exhaustion
  | "connection_reset" -> Some Connection_reset
  | "end_of_file" -> Some End_of_file
  | "unknown" -> Some Unknown
  | _ -> None
;;

let%test "network_error_kind: every kind reads back from its own spelling" =
  (* A new kind stops the build at this exhaustive match. Add it to
     [every_kind] in the same edit, so the round trip covers it. *)
  let (_ : network_error_kind -> unit) = function
    | Connection_refused
    | Dns_failure
    | Unreachable
    | Tls_error
    | Timeout
    | Local_resource_exhaustion
    | Connection_reset
    | End_of_file
    | Unknown -> ()
  in
  let every_kind =
    [ Connection_refused
    ; Dns_failure
    ; Unreachable
    ; Tls_error
    ; Timeout
    ; Local_resource_exhaustion
    ; Connection_reset
    ; End_of_file
    ; Unknown
    ]
  in
  List.for_all
    (fun kind ->
       network_error_kind_of_string (network_error_kind_to_string kind) = Some kind)
    every_kind
;;

let%test "network_error_kind: a spelling no kind emits reads as None" =
  network_error_kind_of_string "connection_refused_or_reset" = None
;;

let known_network_error_kind = function
  | Unknown -> None
  | ( Connection_refused
    | Dns_failure
    | Unreachable
    | Tls_error
    | Timeout
    | Local_resource_exhaustion
    | Connection_reset
    | End_of_file ) as kind -> Some kind
;;

(* The kind rule of the retry policy for a network or connect failure
   ([Retry.is_retryable], [Error.is_retryable]):
   a TLS error or a local resource shortage meets the same certificate,
   configuration or shortage on the next try. *)
let network_error_kind_is_non_retryable = function
  | Local_resource_exhaustion | Tls_error -> true
  | Connection_refused | Dns_failure | Unreachable | Timeout | Connection_reset | End_of_file
  | Unknown ->
    false
;;

(* What a [NetworkError] of the kind says about its connection, which had
   opened: gone or not. *)
let network_error_kind_loses_connection = function
  | Connection_reset | End_of_file | Timeout | Unreachable -> true
  | Connection_refused | Dns_failure | Tls_error | Local_resource_exhaustion | Unknown ->
    false
;;

let classify_eio_backend_error ~phase = function
  | Eio_unix.Unix_error (code, _, _) -> Some (classify_unix_error ~phase code)
  | _ -> None
;;

let rec classify_eio_error ~phase = function
  | Eio.Net.E net_error ->
    (match net_error with
     | Eio.Net.Connection_failure (Eio.Net.Refused _) -> Connection_refused
     | Eio.Net.Connection_failure Eio.Net.No_matching_addresses -> Dns_failure
     | Eio.Net.Connection_failure Eio.Net.Timeout -> Timeout
     | Eio.Net.Connection_reset backend ->
       Option.value (classify_eio_backend_error ~phase backend) ~default:End_of_file)
  | Eio.Exn.X backend ->
    Option.value (classify_eio_backend_error ~phase backend) ~default:Unknown
  | Eio.Exn.Multiple_io errors ->
    let kinds =
      List.filter_map
        (fun (err, _, _) -> classify_eio_error ~phase err |> known_network_error_kind)
        errors
    in
    (match List.find_opt network_error_kind_is_non_retryable kinds with
     | Some kind -> kind
     | None ->
       (match kinds with
        | kind :: _ -> kind
        | [] -> Unknown))
  | _ -> Unknown
;;

let network_error_of_eio ~phase err exn =
  NetworkError { message = Printexc.to_string exn; kind = classify_eio_error ~phase err }
;;

let https_init_error_network_kind = function
  | Api_common.Ca_certs_unavailable _ -> Tls_error
  | Api_common.Tls_config_unavailable _ -> Tls_error
;;

exception Response_head_too_large of { limit_bytes : int }
exception Too_many_interim_responses of { limit : int }

(** Classify a network/timeout exception into an [http_error]. A timeout
    is classified as [Http_operation] — accurate for the connect/headers
    phase; body-phase timeouts are intercepted before this function (see
    {!with_post_stream}) so the caller can attach a phase-accurate label. *)
let classify_exn ~phase (e : exn) =
  match e with
  | Response_head_too_large { limit_bytes } ->
    Some
      (ProviderFailure
         { kind = Response_body_too_large { limit_bytes }
         ; message = Printf.sprintf "HTTP response head exceeded %d bytes" limit_bytes
         })
  | Too_many_interim_responses { limit } ->
    Some
      (NetworkError
         { message =
             Printf.sprintf "HTTP server sent more than %d interim 1xx responses" limit
         ; kind = Unknown
         })
  | End_of_file -> Some (NetworkError { message = "End_of_file"; kind = End_of_file })
  | Eio.Time.Timeout ->
    Some
      (TimeoutError
         { message = "HTTP operation exceeded wall-clock timeout"
         ; phase = Http_operation
         })
  | Unix.Unix_error (code, _, _) as exn ->
    Some
      (NetworkError
         { message = Printexc.to_string exn; kind = classify_unix_error ~phase code })
  | Eio.Io (err, _) as exn -> Some (network_error_of_eio ~phase err exn)
  | (Tls_eio.Tls_alert _ | Tls_eio.Tls_failure _) as exn ->
    Some (NetworkError { message = Printexc.to_string exn; kind = Tls_error })
  | Sys_error _ | Failure _ -> None
  | _ -> None
;;

let classify_network_exn exn = classify_exn ~phase:Opened exn

let catch_network f =
  try f () with
  | exn ->
    (match classify_network_exn exn with
     | Some e -> Error e
     | None -> raise exn)
;;

(* A connection function's failure (RFC #52028 §2.3). The exception alone does
   not say whether a connection was open, so [classify_network_exn] reads it as
   one from a connection that was; only the function that was opening the
   connection reads it as [Opening] and turns the reading into
   [Connect_failed]. A deadline ([TimeoutError]) is not a connect failure: the
   caller's deadline owns it. *)
let connect_failed_of_exn exn =
  match classify_exn ~phase:Opening exn with
  | Some (NetworkError { message; kind }) -> Some (Connect_failed { message; kind })
  | Some
      ( HttpError _
      | Connect_failed _
      | TimeoutError _
      | AcceptRejected _
      | ProviderTerminal _
      | ProviderFailure _ )
  | None -> None
;;

(* What a connection function returns for an exception raised while it was
   opening the connection. A [Failure] there names no transport fact, but the
   connection still did not open, so it is a [Connect_failed] of kind
   [Unknown]. A reserved exception, a deadline and an exception nothing
   classifies are raised again with [bt]. *)
let connection_failure exn bt =
  Reserved_exn.reraise_if_reserved exn;
  match connect_failed_of_exn exn, exn with
  | Some error, _ -> Error error
  | None, Failure msg -> Error (Connect_failed { message = msg; kind = Unknown })
  | None, _ -> Printexc.raise_with_backtrace exn bt
;;

let is_connect_failed = function
  | Connect_failed _ -> true
  | HttpError _
  | NetworkError _
  | TimeoutError _
  | AcceptRejected _
  | ProviderTerminal _
  | ProviderFailure _ -> false
;;

(* ── classify_network_exn / phase-mapping invariants ─────────── *)

let%test "classify_network_exn: Eio.Time.Timeout is Http_operation" =
  (* A timeout classified HERE is a connect/headers-phase timeout
     ([catch_network] wraps only that phase in with_post_stream). Body-phase
     timeouts are intercepted before this point, so this stays accurate. *)
  match classify_network_exn Eio.Time.Timeout with
  | Some (TimeoutError { phase = Http_operation; _ }) -> true
  | Some (TimeoutError { phase = (Queue | (First_token | (Wall_clock | (Capacity_backpressure | (Non_streaming_body | (Stream_body | (Provider_step | (Unknown_timeout | Stream_idle _))))))));_})
  | Some (HttpError _ | (NetworkError _ | (Connect_failed _ | (AcceptRejected _ | (ProviderTerminal _ | ProviderFailure _)))))
  | None -> false
;;

let%test "classify_network_exn: non-network exn is None (propagates)" =
  classify_network_exn Not_found = None
;;

[@@@coverage off]
(* ── catch_network tests ─────────────────────────────── *)

let%test "catch_network maps End_of_file to NetworkError with kind" =
  match catch_network (fun () -> raise End_of_file) with
  | Error (NetworkError { message; kind = End_of_file }) -> message = "End_of_file"
  | Ok _
  | Error
      ( HttpError _
      | NetworkError
          { message = _
          ; kind =
              ( Connection_refused
              | Dns_failure
              | Unreachable
              | Tls_error
              | Timeout
              | Local_resource_exhaustion
              | Connection_reset
              | Unknown )
          }
      | Connect_failed _
      | TimeoutError _
      | AcceptRejected _
      | ProviderTerminal _
      | ProviderFailure _ ) -> false
;;

let%test "catch_network re-raises text-only Sys_error" =
  let expected = Sys_error "broken pipe" in
  try
    ignore (catch_network (fun () -> raise expected));
    false
  with
  | caught -> caught == expected
;;

let%test "catch_network re-raises text-only resource exhaustion" =
  let expected = Sys_error "Too many open files" in
  try
    ignore (catch_network (fun () -> raise expected));
    false
  with
  | caught -> caught == expected
;;

let%test "catch_network re-raises text-only Failure resource exhaustion" =
  let expected = Failure "EMFILE" in
  try
    ignore (catch_network (fun () -> raise expected));
    false
  with
  | caught -> caught == expected
;;

let%test "catch_network classifies Unix ECONNREFUSED" =
  match
    catch_network (fun () -> raise (Unix.Unix_error (Unix.ECONNREFUSED, "connect", "")))
  with
  | Error (NetworkError { kind = Connection_refused; _ }) -> true
  | Ok _
  | Error
      ( HttpError _
      | NetworkError
          { message = _
          ; kind =
              ( Dns_failure
              | Unreachable
              | Tls_error
              | Timeout
              | Local_resource_exhaustion
              | Connection_reset
              | End_of_file
              | Unknown )
          }
      | Connect_failed _
      | TimeoutError _
      | AcceptRejected _
      | ProviderTerminal _
      | ProviderFailure _ ) -> false
;;

let%test "catch_network classifies Unix ETIMEDOUT" =
  match
    catch_network (fun () -> raise (Unix.Unix_error (Unix.ETIMEDOUT, "connect", "")))
  with
  | Error (NetworkError { kind = Timeout; _ }) -> true
  | Ok _
  | Error
      ( HttpError _
      | NetworkError
          { message = _
          ; kind =
              ( Connection_refused
              | Dns_failure
              | Unreachable
              | Tls_error
              | Local_resource_exhaustion
              | Connection_reset
              | End_of_file
              | Unknown )
          }
      | Connect_failed _
      | TimeoutError _
      | AcceptRejected _
      | ProviderTerminal _
      | ProviderFailure _ ) -> false
;;

(* ── classify_unix_error direct tests ──────────────── *)

let%test "classify_unix_error: EMFILE" =
  classify_unix_error ~phase:Opening Unix.EMFILE = Local_resource_exhaustion
;;

let%test "classify_unix_error: ENFILE" =
  classify_unix_error ~phase:Opening Unix.ENFILE = Local_resource_exhaustion
;;

let%test "classify_unix_error: ENOBUFS" =
  classify_unix_error ~phase:Opened Unix.ENOBUFS = Local_resource_exhaustion
;;

let%test "classify_unix_error: EADDRNOTAVAIL is a shortage while opening, a lost path after" =
  classify_unix_error ~phase:Opening Unix.EADDRNOTAVAIL = Local_resource_exhaustion
  && classify_unix_error ~phase:Opened Unix.EADDRNOTAVAIL = Unreachable
;;

let%test "classify_unix_error: EPIPE is End_of_file" =
  classify_unix_error ~phase:Opened Unix.EPIPE = End_of_file
;;

let%test "classify_unix_error: ECONNRESET is Connection_reset" =
  classify_unix_error ~phase:Opened Unix.ECONNRESET = Connection_reset
;;

(* No route to the network or host is not a name-lookup failure: connect
   raises these after the name resolved (#52045). *)
let%test "classify_unix_error: every no-route errno is Unreachable" =
  List.for_all
    (fun code -> classify_unix_error ~phase:Opening code = Unreachable)
    [ Unix.ENETUNREACH; Unix.EHOSTUNREACH; Unix.ENETDOWN; Unix.EHOSTDOWN ]
;;

(* ── typed Eio classification tests ───────────────────── *)

let eio_exn err = Eio.Exn.create err

let%test "classify_network_exn: typed Eio refused" =
  match
    classify_network_exn
      (eio_exn (Eio.Exn.X (Eio_unix.Unix_error (Unix.ECONNREFUSED, "connect", ""))))
  with
  | Some (NetworkError { kind = Connection_refused; _ }) -> true
  | Some (HttpError _ | NetworkError
          { message = _
          ; kind =
              ( Dns_failure
              | Unreachable
              | Tls_error
              | Timeout
              | Local_resource_exhaustion
              | Connection_reset
              | End_of_file
              | Unknown )
          } | Connect_failed _ | TimeoutError _ | AcceptRejected _)
  | Some (ProviderTerminal _ | ProviderFailure _)
  | None -> false
;;

let%test "classify_network_exn: typed Eio timeout" =
  match
    classify_network_exn
      (eio_exn (Eio.Exn.X (Eio_unix.Unix_error (Unix.ETIMEDOUT, "connect", ""))))
  with
  | Some (NetworkError { kind = Timeout; _ }) -> true
  | Some (HttpError _ | NetworkError
          { message = _
          ; kind =
              ( Connection_refused
              | Dns_failure
              | Unreachable
              | Tls_error
              | Local_resource_exhaustion
              | Connection_reset
              | End_of_file
              | Unknown )
          } | Connect_failed _ | TimeoutError _ | AcceptRejected _)
  | Some (ProviderTerminal _ | ProviderFailure _)
  | None -> false
;;

let%test "classify_network_exn: typed Eio Unix backend resource exhaustion" =
  match
    classify_network_exn
      (eio_exn (Eio.Exn.X (Eio_unix.Unix_error (Unix.EMFILE, "socket", ""))))
  with
  | Some (NetworkError { kind = Local_resource_exhaustion; _ }) -> true
  | Some (HttpError _ | NetworkError
          { message = _
          ; kind =
              ( Connection_refused
              | Dns_failure
              | Unreachable
              | Tls_error
              | Timeout
              | Connection_reset
              | End_of_file
              | Unknown )
          } | Connect_failed _ | TimeoutError _ | AcceptRejected _)
  | Some (ProviderTerminal _ | ProviderFailure _)
  | None -> false
;;

let%test "classify_network_exn: text-only Sys_error is not transport evidence" =
  classify_network_exn (Sys_error "Connection refused") = None
;;

let%test "classify_network_exn: message-only Failure is not transport evidence" =
  classify_network_exn (Failure "Connection refused") = None
;;

let%test "https_init_error_network_kind: empty trust anchors are TLS" =
  https_init_error_network_kind
    (Api_common.Ca_certs_unavailable "ca-certs: empty trust anchors")
  = Tls_error
;;

let%test "https_init_error_network_kind: TLS config remains TLS" =
  https_init_error_network_kind (Api_common.Tls_config_unavailable "unsupported protocol")
  = Tls_error
;;

let%test "classify_network_exn: plain Tls_alert is Tls_error" =
  match classify_network_exn (Tls_eio.Tls_alert Tls.Packet.HANDSHAKE_FAILURE) with
  | Some (NetworkError { kind = Tls_error; _ }) -> true
  | Some (HttpError _ | NetworkError
          { message = _
          ; kind =
              ( Connection_refused
              | Dns_failure
              | Unreachable
              | Timeout
              | Local_resource_exhaustion
              | Connection_reset
              | End_of_file
              | Unknown )
          } | Connect_failed _ | TimeoutError _ | AcceptRejected _)
  | Some (ProviderTerminal _ | ProviderFailure _)
  | None -> false
;;

let%test "classify_network_exn: plain Tls_failure is Tls_error" =
  match classify_network_exn (Tls_eio.Tls_failure (`Fatal `No_application_protocol)) with
  | Some (NetworkError { kind = Tls_error; _ }) -> true
  | Some (HttpError _ | NetworkError
          { message = _
          ; kind =
              ( Connection_refused
              | Dns_failure
              | Unreachable
              | Timeout
              | Local_resource_exhaustion
              | Connection_reset
              | End_of_file
              | Unknown )
          } | Connect_failed _ | TimeoutError _ | AcceptRejected _)
  | Some (ProviderTerminal _ | ProviderFailure _)
  | None -> false
;;

let%test "classify_network_exn: unknown backend printer text does not classify" =
  let module Test_backend = struct
    type Eio.Exn.Backend.t += Tls_socket_closed_test

    let () =
      Eio.Exn.Backend.register_pp (fun f -> function
        | Tls_socket_closed_test ->
          Format.pp_print_string f "TLS_socket_closed";
          true
        | _ -> false)
    ;;
  end
  in
  match
    classify_network_exn (eio_exn (Eio.Exn.X Test_backend.Tls_socket_closed_test))
  with
  | Some (NetworkError { kind = Unknown; _ }) -> true
  | Some (HttpError _ | NetworkError
          { message = _
          ; kind =
              ( Connection_refused
              | Dns_failure
              | Unreachable
              | Tls_error
              | Timeout
              | Local_resource_exhaustion
              | Connection_reset
              | End_of_file )
          } | Connect_failed _ | TimeoutError _ | AcceptRejected _)
  | Some (ProviderTerminal _ | ProviderFailure _)
  | None -> false
;;

(* Inline-test-only; the release profile strips the tests that call it. *)
let[@warning "-32"] multiple_io_exn errs =
  let combine acc err =
    let exn = eio_exn err in
    let bt = Printexc.get_callstack 0 in
    Eio.Exn.combine acc (exn, bt)
  in
  match errs with
  | [] -> eio_exn (Eio.Exn.Multiple_io [])
  | err :: errs ->
    fst (List.fold_left combine (eio_exn err, Printexc.get_callstack 0) errs)
;;

let%test "classify_network_exn: Multiple_io prefers non-retryable kind" =
  match
    classify_network_exn
      (multiple_io_exn
         [ Eio.Exn.X (Eio_unix.Unix_error (Unix.ETIMEDOUT, "connect", ""))
         ; Eio.Exn.X (Eio_unix.Unix_error (Unix.EMFILE, "socket", ""))
         ])
  with
  | Some (NetworkError { kind = Local_resource_exhaustion; _ }) -> true
  | Some (HttpError _ | NetworkError
          { message = _
          ; kind =
              ( Connection_refused
              | Dns_failure
              | Unreachable
              | Tls_error
              | Timeout
              | Connection_reset
              | End_of_file
              | Unknown )
          } | Connect_failed _ | TimeoutError _ | AcceptRejected _)
  | Some (ProviderTerminal _ | ProviderFailure _)
  | None -> false
;;

let%test "classify_network_exn: Multiple_io falls back to first known kind" =
  match
    classify_network_exn
      (multiple_io_exn
         [ Eio.Exn.X (Eio_unix.Unix_error (Unix.EPIPE, "write", ""))
         ; Eio.Exn.X (Eio_unix.Unix_error (Unix.ETIMEDOUT, "connect", ""))
         ])
  with
  | Some (NetworkError { kind = End_of_file; _ }) -> true
  | Some (HttpError _ | NetworkError
          { message = _
          ; kind =
              ( Connection_refused
              | Dns_failure
              | Unreachable
              | Tls_error
              | Timeout
              | Local_resource_exhaustion
              | Connection_reset
              | Unknown )
          } | Connect_failed _ | TimeoutError _ | AcceptRejected _)
  | Some (ProviderTerminal _ | ProviderFailure _)
  | None -> false
;;

let%test "classify_network_exn: Multiple_io keeps a leading reset as a known kind" =
  match
    classify_network_exn
      (multiple_io_exn
         [ Eio.Exn.X (Eio_unix.Unix_error (Unix.ECONNRESET, "read", ""))
         ; Eio.Exn.X (Eio_unix.Unix_error (Unix.ECONNREFUSED, "connect", ""))
         ])
  with
  | Some (NetworkError { kind = Connection_reset; _ }) -> true
  | Some (HttpError _ | NetworkError
          { message = _
          ; kind =
              ( Connection_refused
              | Dns_failure
              | Unreachable
              | Tls_error
              | Timeout
              | Local_resource_exhaustion
              | End_of_file
              | Unknown )
          } | Connect_failed _ | TimeoutError _ | AcceptRejected _)
  | Some (ProviderTerminal _ | ProviderFailure _)
  | None -> false
;;

(* ENETDOWN read as Unknown until #52045, and a composite dropped it. It now
   names a missing route, so a leading one is the first known kind and wins
   over a later reset, as any known kind does. *)
let%test "classify_network_exn: Multiple_io keeps a leading no-route errno as a known kind" =
  match
    classify_network_exn
      (multiple_io_exn
         [ Eio.Exn.X (Eio_unix.Unix_error (Unix.ENETDOWN, "connect", ""))
         ; Eio.Exn.X (Eio_unix.Unix_error (Unix.ECONNRESET, "read", ""))
         ])
  with
  | Some (NetworkError { kind = Unreachable; _ }) -> true
  | Some (HttpError _ | NetworkError
          { message = _
          ; kind =
              ( Connection_refused
              | Dns_failure
              | Tls_error
              | Timeout
              | Local_resource_exhaustion
              | Connection_reset
              | End_of_file
              | Unknown )
          } | Connect_failed _ | TimeoutError _ | AcceptRejected _)
  | Some (ProviderTerminal _ | ProviderFailure _)
  | None -> false
;;

let%test "classify_network_exn: Multiple_io does not prefer a reset over a refusal" =
  match
    classify_network_exn
      (multiple_io_exn
         [ Eio.Exn.X (Eio_unix.Unix_error (Unix.ECONNREFUSED, "connect", ""))
         ; Eio.Exn.X (Eio_unix.Unix_error (Unix.ECONNRESET, "read", ""))
         ])
  with
  | Some (NetworkError { kind = Connection_refused; _ }) -> true
  | Some (HttpError _ | NetworkError
          { message = _
          ; kind =
              ( Dns_failure
              | Unreachable
              | Tls_error
              | Timeout
              | Local_resource_exhaustion
              | Connection_reset
              | End_of_file
              | Unknown )
          } | Connect_failed _ | TimeoutError _ | AcceptRejected _)
  | Some (ProviderTerminal _ | ProviderFailure _)
  | None -> false
;;
