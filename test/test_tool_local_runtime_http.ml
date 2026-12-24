open Alcotest

(* A model reads the cause, never the URL it sent: a bare "curl" left a
   Keeper retrying one unresolvable host 16 times. A code without a named
   cause is still reported by number. *)
let test_transport_failure_names_its_cause () =
  let module H = Masc.Tool_local_runtime_http in
  check string "unresolvable host" "curl exit 6 (could not resolve host)"
    (H.transport_failure_cause (H.Curl_exited 6));
  check string "timeout" "curl exit 28 (timed out)"
    (H.transport_failure_cause (H.Curl_exited 28));
  check string "unnamed code keeps its number" "curl exit 99"
    (H.transport_failure_cause (H.Curl_exited 99));
  check string "a signal is named without OCaml's number"
    "curl was killed by a signal"
    (H.transport_failure_cause (H.Curl_signaled Sys.sigkill));
  (* The runner's own budget usually stops curl first and reports a
     synthesized exit; that is a timeout, not curl's code 124. *)
  check bool "the runner's timeout is a timeout" true
    (H.transport_failure_of_status Process_eio.timed_out_status = Some H.Timed_out);
  check string "timeout cause" "timed out before curl answered"
    (H.transport_failure_cause H.Timed_out);
  check bool "curl's own exit keeps its code" true
    (H.transport_failure_of_status (Unix.WEXITED 6) = Some (H.Curl_exited 6));
  check bool "success is no failure" true
    (H.transport_failure_of_status (Unix.WEXITED 0) = None);
  check string "operator text keeps the url" "curl exit code 6 for https://example.invalid/"
    (H.transport_failure_to_string ~url:"https://example.invalid/" (H.Curl_exited 6))

let test_response_with_headers_splits_status_headers_and_body () =
  let split = Masc.Tool_local_runtime_http.split_http_response_with_headers in
  (match
     split
       "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nMcp-Session-Id: sess-1\r\n\r\nevent: message\ndata: {}\n\n"
   with
   | Some r ->
       check int "status" 200 r.status;
       check (option string) "header keeps the name as written" (Some "sess-1")
         (List.assoc_opt "Mcp-Session-Id" r.headers);
       check (option string) "content type" (Some "text/event-stream")
         (List.assoc_opt "Content-Type" r.headers);
       (* The blank line inside an event stream belongs to the body. *)
       check string "body is everything after the first blank line"
         "event: message\ndata: {}\n\n" r.body
   | None -> fail "expected a response");
  (match split "HTTP/1.1 202 Accepted\r\nContent-Length: 0\r\n\r\n" with
   | Some r ->
       check int "no-body status" 202 r.status;
       check string "no body" "" r.body
   | None -> fail "expected a response for an empty body");
  (* Bare LF, as a proxy or a fixture may write. *)
  (match split "HTTP/1.1 200 OK\nX-A: b\n\n{\"ok\":true}" with
   | Some r -> check string "bare lf body" "{\"ok\":true}" r.body
   | None -> fail "expected a response for bare lf")

let test_response_with_headers_tolerates_odd_framing () =
  let split = Masc.Tool_local_runtime_http.split_http_response_with_headers in
  (match split "HTTP/1.1  200  OK\r\nX-A: b\r\n\r\nbody" with
   | Some r -> check int "two spaces" 200 r.status
   | None -> fail "expected a response with two spaces in the status line");
  (match split "\r\nHTTP/1.1 200 OK\r\n\r\nbody" with
   | Some r -> check string "leading blank line" "body" r.body
   | None -> fail "expected a response after a leading blank line");
  (* Read in one pass: 40k interim blocks and then a response. *)
  let interim = Buffer.create (40_000 * 27) in
  for _ = 1 to 40_000 do
    Buffer.add_string interim "HTTP/1.1 100 Continue\r\n\r\n"
  done;
  Buffer.add_string interim "HTTP/1.1 200 OK\r\n\r\nx";
  (match split (Buffer.contents interim) with
   | Some r ->
       check int "final status" 200 r.status;
       check string "body" "x" r.body
   | None -> fail "expected a response after many interim blocks")

let test_response_with_headers_skips_an_interim_block () =
  let split = Masc.Tool_local_runtime_http.split_http_response_with_headers in
  (match split "HTTP/1.1 100 Continue\r\n\r\nHTTP/1.1 200 OK\r\nX-A: b\r\n\r\nbody" with
   | Some r ->
       check int "the final status, not the interim one" 200 r.status;
       check string "body" "body" r.body
   | None -> fail "expected a response after the interim block")

let test_response_with_headers_refuses_what_is_not_a_response () =
  let split = Masc.Tool_local_runtime_http.split_http_response_with_headers in
  check bool "plain text" true (split "not http\r\n\r\nbody" = None);
  check bool "no end of header block" true (split "HTTP/1.1 200 OK\r\nX-A: b" = None);
  check bool "empty" true (split "" = None)

let test_curl_post_response_argv_includes_headers_and_one_content_type () =
  let headers =
    [ ("Authorization", "Bearer " ^ "k"); ("Accept", "application/json, text/event-stream") ]
  in
  let body_json = "{\"a\":1}" in
  let argv =
    Masc.Tool_local_runtime_http.curl_post_json_response_argv_for_test ~timeout_sec:7
      ~headers ~url:"https://example.invalid/mcp" ~body_json ()
  in
  let config =
    Masc.Tool_local_runtime_http.curl_post_json_config ~headers ~body_json
  in
  check string "argv0" "curl" (List.hd argv);
  check string "-q first so ~/.curlrc is not read" "-q" (List.nth argv 1);
  check bool "-g disables URL globbing" true (List.mem "-g" argv);
  check bool "reads config from stdin" true
    (List.exists2 (fun a b -> String.equal a "-K" && String.equal b "-")
       (List.filteri (fun i _ -> i < List.length argv - 1) argv) (List.tl argv));
  check bool "response headers are asked for" true (List.mem "-i" argv);
  (* Through an HTTPS proxy curl would print the CONNECT block first. *)
  check bool "no proxy CONNECT block in the output" true
    (List.mem "--suppress-connect-headers" argv);
  check bool "no write-out: the status line carries the status" false (List.mem "-w" argv);
  check bool "headers stay out of argv" false (List.mem "-H" argv);
  check bool "credentials stay out of argv" false
    (List.exists (fun a -> String_util.contains_substring a "Authorization") argv);
  check bool "body stays out of argv" false (List.mem "-d" argv);
  check bool "-- precedes url" true
    (List.exists2
       (fun a b -> String.equal a "--" && String.equal b "https://example.invalid/mcp")
       (List.filteri (fun i _ -> i < List.length argv - 1) argv) (List.tl argv));
  check string "url last" "https://example.invalid/mcp" (List.nth argv (List.length argv - 1));
  let config_lines = String.split_on_char '\n' config in
  check int "one content type in stdin config" 1
    (List.length
       (List.filter
          (fun line -> String.equal line "header = \"Content-Type: application/json\"")
          config_lines));
  check bool "auth header in stdin config" true
    (List.mem ("header = \"Authorization: Bearer " ^ "k\"") config_lines);
  check bool "body passed via data-raw in stdin config" true
    (List.mem "data-raw = \"{\\\"a\\\":1}\"" config_lines)

let test_curl_get_argv_keeps_curl_as_executable_with_headers () =
  let headers =
    [
      ("User-Agent", "Mozilla/5.0 (compatible; MASC-FetchWeb/1.0)");
      ("Accept-Language", "en-US,en;q=0.8");
    ]
  in
  let argv =
    Masc.Tool_local_runtime_http.curl_get_argv_for_test
      ~timeout_sec:30
      ~headers
      ~follow_redirects:true
      ~max_redirects:3
      ~compressed:true
      ~max_response_bytes:2_000_000
      "https://example.com/page"
  in
  let config = Masc.Tool_local_runtime_http.curl_get_config_for_test ~headers in
  check string "argv0 remains curl" "curl" (List.hd argv);
  check string "-q disables ~/.curlrc and must come first" "-q" (List.nth argv 1);
  check bool "-g disables URL globbing" true (List.mem "-g" argv);
  check bool "headers passed via stdin config, not -H in argv" false (List.mem "-H" argv);
  check bool "-K - present when headers supplied" true (List.mem "-K" argv);
  check bool "stdin config carries header lines" true
    (match config with
     | Some text -> String_util.contains_substring text "header = \"Accept-Language: en-US,en;q=0.8\""
     | None -> false);
  check bool "-- precedes url" true (List.mem "--" argv);
  check bool "redirect arg present" true (List.mem "--location" argv);
  check bool "compression arg present" true (List.mem "--compressed" argv);
  check bool "body cap arg present" true (List.mem "--max-filesize" argv);
  check bool "body cap does not force range response" false (List.mem "--range" argv);
  check bool "curl emits structured metadata" true
    (List.exists
       (fun arg ->
         String_util.contains_substring arg "%{url_effective}"
         && String_util.contains_substring arg "%{content_type}")
       argv);
  check bool "curl is not repeated after headers" false (List.mem "curl" (List.tl argv))

let () =
  run "tool_local_runtime_http"
    [
      ( "http",
        [
          test_case "transport failure names its cause" `Quick
            test_transport_failure_names_its_cause;
          test_case "response with headers splits status, headers and body" `Quick
            test_response_with_headers_splits_status_headers_and_body;
          test_case "response with headers skips an interim block" `Quick
            test_response_with_headers_skips_an_interim_block;
          test_case "response with headers tolerates odd framing" `Quick
            test_response_with_headers_tolerates_odd_framing;
          test_case "response with headers refuses what is not a response" `Quick
            test_response_with_headers_refuses_what_is_not_a_response;
          test_case "curl post response argv asks for headers, one content type" `Quick
            test_curl_post_response_argv_includes_headers_and_one_content_type;
          test_case "curl argv keeps executable before headers" `Quick
            test_curl_get_argv_keeps_curl_as_executable_with_headers;
        ] );
    ]
