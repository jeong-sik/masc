
(** Tool_local_runtime_http — curl-shelled HTTP helpers for local
    runtime probing.

    All requests:
    - Force HTTP/1.1 ([--http1.1]) — keeps curl off proxies that
      mishandle HTTP/2.
    - Run through [Process_eio.run_argv_with_status] with an explicit
      [~timeout_sec].
    - Append [\\n%\{http_code\}] to capture the status code as the
      last line of the body (parsed by
      {!split_http_body_and_status}), except
      {!http_post_json_response_with_headers}, which asks for the response
      headers with [-i] and reads the status from the status line.

    {b Include runtime:} starts with [include Tool_local_runtime_core]
    so siblings ({!Tool_local_runtime_verify}, {!Tool_local_runtime_probe})
    receive the core surface transitively via
    [include Tool_local_runtime_http].

    Internal helpers stay private. *)

include module type of struct
  include Tool_local_runtime_core
end

(** {1 String / JSON helpers} *)

val int_member : Yojson.Safe.t -> string -> int option
(** [int_member json key] reads [json.key] as an int.  Accepts both
    [\`Int n] and [\`Intlit s] (parsed via [parse_int_opt]).  Returns
    [None] when the field is missing, the wrong type, or
    [Intlit] failed to parse. *)

val string_member : Yojson.Safe.t -> string -> string option
(** [string_member json key] reads [json.key] as a non-empty string.
    Returns [None] when the field is missing, not a string, or the
    string is empty after trimming. *)

(** {1 GET helpers} *)

type http_get_response =
  { http_status : int option
  ; effective_url : string option
  ; redirect_url : string option
  ; content_type : string option
  ; downloaded_bytes : int option
  ; body : string
  }
(** Structured curl GET response metadata.  [body] is the response body with
    curl's write-out metadata stripped.  [effective_url], [redirect_url],
    [content_type], and [downloaded_bytes] are populated from curl write-out
    fields when available. *)

(** Why curl did not deliver a response. *)
type transport_failure =
  | Curl_exited of int
      (** The exit code {!Process_eio} reports for curl: curl(1) EXIT CODES,
          or [127] when the runner could not run it. *)
  | Timed_out  (** The call's time budget ran out and the runner stopped curl. *)
  | Curl_signaled of int  (** OCaml's signal number, as [Unix.WSIGNALED] gives it. *)
  | Curl_stopped of int

val transport_failure_of_status : Unix.process_status -> transport_failure option
(** [None] for a completed run with code [0]; classified with
    {!Process_eio.exit_reason_of_status}. *)

val transport_failure_to_string : url:string -> transport_failure -> string
(** The operator text: ["curl exit code 6 for <url>"]. *)

val transport_failure_cause : transport_failure -> string
(** The cause without the URL, for a reply a model reads:
    ["curl exit 6 (could not resolve host)"]. A code without a named cause is
    reported by number; a signal is reported without its number. *)

type pinned_resolution =
  { host : string  (** The URL's host exactly as {!Uri.host} returns it. *)
  ; port : int
  ; first_address : Ipaddr.t
  ; other_addresses : Ipaddr.t list
  }
(** The addresses curl must connect to for [host:port], instead of its own
    lookup ([curl --resolve]). *)

val http_get_text_response_with_headers :
  ?timeout_sec:int ->
  ?headers:(string * string) list ->
  ?follow_redirects:bool ->
  ?max_redirects:int ->
  ?compressed:bool ->
  ?max_response_bytes:int ->
  ?pinned_resolution:pinned_resolution ->
  string ->
  (http_get_response, transport_failure) Result.t
(** [http_get_text_response_with_headers ?timeout_sec ?headers url] issues a
    [GET url] via curl and returns both body text and curl write-out metadata.

    It is the metadata-preserving form of
    {!http_get_text_with_status_with_headers}. With [pinned_resolution], curl
    connects only to its addresses for that host and port, with or without a
    trailing dot, and ignores proxy environment variables. *)

val http_get_text_with_status_with_headers :
  ?timeout_sec:int ->
  ?headers:(string * string) list ->
  ?follow_redirects:bool ->
  ?max_redirects:int ->
  ?compressed:bool ->
  ?max_response_bytes:int ->
  ?pinned_resolution:pinned_resolution ->
  string ->
  ((int option * string), string) Result.t
(** [http_get_text_with_status_with_headers ?timeout_sec ?headers url]
    issues a [GET url] via curl.  Returns
    [Ok (http_status_opt, body)] on curl exit 0, where:

    - [http_status_opt = Some n] when curl emitted a status line, or
      [None] when the body lacked a trailing status line.
    - [body] is the response body with the status-code suffix stripped.

    [timeout_sec] defaults to 10 (floored at 1).
    [headers] defaults to [\[\]]; appended in left-to-right order
    (each pair becomes [-H "name: value"]).
    [follow_redirects] defaults to [false]; when [true], curl follows
    redirects up to [max_redirects] (default 3).
    [compressed] enables curl's transparent compression handling.
    [max_response_bytes], when set, asks curl to cap the response.

    Errors include curl exit code, signals, and stop reasons. *)

val curl_get_argv_for_test :
  ?timeout_sec:int ->
  ?headers:(string * string) list ->
  ?follow_redirects:bool ->
  ?max_redirects:int ->
  ?compressed:bool ->
  ?max_response_bytes:int ->
  ?pinned_resolution:pinned_resolution ->
  string ->
  string list

val curl_get_config_for_test : headers:(string * string) list -> string option

(** Pure curl argv and stdin config builders exposed for focused regression tests. *)

val http_get_text_with_status :
  ?timeout_sec:int ->
  ?max_response_bytes:int ->
  ?pinned_resolution:pinned_resolution ->
  string ->
  ((int option * string), string) Result.t
(** [http_get_text_with_status] is
    {!http_get_text_with_status_with_headers} with no extra headers.
    [max_response_bytes], when set, asks curl to cap the response. *)

val http_get_json_with_status :
  ?timeout_sec:int ->
  ?pinned_resolution:pinned_resolution ->
  string ->
  ((int option * Yojson.Safe.t), string) Result.t
(** [http_get_json_with_status ?timeout_sec ?pinned_resolution url] composes
    {!http_get_text_with_status} + [Yojson.Safe.from_string].  Returns
    [Error "invalid json from <url>: <msg>"] on parse failure. *)

(** {1 POST helpers} *)

val http_post_json_text_with_status_with_headers :
  timeout_sec:int ->
  ?headers:(string * string) list ->
  ?pinned_resolution:pinned_resolution ->
  url:string ->
  body_json:string ->
  unit ->
  ((int option * string), string) Result.t
(** [http_post_json_text_with_status_with_headers ~timeout_sec
      ?headers ~url ~body_json ()] issues a [POST url] with
    [Content-Type: application/json] and [body_json] as the request
    body.  Returns [Ok (http_status_opt, body_text)] on curl exit 0.

    [timeout_sec] is required (no default — caller must commit to a
    bound).  [headers] defaults to [\[\]] and is appended after the
    built-in [Content-Type] header. *)

val http_post_json_text_with_status :
  timeout_sec:int ->
  url:string ->
  body_json:string ->
  ((int option * string), string) Result.t
(** [http_post_json_text_with_status] is
    {!http_post_json_text_with_status_with_headers} with no extra
    headers. *)

type http_header_response =
  { status : int
  ; headers : (string * string) list
        (** In the order the server sent them, names as it wrote them. A caller
            that looks one up compares case-insensitively. *)
  ; body : string
  }

val split_http_response_with_headers : string -> http_header_response option
(** The response in [curl -i] output: the status line and headers of the last
    non-interim block, then the body. [None] when the text does not open with
    an HTTP status line or has no end of header block. A [1xx] block is
    skipped. One pass over the text, whatever the number of blocks. *)

val http_post_json_response_with_headers :
  timeout_sec:int ->
  ?deadline:Monotonic_deadline.t ->
  ?headers:(string * string) list ->
  url:string ->
  body_json:string ->
  unit ->
  (http_header_response, string) Result.t
(** [http_post_json_response_with_headers ~timeout_sec ?headers ~url ~body_json ()]
    issues a [POST url] via curl with [Content-Type: application/json] and
    keeps the response headers, which {!http_post_json_text_with_status_with_headers}
    drops. A caller must not pass its own [Content-Type]: it would be sent
    twice. The answer is read whole, so a server that holds a stream open ends
    only at [timeout_sec]. An optional [deadline] further bounds both curl and
    its host runner by the remaining fractional seconds. An expired deadline
    returns an error without starting curl. *)

val curl_post_json_argv_for_test :
  timeout_sec:int ->
  ?pinned_resolution:pinned_resolution ->
  url:string ->
  unit ->
  string list

val curl_post_json_response_argv_for_test :
  timeout_sec:int ->
  ?headers:(string * string) list ->
  url:string ->
  body_json:string ->
  unit ->
  string list

val default_json_max_response_bytes : int
(** The most response bytes a JSON POST through curl reads: its
    [--max-filesize], and the bound a caller collecting curl's output keeps. *)

val curl_post_json_config :
  headers:(string * string) list ->
  body_json:string ->
  string
(** The curl config, read with [-K -], for a JSON POST: a [Content-Type]
    header, then [headers], then the body. Each header is sanitized and
    quoted for the config syntax, and the config ends with a newline. A caller
    must not pass its own [Content-Type]: it would be sent twice. *)

val curl_post_json_response_argv_with_timeout :
  timeout_sec:float -> url:string -> string list
(** curl's argv for the POST that config describes: it reads the config from
    stdin, writes the status line and headers ahead of the body ([-i]), stops
    at [timeout_sec] seconds and refuses bodies over
    {!default_json_max_response_bytes}. *)

