(* Server_reads against the server's frozen answers
   (apps/fixtures/keeper_chat/api_wire.json) and a local HTTP server. *)

open Masc_desktop_chat
open Http_test_server
module Reads = Masc_desktop_net.Server_reads

let api_wire =
  In_channel.with_open_bin "../../../fixtures/keeper_chat/api_wire.json" In_channel.input_all |> Yojson.Safe.from_string

let member name = function
  | `Assoc fields -> (
    match List.assoc_opt name fields with Some value -> value | None -> Alcotest.failf "no %s" name)
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ -> Alcotest.failf "%s of a non-object" name

let fixture path = List.fold_left (fun json name -> member name json) api_wire path |> Yojson.Safe.to_string

let ok = function
  | Ok value -> value
  | Error message -> Alcotest.failf "refused: %s" message

let roster_names (roster : Reads.roster) =
  ( List.map (fun (row : Keeper_chat_wire_t.keeper_roster_row) -> row.name) roster.rows,
    List.map (fun (row : Keeper_chat_wire_t.keeper_roster_unreadable_row) -> row.name) roster.unreadable )

let roster_items () =
  let roster = ok (Reads.roster_of_body (Printf.sprintf {|{"count":2,"items":%s}|} (fixture [ "keeper_roster_mixed_items" ]))) in
  Alcotest.(check (pair (list string) (list string)))
    "each item by its own decoder" ([ "wire-fixture" ], [ "wire-broken" ]) (roster_names roster);
  let serving = fixture [ "keeper_roster_rows"; "serving" ] and resting = fixture [ "keeper_roster_rows"; "resting" ] in
  let roster = ok (Reads.roster_of_body (Printf.sprintf {|{"items":[%s,%s]}|} serving resting)) in
  Alcotest.(check (list (option (float 0.))))
    "a resting path keeps its release time" [ None; Some 4102444800.0 ]
    (List.map (fun (row : Keeper_chat_wire_t.keeper_roster_row) -> row.runtime_path_rest.release_at) roster.rows)

let roster_refusals () =
  let refused body = match Reads.roster_of_body body with Ok _ -> false | Error _ -> true in
  Alcotest.(check bool) "no items" true (refused {|{"count":0}|});
  Alcotest.(check bool) "items twice" true (refused {|{"items":[],"items":[]}|});
  Alcotest.(check bool) "an item not an object" true (refused {|{"items":[1]}|});
  Alcotest.(check bool) "a row without health" true (refused {|{"items":[{"name":"a","status":"s","phase":"p"}]}|});
  Alcotest.(check bool) "junk after the value" true (refused {|{"items":[]} x|})

let history_pages () =
  let page name = ok (Reads.history_page_of_body (fixture [ "history_pages"; name ])) in
  let with_more = page "with_more" and terminal = page "terminal" in
  Alcotest.(check (option string)) "a continuation" (Some "opaque-cursor") with_more.next_cursor;
  Alcotest.(check bool) "has more" true with_more.has_more;
  Alcotest.(check (option string)) "a terminal page writes null" None terminal.next_cursor;
  Alcotest.(check int) "rows" 2 (List.length terminal.messages);
  Alcotest.(check int) "message details" 3 (List.length (page "message_details").messages)

(* A whoami answer as lib/auth_preview.ml writes it: principal_json, the
   role and binding_json. It is not in api_wire.json, which freezes the
   keeper-chat encoders only. *)
let whoami_body kind id =
  Printf.sprintf {|{"principal":{"kind":"%s","id":"%s"},"role":"worker","binding":{"kind":"pat","id":"pat-1"}}|} kind id

let principal_text (principal : Masc_desktop_net.Whoami_t.principal) =
  (match principal.kind with Human -> "human " | Service -> "service ") ^ principal.id

let whoami_bodies () =
  let read body = Result.map principal_text (Reads.principal_of_body body) in
  Alcotest.(check (result string string)) "a person" (Ok "human u-1") (read (whoami_body "human" "u-1"));
  Alcotest.(check (result string string)) "a service" (Ok "service s-1") (read (whoami_body "service" "s-1"));
  let refused body = Result.is_error (read body) in
  Alcotest.(check bool) "a kind the app does not know" true (refused (whoami_body "robot" "r-1"));
  Alcotest.(check bool) "no principal" true (refused {|{"role":"worker"}|});
  Alcotest.(check bool) "junk after the value" true (refused (whoami_body "human" "u-1" ^ " x"))

let failure =
  Alcotest.testable
    (fun ppf -> function
      | Reads.Token_refused -> Format.pp_print_string ppf "Token_refused"
      | No_answer _ -> Format.pp_print_string ppf "No_answer"
      | Refused status -> Format.fprintf ppf "Refused %d" status
      | Unreadable message -> Format.fprintf ppf "Unreadable %S" message
      | Raised message -> Format.fprintf ppf "Raised %S" message)
    (fun a b ->
      match (a, b) with
      | Reads.Unreadable _, Reads.Unreadable _ -> true
      | (Token_refused | No_answer _ | Refused _ | Unreadable _ | Raised _), _ -> a = b)

let roster_over_http () =
  let body = Printf.sprintf {|{"items":%s}|} (fixture [ "keeper_roster_mixed_items" ]) in
  with_server [ Close (answer "200 OK" body) ] @@ fun env server requests _ ->
  let roster = Reads.roster env ~timeout_s:5. server in
  (match roster with
   | Ok roster ->
     Alcotest.(check (pair (list string) (list string))) "read" ([ "wire-fixture" ], [ "wire-broken" ]) (roster_names roster)
   | Error _ -> Alcotest.fail "no roster");
  match requests () with
  | [ request ] ->
    Alcotest.(check string) "request line" "GET /base/api/v1/gate/keepers?detailed=false HTTP/1.1" request.line;
    Alcotest.(check (option string)) "bearer" (Some "Bearer worker-token") (List.assoc_opt "authorization" request.headers);
    Alcotest.(check (option string)) "host with the port"
      (Option.map (Printf.sprintf "127.0.0.1:%d") (Uri.port server.base_uri))
      (List.assoc_opt "host" request.headers)
  | requests -> Alcotest.failf "%d requests" (List.length requests)

(* The port goes in Host only when it is not the scheme's default. *)
let host_header () =
  let host address =
    List.assoc_opt "host"
      (Masc_desktop_net.Http_exchange.headers
         { base_uri = Uri.of_string address; credential = Bearer "t" }
         ~exchange:Read ~accept:"a")
  in
  Alcotest.(check (option string)) "another port" (Some "127.0.0.1:65308") (host "http://127.0.0.1:65308/");
  Alcotest.(check (option string)) "IPv6" (Some "[::1]:8935") (host "http://[::1]:8935/");
  Alcotest.(check (option string)) "http's own port" None (host "http://masc.example:80/");
  Alcotest.(check (option string)) "https's own port" None (host "https://masc.example:443/");
  Alcotest.(check (option string)) "no port" None (host "https://masc.example/");
  (* The header names the port, so the request must not go out as HTTP/2,
     whose :authority piaf writes without it. *)
  Alcotest.(check bool) "HTTP/1.1 at most" true
    (match Masc_desktop_net.Http_exchange.client_config.max_http_version with
     | HTTP_1_1 -> true
     | HTTP_1_0 | HTTP_2 -> false);
  (* A client that follows a redirect sends the bearer, the session cookie
     and the CSRF token to the address the response names. *)
  Alcotest.(check bool) "no redirect is followed" false
    Masc_desktop_net.Http_exchange.client_config.follow_redirects

let same_server () =
  let server address token : Masc_desktop_net.Http_exchange.server =
    { base_uri = Uri.of_string address; credential = Bearer token }
  in
  let session address cookie : Masc_desktop_net.Http_exchange.server =
    { base_uri = Uri.of_string address; credential = Session { cookie; csrf = "x" } }
  in
  let same = Masc_desktop_net.Http_exchange.same in
  Alcotest.(check bool) "same" true (same (server "http://h:1/" "t") (server "http://h:1/" "t"));
  Alcotest.(check bool) "another token" false (same (server "http://h:1/" "t") (server "http://h:1/" "u"));
  Alcotest.(check bool) "another address" false (same (server "http://h:1/" "t") (server "http://h:2/" "t"));
  Alcotest.(check bool) "the same session" true (same (session "http://h:1/" "c") (session "http://h:1/" "c"));
  Alcotest.(check bool) "a new session" false (same (session "http://h:1/" "c") (session "http://h:1/" "d"));
  Alcotest.(check bool) "a token and a session" false (same (server "http://h:1/" "c") (session "http://h:1/" "c"))

(* A session cookie needs masc's own origin on every request and the CSRF
   token on one that changes something (lib/masc_tui/net/http_client.ml
   does the same). A bearer sends neither. *)
let session_headers () =
  let headers address credential exchange =
    Masc_desktop_net.Http_exchange.headers { base_uri = Uri.of_string address; credential } ~exchange ~accept:"a"
  in
  let session = Masc_desktop_net.Http_exchange.Session { cookie = "c-1"; csrf = "x-1" } in
  let read = headers "http://127.0.0.1:58723/base/" session Read in
  let change = headers "http://127.0.0.1:58723/base/" session Change in
  let header name headers = List.assoc_opt name headers in
  Alcotest.(check (option string)) "the cookie" (Some "__Host-masc_session=c-1") (header "cookie" read);
  Alcotest.(check (option string)) "the origin, with the port" (Some "http://127.0.0.1:58723") (header "origin" read);
  Alcotest.(check (option string)) "no CSRF on a read" None (header "x-masc-csrf-token" read);
  Alcotest.(check (option string)) "CSRF on a change" (Some "x-1") (header "x-masc-csrf-token" change);
  Alcotest.(check (option string)) "no bearer with a session" None (header "authorization" change);
  Alcotest.(check (option string)) "the scheme's own port is left out" (Some "https://masc.example")
    (header "origin" (headers "https://masc.example:443/" session Read));
  Alcotest.(check (option string)) "IPv6" (Some "http://[::1]:8935") (header "origin" (headers "http://[::1]:8935/" session Read));
  let bearer = headers "http://127.0.0.1:58723/" (Bearer "t") Change in
  Alcotest.(check (option string)) "a bearer" (Some "Bearer t") (header "authorization" bearer);
  Alcotest.(check (list (option string))) "a bearer sends no cookie, origin or CSRF" [ None; None; None ]
    (List.map (fun name -> header name bearer) [ "cookie"; "origin"; "x-masc-csrf-token" ])

let history_over_http () =
  with_server [ Close (answer "200 OK" (fixture [ "history_pages"; "terminal" ])) ] @@ fun env server requests _ ->
  (match Reads.history_page env ~timeout_s:5. server ~keeper:"a/b" ~cursor:(Some "c/1=") with
   | Ok page -> Alcotest.(check int) "rows" 2 (List.length page.messages)
   | Error _ -> Alcotest.fail "no page");
  match requests () with
  | [ request ] ->
    Alcotest.(check string) "request line"
      "GET /base/api/v1/keepers/a%2Fb/chat/history/page?limit=40&cursor=c%2F1%3D HTTP/1.1" request.line
  | requests -> Alcotest.failf "%d requests" (List.length requests)

let read_failures () =
  with_server
    [ Close (answer "401 Unauthorized" "{}"); Close (answer "503 Service Unavailable" "");
      Close (answer "403 Forbidden" ""); Close (answer "200 OK" "not json") ]
  @@ fun env server _ _ ->
  let read () = Result.map (fun _ -> ()) (Reads.roster env ~timeout_s:5. server) in
  Alcotest.(check (result unit failure)) "401" (Error Token_refused) (read ());
  Alcotest.(check (result unit failure)) "503" (Error (No_answer (Unavailable 503))) (read ());
  Alcotest.(check (result unit failure)) "403" (Error (Refused 403)) (read ());
  Alcotest.(check (result unit failure)) "not the shape" (Error (Unreadable "")) (read ())

let whoami_over_http () =
  with_server [ Close (answer "200 OK" (whoami_body "service" "s-1")); Close (answer "401 Unauthorized" "{}") ]
  @@ fun env server requests _ ->
  let read () = Result.map principal_text (Reads.whoami env ~timeout_s:5. server) in
  Alcotest.(check (result string failure)) "the token's principal" (Ok "service s-1") (read ());
  Alcotest.(check (result string failure)) "401" (Error Token_refused) (read ());
  match requests () with
  | request :: _ ->
    Alcotest.(check string) "request line" "GET /base/api/v1/auth/whoami HTTP/1.1" request.line;
    Alcotest.(check (option string)) "bearer" (Some "Bearer worker-token") (List.assoc_opt "authorization" request.headers)
  | [] -> Alcotest.fail "no request"

(* One scope per server and account: another way of writing the address
   is the same scope, another port, path, scheme or principal is not. *)
let scopes () =
  let module Scope = Masc_desktop_net.Connection_scope in
  let human : Masc_desktop_net.Whoami_t.principal = { kind = Human; id = "u-1" } in
  let scope ?(principal = human) address = Scope.make ~server:(Uri.of_string address) principal in
  let same a b = Scope.equal (scope a) (scope b) in
  Alcotest.(check bool) "host case, the scheme's own port, the last /" true
    (same "http://Masc.Example/base/" "http://masc.example:80/base");
  Alcotest.(check bool) "https's own port" true (same "https://masc.example/" "https://masc.example:443");
  Alcotest.(check bool) "another port" false (same "http://h:8935/" "http://h:8936/");
  Alcotest.(check bool) "another base path" false (same "http://h:8935/a" "http://h:8935/b");
  Alcotest.(check bool) "another scheme" false (same "http://h:8935/" "https://h:8935/");
  let at principal = scope ~principal "http://h:8935/" in
  Alcotest.(check bool) "another person" false (Scope.equal (at human) (at { kind = Human; id = "u-2" }));
  Alcotest.(check bool) "a service of the same id" false (Scope.equal (at human) (at { kind = Service; id = "u-1" }));
  let key = Scope.key (at human) in
  Alcotest.(check bool) "a folder name of 64 hex digits" true
    (String.length key = 64 && String.for_all (fun c -> (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f')) key)

(* An exception is a defect of the app, said so, and not a network
   failure; cancellation still stops the read. *)
let raised () =
  (match Reads.catching (fun () -> failwith "boom") with
   | Error (Raised message) -> Alcotest.(check bool) "with its words" true (String.length message > 0)
   | Ok () | Error (Token_refused | No_answer _ | Refused _ | Unreadable _) -> Alcotest.fail "not said as raised");
  match Reads.catching (fun () -> raise (Eio.Cancel.Cancelled Exit)) with
  | exception Eio.Cancel.Cancelled _ -> ()
  | Ok () | Error _ -> Alcotest.fail "cancellation was caught"

let () =
  Alcotest.run "server_reads"
    [
      ( "bodies",
        [
          Alcotest.test_case "roster items" `Quick roster_items;
          Alcotest.test_case "roster refusals" `Quick roster_refusals;
          Alcotest.test_case "history pages" `Quick history_pages;
          Alcotest.test_case "whoami" `Quick whoami_bodies;
          Alcotest.test_case "scopes" `Quick scopes;
        ] );
      ( "http",
        [
          Alcotest.test_case "roster" `Quick roster_over_http;
          Alcotest.test_case "host header" `Quick host_header;
          Alcotest.test_case "same server" `Quick same_server;
          Alcotest.test_case "session headers" `Quick session_headers;
          Alcotest.test_case "history" `Quick history_over_http;
          Alcotest.test_case "failures" `Quick read_failures;
          Alcotest.test_case "whoami" `Quick whoami_over_http;
          Alcotest.test_case "raised" `Quick raised;
        ] );
    ]
