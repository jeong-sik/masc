(** A Remote_ssh Keeper's GitHub MCP requests run as a short script on its
    endpoint ({!Keeper_github_endpoint_mcp}). The cases drive [post] through a
    runner the test owns: one that answers with fixed output and receipts, and
    one that runs the real script with this host's [/bin/sh] and a fake [gh]
    and [curl]. *)

open Alcotest
open Masc
module Endpoint_mcp = Keeper_github_endpoint_mcp
module Remote = Keeper_sandbox_remote
module Target = Masc_exec.Sandbox_target

let hostname = "github.com"
let url = "https://github-mcp.test/mcp/"
let request_body = {|{"jsonrpc":"2.0","id":1,"method":"tools/list"}|}

let request_headers =
  [ "Accept", "application/json, text/event-stream"; "Mcp-Session-Id", "session-7" ]
;;

(* The script's own lines, as the endpoint prints them. *)
let curl_started = "masc-endpoint-curl\n"
let response_end = "\nmasc-endpoint-end\n"
let token_shape = "masc-endpoint-token-shape\n"

let http_answer =
  "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nMcp-Session-Id: session-8\r\n\r\n"
  ^ {|{"jsonrpc":"2.0","id":1,"result":{"tools":[]}}|}
;;

let contains ~needle haystack =
  let n = String.length needle
  and h = String.length haystack in
  let rec scan i =
    i + n <= h && (String.equal (String.sub haystack i n) needle || scan (i + 1))
  in
  n = 0 || scan 0
;;

let kind : Mcp_client.send_error -> string = function
  | Mcp_client.Uncertain _ -> "uncertain"
  | Mcp_client.Unsent _ -> "unsent"
  | Mcp_client.Unsendable _ -> "unsendable"
;;

let detail : Mcp_client.send_error -> string = function
  | Mcp_client.Uncertain text | Mcp_client.Unsent text | Mcp_client.Unsendable text -> text
;;

let observed ?(boundary = Exec_ssh_protocol.Sandbox_applied) ?exit ?signal ?(timed_out = false) ()
  =
  Remote.Execution_observed
    ( { Exec_ssh_protocol.mode = Exec_ssh_protocol.Effect; boundary }
    , { Exec_ssh_protocol.v = Exec_ssh_protocol.V3
      ; exit
      ; signal
      ; timed_out
      ; shim_error = None
      ; observed_syscalls = []
      } )
;;

let observed_of_status = function
  | Unix.WEXITED code -> observed ~exit:code ()
  | Unix.WSIGNALED signal | Unix.WSTOPPED signal -> observed ~signal ()
;;

let ran ?(stderr = "") status = Target.Ran { status; stdout = ""; stderr; output_files = None }

let transport_failed failure reason =
  Target.Transport_failed { failure; reason; stdout = ""; stderr = ""; output_files = None }
;;

type answer =
  { stdout : string
  ; receipt : Remote.execution_observation option
  ; outcome : Target.run_outcome
  }

type call =
  { argv : string list
  ; stdin : string option
  ; payload_sec : float
  }

(* What the Keeper's remote lane would do, answering with [answer]. *)
let answering ?(overhead_sec = 5.0) ~calls answer : Endpoint_mcp.dispatch =
  { Endpoint_mcp.name = "login-box"
  ; overhead_sec
  ; redact = Fun.id
  ; run =
      (fun
        ~deadline:_
        ~timeout_sec
        ~on_receipt
        ~on_stdout_chunk
        ~on_stderr_chunk:_
        ~stdin_content
        ~argv
        ~env:_
        ~cwd:_
      ->
        calls := { argv; stdin = stdin_content; payload_sec = timeout_sec } :: !calls;
        Option.iter (fun chunk -> chunk answer.stdout) on_stdout_chunk;
        Option.iter on_receipt answer.receipt;
        answer.outcome)
  }
;;

let send ?login ?(deadline_s = 30.0) ?(headers = request_headers) dispatch =
  let post = Endpoint_mcp.post ?login dispatch ~hostname ~deadline_s in
  post.Mcp_client.send
    ~deadline:(Monotonic_deadline.after ~seconds:deadline_s)
    ~url
    ~headers
    ~body:request_body
;;

let test_the_host_sends_its_request_in_the_config_and_never_a_login () =
  let calls = ref [] in
  let dispatch =
    answering
      ~calls
      { stdout = curl_started ^ http_answer ^ response_end
      ; receipt = Some (observed ~exit:0 ())
      ; outcome = ran (Unix.WEXITED 0)
      }
  in
  (match send dispatch with
   | Error error -> failf "a whole answer was refused: %s" (detail error)
   | Ok response ->
     check int "the status is the service's" 200 response.Masc_http_client.status;
     check
       (option string)
       "the session id is read from the answer after the first line"
       (Some "session-8")
       (List.find_map
          (fun (name, value) ->
            if String.equal (String.lowercase_ascii name) "mcp-session-id"
            then Some value
            else None)
          response.Masc_http_client.headers));
  match !calls with
  | [ { argv; stdin = Some config; payload_sec } ] ->
    (match argv with
     | "sh" :: "-c" :: _script :: "masc-github-mcp" :: host :: "curl" :: curl_args ->
       check string "gh is asked for this host's login" hostname host;
       check bool "curl is sent to the service" true (List.mem url curl_args);
       (* The script text is where the login line is written; curl's own
          arguments carry no header at all, so none of them can hold it. *)
       List.iter
         (fun arg ->
           check
             bool
             ("curl's argv carries no header: " ^ arg)
             false
             (String.equal arg "-H"
              || String.equal arg "--header"
              || contains ~needle:"Authorization" arg
              || contains ~needle:"Bearer" arg))
         curl_args
     | _ -> fail "the endpoint was not asked to run the script with curl after it");
    check
      bool
      "the config carries the host's headers"
      true
      (contains ~needle:"Mcp-Session-Id: session-7" config);
    check bool "the config carries the body" true (contains ~needle:"tools/list" config);
    check
      bool
      "the config carries no Authorization"
      false
      (contains ~needle:"authorization" (String.lowercase_ascii config));
    check
      bool
      "the payload gets what the deadline leaves after the endpoint's share"
      true
      (payload_sec <= 25.0 && payload_sec > 20.0)
  | _ -> fail "the runner was not called once with a config"
;;

let check_failure ~label ~kind:expected_kind ~phrase = function
  | Ok _ -> failf "%s: became a response" label
  | Error error ->
    check string (label ^ ": kind") expected_kind (kind error);
    check
      bool
      (label ^ ": names the endpoint")
      true
      (String.starts_with ~prefix:"endpoint " (detail error));
    check
      bool
      (Printf.sprintf "%s: says why (%s)" label (detail error))
      true
      (contains ~needle:phrase (detail error))
;;

(* RFC 3.3: how far the script got decides whether the request may have left.
   Before the first line nothing did; after it, curl may have sent it. *)
let test_every_way_the_script_ends_reads_as_its_send_result () =
  let at_cap = String.make Tool_local_runtime_http.default_json_max_response_bytes 'x' in
  List.iter
    (fun (label, answer, expected_kind, phrase) ->
      check_failure
        ~label
        ~kind:expected_kind
        ~phrase
        (send (answering ~calls:(ref []) answer)))
    [ ( "the transport failed before any line"
      , { stdout = ""
        ; receipt =
            Some
              (Remote.Execution_unavailable
                 (Remote.Transport_unavailable Remote.Acceptance_not_read))
        ; outcome = transport_failed Target.Lane_unavailable "ssh: connection reset by peer"
        }
      , "uncertain"
      , "connection reset" )
    ; ( "output came before the first line"
      , { stdout = "Welcome to login-box\n" ^ curl_started ^ http_answer ^ response_end
        ; receipt = Some (observed ~exit:0 ())
        ; outcome = ran (Unix.WEXITED 0)
        }
      , "uncertain"
      , "shell startup files" )
    ; ( "the runner refused the request itself"
      , { stdout = ""
        ; receipt = Some (Remote.Execution_unavailable Remote.Request_not_sent)
        ; outcome =
            transport_failed Target.Lane_unavailable "remote_ssh_endpoint_missing: login-box"
        }
      , "unsendable"
      , "remote_ssh_endpoint_missing" )
    ; ( "the deadline came before a slot"
      , { stdout = ""
        ; receipt = Some (Remote.Execution_unavailable Remote.Request_withheld_at_deadline)
        ; outcome = transport_failed Target.Lane_unavailable "the request deadline left no time"
        }
      , "unsent"
      , "deadline left no time" )
    ; ( "the connection never opened"
      , { stdout = ""
        ; receipt = Some (Remote.Execution_unavailable Remote.Connection_not_ready)
        ; outcome = transport_failed Target.Lane_unavailable "ssh: connection refused"
        }
      , "unsent"
      , "connection refused" )
    ; ( "gh printed something that is not a token"
      , { stdout = token_shape
        ; receipt = Some (observed ~exit:1 ())
        ; outcome = ran (Unix.WEXITED 1)
        }
      , "unsendable"
      , "not a GitHub token" )
    ; ( "the endpoint has no login"
      , { stdout = ""
        ; receipt = Some (observed ~exit:1 ())
        ; outcome = ran ~stderr:"no oauth token found for github.com" (Unix.WEXITED 1)
        }
      , "unsendable"
      , "log in again" )
    ; ( "the endpoint has no gh"
      , { stdout = ""
        ; receipt = Some (observed ~exit:127 ())
        ; outcome = ran ~stderr:"sh: gh: not found" (Unix.WEXITED 127)
        }
      , "unsendable"
      , "gh is not installed" )
    ; ( "gh was killed"
      , { stdout = ""
        ; receipt = Some (observed ~signal:9 ())
        ; outcome = ran (Unix.WSIGNALED 9)
        }
      , "unsent"
      , "before the request started" )
    ; ( "gh ran out of time"
      , { stdout = ""
        ; receipt = Some (observed ~timed_out:true ())
        ; outcome = transport_failed Target.Payload_timed_out "the payload timed out"
        }
      , "unsent"
      , "did not finish" )
    ; ( "the shim sent no receipt and the script ended non-zero"
      , { stdout = ""
        ; receipt = Some (Remote.Execution_unavailable Remote.Peer_receipt_missing)
        ; outcome = ran (Unix.WEXITED 1)
        }
      , "unsendable"
      , "login is missing or expired" )
    ; ( "the receipt could not be read"
      , { stdout = ""
        ; receipt = Some (Remote.Execution_unavailable (Remote.Invalid_receipt "bad frame"))
        ; outcome = ran (Unix.WEXITED 1)
        }
      , "uncertain"
      , "the script exited 1" )
    ; ( "the runner gave no receipt"
      , { stdout = ""; receipt = None; outcome = ran (Unix.WEXITED 1) }
      , "uncertain"
      , "no receipt" )
    ; ( "curl could not reach the service"
      , { stdout = curl_started
        ; receipt = Some (observed ~exit:7 ())
        ; outcome = ran ~stderr:"curl: (7) Failed to connect" (Unix.WEXITED 7)
        }
      , "uncertain"
      , "Failed to connect" )
    ; ( "the endpoint has no curl"
      , { stdout = curl_started
        ; receipt = Some (observed ~exit:127 ())
        ; outcome = ran ~stderr:"sh: curl: not found" (Unix.WEXITED 127)
        }
      , "unsendable"
      , "curl is not installed" )
    ; ( "the endpoint stopped curl at the payload time"
      , { stdout = curl_started
        ; receipt = Some (observed ~timed_out:true ())
        ; outcome = transport_failed Target.Payload_timed_out "the payload timed out"
        }
      , "uncertain"
      , "stopped curl" )
    ; ( "the response stopped before its last line"
      , { stdout = curl_started ^ http_answer
        ; receipt = Some (observed ~exit:0 ())
        ; outcome = ran (Unix.WEXITED 0)
        }
      , "uncertain"
      , "did not arrive" )
    ; ( "curl's output is not HTTP"
      , { stdout = curl_started ^ "not a response" ^ response_end
        ; receipt = Some (observed ~exit:0 ())
        ; outcome = ran (Unix.WEXITED 0)
        }
      , "uncertain"
      , "not an HTTP response" )
      (* One chunk past the cap still keeps the first line, so a request that
         may have left is never read as a missing login. *)
    ; ( "the whole response passed the cap in one chunk"
      , { stdout = curl_started ^ at_cap ^ response_end
        ; receipt = Some (observed ~exit:0 ())
        ; outcome = ran (Unix.WEXITED 0)
        }
      , "uncertain"
      , "passed" )
    ; ( "curl failed after a response past the cap"
      , { stdout = curl_started ^ at_cap
        ; receipt = Some (observed ~exit:63 ())
        ; outcome = ran (Unix.WEXITED 63)
        }
      , "uncertain"
      , "" )
    ]
;;

(* RFC 3.2: the deadline the post promises is kept without asking the
   endpoint anything. *)
let test_a_request_that_cannot_start_in_time_never_reaches_the_runner () =
  let never = { stdout = ""; receipt = None; outcome = ran (Unix.WEXITED 0) } in
  let expect ~label ~kind ~phrase calls result =
    check_failure ~label ~kind ~phrase result;
    check int (label ^ ": the runner was not called") 0 (List.length !calls)
  in
  (let calls = ref [] in
   expect
     ~label:"the endpoint's share is the whole deadline"
     ~kind:"unsendable"
     ~phrase:"lower the endpoint's connect timeout"
     calls
     (send ~deadline_s:5.5 (answering ~overhead_sec:5.0 ~calls never)));
  (let calls = ref [] in
   let post = Endpoint_mcp.post (answering ~calls never) ~hostname ~deadline_s:30.0 in
   expect
     ~label:"the deadline has already passed"
     ~kind:"unsent"
     ~phrase:"left no time"
     calls
     (post.Mcp_client.send
        ~deadline:(Monotonic_deadline.after ~seconds:0.)
        ~url
        ~headers:request_headers
        ~body:request_body));
  let calls = ref [] in
  expect
    ~label:"the request brought its own login"
    ~kind:"unsendable"
    ~phrase:"Authorization header"
    calls
    (send ~headers:[ "Authorization", "Bearer host-token" ] (answering ~calls never))
;;

(* The script itself, under this host's [/bin/sh]. *)

let with_eio f =
  Eio_main.run
  @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  Process_eio.init
    ~cwd_default:Eio.Path.(Eio.Stdenv.fs env / Sys.getcwd ())
    ~proc_mgr:(Eio.Stdenv.process_mgr env)
    ~clock:(Eio.Stdenv.clock env);
  Fun.protect ~finally:Process_eio.reset_for_testing f
;;

let temp_dir () =
  let path = Filename.temp_file "masc-endpoint-mcp-" "" in
  Sys.remove path;
  Unix.mkdir path 0o700;
  path
;;

let save path content = Out_channel.with_open_bin path (fun oc -> output_string oc content)
let read_file path = In_channel.with_open_bin path In_channel.input_all

let install ~dir name body =
  let path = Filename.concat dir name in
  save path ("#!/bin/sh\n" ^ body);
  Unix.chmod path 0o755
;;

(* [gh] reads whatever its stdin holds before it prints the token, so a gh
   that reads stdin would eat curl's config here. [curl] answers with the
   config it read, so the response body is exactly what reached it. *)
let install_fakes ~dir =
  install
    ~dir
    "gh"
    {|printf '%s\n' "$*" > "$FAKE_DIR/gh-argv"
cat > "$FAKE_DIR/gh-stdin"
if [ -n "${FAKE_EXPECTED_USER:-}" ]; then
  [ "${5-}" = "--user" ] && [ "${6-}" = "$FAKE_EXPECTED_USER" ] || exit 1
fi
if [ -n "${FAKE_GH_EXIT:-}" ]; then exit "$FAKE_GH_EXIT"; fi
printf '%s\n' "$FAKE_GH_TOKEN"
|};
  install
    ~dir
    "curl"
    {|printf '%s\n' "$@" > "$FAKE_DIR/curl-argv"
printf 'HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\n\r\n'
cat
|}
;;

(* Runs what the endpoint would run, with [dir] first on PATH. *)
let local_shell ~dir ~env_extra ~sent : Endpoint_mcp.dispatch =
  { Endpoint_mcp.name = "local-sh"
  ; overhead_sec = 0.5
  ; redact = Fun.id
  ; run =
      (fun
        ~deadline:_
        ~timeout_sec
        ~on_receipt
        ~on_stdout_chunk
        ~on_stderr_chunk:_
        ~stdin_content
        ~argv
        ~env:_
        ~cwd:_
      ->
        sent := stdin_content;
        let argv =
          match argv with
          | "sh" :: rest -> "/bin/sh" :: rest
          | other -> other
        in
        let env =
          Array.of_list (("PATH=" ^ dir ^ ":/usr/bin:/bin") :: ("FAKE_DIR=" ^ dir) :: env_extra)
        in
        let status, stdout, stderr =
          Process_eio.run_argv_with_stdin_and_status_split
            ~timeout_sec
            ~env
            ~stdin_content:(Option.value stdin_content ~default:"")
            argv
        in
        Option.iter (fun chunk -> chunk stdout) on_stdout_chunk;
        on_receipt (observed_of_status status);
        Target.Ran { status; stdout; stderr; output_files = None })
  }
;;

let test_the_config_reaches_curl_with_the_login_appended () =
  with_eio
  @@ fun () ->
  let dir = temp_dir () in
  install_fakes ~dir;
  (* A GitHub App installation token has dots and dashes. *)
  let token = "ghs_A1.b2-C3_d4" in
  let sent = ref None in
  match send ~deadline_s:20.0 (local_shell ~dir ~env_extra:[ "FAKE_GH_TOKEN=" ^ token ] ~sent) with
  | Error error -> failf "the script's answer was refused: %s" (detail error)
  | Ok response ->
    (match !sent with
     | None -> fail "the host sent no config"
     | Some config ->
       check
         string
         "curl read the host's config, then the endpoint's login"
         (config ^ Printf.sprintf "header = \"Authorization: Bearer %s\"\n" token)
         response.Masc_http_client.body);
    check
      bool
      "curl's argv carries no login"
      false
      (contains ~needle:token (read_file (Filename.concat dir "curl-argv")));
    check string "gh read nothing from stdin" "" (read_file (Filename.concat dir "gh-stdin"));
    check
      string
      "gh was asked for this host's login"
      ("auth token --hostname " ^ hostname ^ "\n")
      (read_file (Filename.concat dir "gh-argv"))
;;

let test_bound_post_cannot_switch_accounts () =
  with_eio @@ fun () ->
  let dir = temp_dir () in
  install_fakes ~dir;
  let dispatch =
    local_shell ~dir ~env_extra:["FAKE_EXPECTED_USER=checked"; "FAKE_GH_TOKEN=fixture"]
      ~sent:(ref None)
  in
  check bool "a missing account stops before curl" true
    (Result.is_error (send ~login:"different" dispatch));
  check bool "no fallback to the current login" false
    (Sys.file_exists (Filename.concat dir "curl-argv"));
  match send ~login:"checked" dispatch with
  | Error error -> failf "the checked account could not send: %s" (detail error)
  | Ok reply ->
    check bool "the selected account authenticated the request" true
      (contains ~needle:"Bearer fixture" reply.Masc_http_client.body)
;;

let test_a_token_of_another_shape_is_refused_before_curl () =
  with_eio
  @@ fun () ->
  List.iter
    (fun token ->
      let dir = temp_dir () in
      install_fakes ~dir;
      let label = Printf.sprintf "token %S" token in
      check_failure
        ~label
        ~kind:"unsendable"
        ~phrase:"not a GitHub token"
        (send
           ~deadline_s:20.0
           (local_shell ~dir ~env_extra:[ "FAKE_GH_TOKEN=" ^ token ] ~sent:(ref None)));
      check
        bool
        (label ^ ": curl never ran")
        false
        (Sys.file_exists (Filename.concat dir "curl-argv")))
    [ ""; "two words"; "two\nlines"; {|quote"d|}; "semi;colon" ]
;;

let test_a_failing_gh_ends_the_script_before_curl () =
  with_eio
  @@ fun () ->
  let dir = temp_dir () in
  install_fakes ~dir;
  check_failure
    ~label:"gh without a login"
    ~kind:"unsendable"
    ~phrase:"log in again"
    (send
       ~deadline_s:20.0
       (local_shell
          ~dir
          ~env_extra:[ "FAKE_GH_TOKEN=unused"; "FAKE_GH_EXIT=1" ]
          ~sent:(ref None)));
  check bool "curl never ran" false (Sys.file_exists (Filename.concat dir "curl-argv"))
;;

let () =
  run
    "keeper_github_endpoint_mcp"
    [ ( "fixed answers"
      , [ test_case
            "the host sends its request in the config and never a login"
            `Quick
            test_the_host_sends_its_request_in_the_config_and_never_a_login
        ; test_case
            "every way the script ends reads as its send result"
            `Quick
            test_every_way_the_script_ends_reads_as_its_send_result
        ; test_case
            "a request that cannot start in time never reaches the runner"
            `Quick
            test_a_request_that_cannot_start_in_time_never_reaches_the_runner
        ] )
    ; ( "the script under a local sh"
      , [ test_case
            "the config reaches curl with the login appended"
            `Quick
            test_the_config_reaches_curl_with_the_login_appended
        ; test_case "a bound request cannot switch accounts" `Quick
            test_bound_post_cannot_switch_accounts
        ; test_case
            "a token of another shape is refused before curl"
            `Quick
            test_a_token_of_another_shape_is_refused_before_curl
        ; test_case
            "a failing gh ends the script before curl"
            `Quick
            test_a_failing_gh_ends_the_script_before_curl
        ] )
    ]
;;
