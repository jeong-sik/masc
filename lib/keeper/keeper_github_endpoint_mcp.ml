(** See keeper_github_endpoint_mcp.mli. *)

type dispatch = {
  name : string;
  run :
    deadline:Monotonic_deadline.t ->
    timeout_sec:float ->
    on_receipt:(Keeper_sandbox_remote.execution_observation -> unit) ->
    Masc_exec.Sandbox_target.runner;
  overhead_sec : float;
  redact : string -> string;
}

let dispatch remote ~redact =
  { name = Keeper_sandbox_remote.name remote
  ; run =
      (fun ~deadline ~timeout_sec ~on_receipt ->
        Keeper_sandbox_remote.runner ~on_receipt ~deadline ~timeout_sec remote)
  ; overhead_sec = Keeper_sandbox_remote.dispatch_overhead_sec remote
  ; redact
  }
;;

(* The script's own stdout lines. They are words with no shell syntax, so the
   script prints them as they are. *)
let curl_started_line = "masc-endpoint-curl"
let token_shape_line = "masc-endpoint-token-shape"
let response_end_line = "masc-endpoint-end"

(* [gh] reads the token from wherever this Keeper's login put it: the
   [hosts.yml] under the GH_CONFIG_DIR the runner injects, or the endpoint's
   keyring. Its stdin is closed, so it cannot eat the curl config. The token
   then lives only in a shell variable and the pipe into curl, and the shape
   check keeps it from adding lines to curl's config.

   The first line tells how far the script got. Under [set -e] a failing curl
   ends the script with curl's own code before the last line, so the last line
   arrives only after curl wrote its whole response. The shim drops output it
   has not forwarded a moment after the script exits and says nothing about it
   in the trailer, so that line is the one proof that the response is whole. *)
let script ~named =
  {|set -eu
export LC_ALL=C
host=$1
shift
|}
  ^ (if named then
       {|login=$1
shift
token=$(gh auth token --hostname "$host" --user "$login" </dev/null)|}
     else {|token=$(gh auth token --hostname "$host" </dev/null)|})
  ^ {|
case $token in
  '' | *[!A-Za-z0-9_.-]*)
    printf '%s\n' |}
  ^ token_shape_line
  ^ {|
    exit 1 ;;
esac
printf '%s\n' |}
  ^ curl_started_line
  ^ {|
{ cat; printf 'header = "Authorization: Bearer %s"\n' "$token"; } | "$@"
printf '\n%s\n' |}
  ^ response_end_line
  ^ "\n"
;;

(* [$0] of the script, which a shell names in its own error messages. *)
let script_name = "masc-github-mcp"

(* curl's [--max-time] ends this long before the payload time the shim
   enforces, so a slow server ends as curl's exit 28, which names the cause,
   rather than as the shim's kill. A machine that took long to get ready leaves
   less than was planned here, and then the shim's kill can come first. *)
let curl_finish_margin_sec = 1.0

(* What a POSIX shell exits with when it cannot find a command. *)
let command_not_found_exit = 127

let max_collected_bytes = Tool_local_runtime_http.default_json_max_response_bytes

type sent = (Masc_http_client.response, Mcp_client.send_error) result

type collected = {
  bytes : Buffer.t;
  mutable overflowed : bool;
}

(* The runner logs and drops an exception this callback raises, so going over
   the cap is recorded here rather than raised. The head up to the cap is
   kept: its first line says whether curl started, and a runner may hand over
   the whole output as one chunk. *)
let collect collected chunk =
  if not collected.overflowed
  then (
    let room = max_collected_bytes - Buffer.length collected.bytes in
    if String.length chunk <= room
    then Buffer.add_string collected.bytes chunk
    else (
      Buffer.add_substring collected.bytes chunk 0 room;
      collected.overflowed <- true))
;;

type progress =
  | Curl_started of string  (** The bytes after the first line. *)
  | Token_shape_refused
  | Unmarked_output
  | No_output

let progress_of_stdout stdout =
  match String.index_opt stdout '\n' with
  | None -> if String.equal stdout "" then No_output else Unmarked_output
  | Some newline ->
    let first = String.sub stdout 0 newline in
    if String.equal first curl_started_line
    then
      Curl_started
        (String.sub stdout (newline + 1) (String.length stdout - newline - 1))
    else if String.equal first token_shape_line
    then Token_shape_refused
    else Unmarked_output
;;

let response_end = "\n" ^ response_end_line ^ "\n"

let at dispatch detail = Printf.sprintf "endpoint %s: %s" dispatch.name detail

(* Endpoint text goes through the Keeper's redaction before it is cut, so a
   cut cannot leave half a secret. *)
let endpoint_text dispatch text =
  Exec_policy.truncate_for_log (dispatch.redact (String.trim text))
;;

let with_stderr dispatch detail stderr =
  match String.trim stderr with
  | "" -> detail
  | _ -> detail ^ ": " ^ endpoint_text dispatch stderr
;;

let status_text = function
  | Unix.WEXITED code -> Printf.sprintf "exited %d" code
  | Unix.WSIGNALED signal -> Printf.sprintf "was killed by signal %d" signal
  | Unix.WSTOPPED signal -> Printf.sprintf "was stopped by signal %d" signal
;;

let outcome_text dispatch : Masc_exec.Sandbox_target.run_outcome -> string = function
  | Masc_exec.Sandbox_target.Transport_failed { reason; _ } -> endpoint_text dispatch reason
  | Masc_exec.Sandbox_target.Ran { status; stderr; _ } ->
    with_stderr dispatch ("the script " ^ status_text status) stderr
;;

let curl_failure : Unix.process_status -> Tool_local_runtime_http.transport_failure =
  function
  | Unix.WEXITED code -> Tool_local_runtime_http.Curl_exited code
  | Unix.WSIGNALED signal -> Tool_local_runtime_http.Curl_signaled signal
  | Unix.WSTOPPED signal -> Tool_local_runtime_http.Curl_stopped signal
;;

let response_of_output ~collected after_marker =
  if collected.overflowed
  then Error (Printf.sprintf "the response passed %d bytes" max_collected_bytes)
  else if not (String.ends_with ~suffix:response_end after_marker)
  then
    Error
      "the end of the response did not arrive; the endpoint drops output it could \
       not forward soon after the request ends, which a slow link to this server \
       causes"
  else
    let text =
      String.sub after_marker 0 (String.length after_marker - String.length response_end)
    in
    match Tool_local_runtime_http.split_http_response_with_headers text with
    | None -> Error "curl's output on the endpoint is not an HTTP response"
    | Some { Tool_local_runtime_http.status; headers; body } ->
      Ok { Masc_http_client.status; headers; body }
;;

(* curl has started, so the request may have left. *)
let after_curl_started dispatch ~collected ~after_marker
  : Masc_exec.Sandbox_target.run_outcome -> sent
  = function
  | Masc_exec.Sandbox_target.Ran { status = Unix.WEXITED 0; _ } ->
    response_of_output ~collected after_marker
    |> Result.map_error (fun detail -> Mcp_client.Uncertain (at dispatch detail))
  | Masc_exec.Sandbox_target.Ran { status = Unix.WEXITED code; stderr; _ }
    when code = command_not_found_exit ->
    Error
      (Mcp_client.Unsendable
         (at dispatch (with_stderr dispatch "curl is not installed on the endpoint" stderr)))
  | Masc_exec.Sandbox_target.Ran
      { status = (Unix.WEXITED _ | Unix.WSIGNALED _ | Unix.WSTOPPED _) as status; stderr; _ } ->
    Error
      (Mcp_client.Uncertain
         (at
            dispatch
            (with_stderr
               dispatch
               (Tool_local_runtime_http.transport_failure_cause (curl_failure status))
               stderr)))
  | Masc_exec.Sandbox_target.Transport_failed
      { failure = Masc_exec.Sandbox_target.Payload_timed_out; _ } ->
    Error
      (Mcp_client.Uncertain
         (at dispatch "the endpoint stopped curl when the request's time ran out"))
  | Masc_exec.Sandbox_target.Transport_failed
      { failure = (Masc_exec.Sandbox_target.Lane_unavailable | Runner_deadline _)
      ; reason; _ } ->
    Error (Mcp_client.Uncertain (at dispatch (endpoint_text dispatch reason)))
;;

(* The receipt's child boundary picks the words only; the kind of failure is
   the same for every boundary. *)
let gh_failure ~(boundary : Exec_ssh_protocol.execution_boundary option) ~code =
  match boundary with
  | Some Exec_ssh_protocol.Sandbox_applied when code = command_not_found_exit ->
    "gh is not installed on the endpoint"
  | Some Exec_ssh_protocol.Sandbox_applied ->
    "the endpoint's GitHub login is missing or expired; log in again"
  | Some Exec_ssh_protocol.Exec_failed ->
    "the endpoint's shim could not start the script (exec_failed)"
  | Some Exec_ssh_protocol.Setup_failed ->
    "the endpoint's shim could not set up the script's box (setup_failed)"
  | Some Exec_ssh_protocol.Refused ->
    "the endpoint's shim refused to start the script (refused)"
  | Some Exec_ssh_protocol.Refused_socket ->
    "the endpoint's shim refused the script's socket rule (refused_socket)"
  | Some Exec_ssh_protocol.Refused_write ->
    "the endpoint's shim refused the script's write rule (refused_write)"
  | Some Exec_ssh_protocol.Child_ack_unavailable | None ->
    "gh is not installed on the endpoint, or the endpoint's GitHub login is missing \
     or expired"
;;

(* The runner read the trailer and the script printed nothing, so it ended
   before curl. *)
let before_curl dispatch ~boundary : Masc_exec.Sandbox_target.run_outcome -> sent
  = function
  | Masc_exec.Sandbox_target.Ran { status = Unix.WEXITED 0; _ } ->
    Error
      (Mcp_client.Uncertain
         (at dispatch "the script exited 0 without its first line, so its output cannot be read"))
  | Masc_exec.Sandbox_target.Ran { status = Unix.WEXITED code; stderr; _ }
    when code <= command_not_found_exit ->
    Error (Mcp_client.Unsendable (at dispatch (with_stderr dispatch (gh_failure ~boundary ~code) stderr)))
  | Masc_exec.Sandbox_target.Ran
      { status = (Unix.WEXITED _ | Unix.WSIGNALED _ | Unix.WSTOPPED _) as status; stderr; _ } ->
    Error
      (Mcp_client.Unsent
         (at
            dispatch
            (with_stderr
               dispatch
               ("the endpoint's gh " ^ status_text status ^ " before the request started")
               stderr)))
  | Masc_exec.Sandbox_target.Transport_failed
      { failure = Masc_exec.Sandbox_target.Payload_timed_out; _ } ->
    Error
      (Mcp_client.Unsent
         (at dispatch "the endpoint's gh did not finish before the request's time ran out"))
  | Masc_exec.Sandbox_target.Transport_failed
      { failure = (Masc_exec.Sandbox_target.Lane_unavailable | Runner_deadline _)
      ; reason; _ } ->
    Error (Mcp_client.Unsendable (at dispatch (endpoint_text dispatch reason)))
;;

let without_output dispatch ~receipt outcome : sent =
  match (receipt : Keeper_sandbox_remote.execution_observation option) with
  | Some
      (Keeper_sandbox_remote.Execution_unavailable
         (Keeper_sandbox_remote.Request_withheld_at_deadline
         | Keeper_sandbox_remote.Connection_not_ready)) ->
    Error (Mcp_client.Unsent (at dispatch (outcome_text dispatch outcome)))
  | Some (Keeper_sandbox_remote.Execution_unavailable Keeper_sandbox_remote.Request_not_sent) ->
    Error (Mcp_client.Unsendable (at dispatch (outcome_text dispatch outcome)))
  | Some
      (Keeper_sandbox_remote.Execution_unavailable
         (Keeper_sandbox_remote.Transport_unavailable _ | Keeper_sandbox_remote.Invalid_receipt _)) ->
    Error (Mcp_client.Uncertain (at dispatch (outcome_text dispatch outcome)))
  | Some (Keeper_sandbox_remote.Execution_observed (execution, _)) ->
    before_curl dispatch ~boundary:(Some execution.Exec_ssh_protocol.boundary) outcome
  | Some
      (Keeper_sandbox_remote.Execution_unavailable
         (Keeper_sandbox_remote.Peer_receipt_missing
         | Keeper_sandbox_remote.Shim_refused_without_receipt)) ->
    before_curl dispatch ~boundary:None outcome
  | None ->
    Error
      (Mcp_client.Uncertain
         (at dispatch ("the runner gave no receipt; " ^ outcome_text dispatch outcome)))
;;

let decide dispatch ~collected ~receipt outcome : sent =
  match progress_of_stdout (Buffer.contents collected.bytes) with
  | Curl_started after_marker -> after_curl_started dispatch ~collected ~after_marker outcome
  | Token_shape_refused ->
    Error
      (Mcp_client.Unsendable
         (at dispatch "the endpoint's gh printed something that is not a GitHub token; log in again"))
  | Unmarked_output ->
    Error
      (Mcp_client.Uncertain
         (at
            dispatch
            "the endpoint wrote output before the script's first line; check whether the \
             remote user's shell startup files write to stdout"))
  | No_output -> without_output dispatch ~receipt outcome
;;

let header_is lowercase_name (name, _) =
  String.equal (String.lowercase_ascii name) lowercase_name
;;

let send dispatch ~login ~hostname ~deadline_s ~deadline ~url ~headers ~body : sent =
  if List.exists (header_is "authorization") headers
  then
    Error
      (Mcp_client.Unsendable
         (at
            dispatch
            "the request carries its own Authorization header, and this transport sends \
             the endpoint's GitHub login"))
  else if deadline_s -. dispatch.overhead_sec -. curl_finish_margin_sec <= 0.
  then
    Error
      (Mcp_client.Unsendable
         (at
            dispatch
            (Printf.sprintf
               "the endpoint's connect and drain allowance (%.0fs) leaves no time for a \
                request in the %.0fs MCP deadline; lower the endpoint's connect timeout"
               dispatch.overhead_sec
               deadline_s)))
  else
    let payload_sec = Monotonic_deadline.remaining_seconds deadline -. dispatch.overhead_sec in
    let curl_sec = payload_sec -. curl_finish_margin_sec in
    if curl_sec <= 0.
    then
      Error
        (Mcp_client.Unsent
           (at dispatch "the MCP deadline left no time to start the request on the endpoint"))
    else
      let collected = { bytes = Buffer.create 4096; overflowed = false } in
      let receipt = ref None in
      let config =
        Tool_local_runtime_http.curl_post_json_config
          ~headers:(List.filter (fun header -> not (header_is "content-type" header)) headers)
          ~body_json:body
      in
      let argv =
        [ "sh"; "-c"; script ~named:(Option.is_some login); script_name; hostname ]
        @ Option.to_list login
        @ Tool_local_runtime_http.curl_post_json_response_argv_with_timeout
            ~timeout_sec:curl_sec
            ~url
      in
      let outcome =
        dispatch.run
          ~deadline
          ~timeout_sec:payload_sec
          ~on_receipt:(fun observation -> receipt := Some observation)
          ~on_stdout_chunk:(Some (collect collected))
          ~on_stderr_chunk:None
          ~stdin_content:(Some config)
          ~argv
          ~env:[||]
          ~cwd:None
      in
      decide dispatch ~collected ~receipt:!receipt outcome
;;

let post ?login dispatch ~hostname ~deadline_s : Mcp_client.post =
  { deadline_s; send = send dispatch ~login ~hostname ~deadline_s }
;;
