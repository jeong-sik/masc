open Alcotest
module Access = Masc.Keeper_access
module Pending = Masc.Keeper_mcp_pending
module Input = Mcp_client_input
open Yojson.Safe.Util

let provider () =
  Keeper_oauth_provider.load ~file_name:"acme"
    ~contents:{|
id = "acme"
label = "Acme"
mcp_url = "https://tools.example.test/private/path?scope=private"
access_token_env = "ACME_ACCESS_TOKEN"
expires_at_env = "ACME_EXPIRES_AT"
refresh_token_file = "/home/keeper/.acme/refresh_token"
renew_before_sec = 600
|} |> Result.get_ok

let reader caller = Masc.Keeper_connection_subject.authorized_subject ~caller

let with_request ?(arguments = `Assoc ["token",`String "private"; "count", `Int 0]) test =
  Eio_main.run @@ fun env ->
  Eio.Switch.run @@ fun sw ->
  let base_path = Filename.temp_dir "masc-connector-input-" "" in
  let current = ref true and clock = Eio.Stdenv.clock env in
  let caller = Access.Operator_keeper_turn in
  let account = Keeper_oauth_account.of_string "work" |> Result.get_ok in
  let host = Pending.host ~clock ~base_path ~keeper:"input-fixture"
      ~provider:(provider ()) ~account ~tool:"publish"
      ~arguments ~declared:(fun () -> true) |> Option.get in
  let handler = Pending.bind host ~current:(fun () -> !current) in
  let ask () =
    let prompt = Input.Forms [{ message="Continue?"; requested_schema=
        Yojson.Safe.from_string {|{"type":"object","properties":{"ok":{"type":"boolean"}},"required":["ok"]}|} }] in
    let deadline = Monotonic_deadline.after ~seconds:30. in
    handler.ask ~deadline prompt in
  let visible () = Pending.visible ~base_path ~authorize:(reader caller) in
  let result, finish = Eio.Promise.create () in
  Eio.Fiber.fork ~sw (fun () -> Eio.Promise.resolve finish (ask ()));
  let rec waiting () =
    match visible () with
    | [row] -> row
    | [] when not (Eio.Promise.is_resolved result) -> Eio.Fiber.yield (); waiting ()
    | _ -> fail "expected one live request" in
  let row = waiting () in
  let id = member "id" row |> to_string in
  let answer = Pending.answer ~base_path ~authorize:(reader caller) ~id in
  test ~base_path ~current ~row ~answer ~visible ~result;
  check int "pending removed" 0 (List.length (visible ()));
  Unix.rmdir base_path

let acceptance = `List [
  `Assoc ["action", `String "accept"; "content", `Assoc ["ok", `Bool false]]]

let submission () =
  with_request @@ fun ~base_path ~current:_ ~row ~answer ~visible ~result ->
  let id = member "id" row |> to_string in
  check string "local account" "work" (member "account" row |> to_string);
  check string "origin only" "https://tools.example.test" (member "server" row |> to_string);
  check bool "masked arguments" true (member "arguments" row |> member "token" <> `String "private");
  check int "ordinary argument" 0 (member "arguments" row |> member "count" |> to_int);
  check bool "unresolved caller cannot list" true
    (Pending.visible ~base_path ~authorize:(reader Access.Unresolved_turn) = []);
  check bool "unresolved caller cannot answer" true
    (Pending.answer ~base_path ~authorize:(reader Access.Unresolved_turn) ~id ~response:acceptance = Unavailable);
  check bool "different workspace cannot answer" true
    (Pending.answer ~base_path:(base_path ^ "-other") ~authorize:(reader Access.Operator_keeper_turn) ~id ~response:acceptance = Unavailable);
  check bool "wrong shape" true (answer ~response:(`String "resume") = Pending.Invalid);
  check int "invalid reply did not consume" 1 (List.length (visible ()));
  let first, second = Eio.Fiber.pair (fun () -> answer ~response:acceptance) (fun () -> answer ~response:acceptance) in
  check bool "only one tab consumes this id" true
    (match first, second with
     | Pending.Recorded (Actions [Accept]), Unavailable
     | Unavailable, Recorded (Actions [Accept]) -> true
     | _ -> false);
  check bool "false is not omitted" true
    (match Eio.Promise.await result with
     | Ok (Input.Replies [{action=Accept; content=Some ["ok", `Bool false]}]) -> true
     | _ -> false)

(* The answer lets the call go on, so the person sees all of it but its secrets. *)
let call_in_view () =
  let arguments = `Assoc
    [ "text", `String {|curl -H "Authorization: Bearer private-word" https://tools.example.test; ./next.sh|}
    ; "db_password", `String "private-word" ] in
  with_request ~arguments @@ fun ~base_path:_ ~current:_ ~row ~answer ~visible:_ ~result:_ ->
  let shown name = member "arguments" row |> member name |> to_string in
  check string "what stands behind a header"
    {|curl -H "Authorization: Bearer [REDACTED]" https://tools.example.test; ./next.sh|} (shown "text");
  check string "a value that its name calls a secret" "[REDACTED]" (shown "db_password");
  check bool "stopped" true (answer ~response:(`String "stop") = Pending.Recorded Stop)

let changed_binding () =
  with_request @@ fun ~base_path:_ ~current ~row:_ ~answer ~visible:_ ~result ->
  current := false;
  check bool "replaced connection refused" true (answer ~response:acceptance = Pending.Unavailable);
  check bool "operation interrupted" true (Eio.Promise.await result = Error Input.Superseded)

let stop () =
  with_request @@ fun ~base_path:_ ~current:_ ~row:_ ~answer ~visible:_ ~result ->
  check bool "local stop recorded" true (answer ~response:(`String "stop") = Pending.Recorded Stop);
  check bool "no answer passed to server" true (Eio.Promise.await result = Error Input.Unanswered)

let ambiguous_arguments () =
  Eio_main.run @@ fun env ->
  let base_path = Filename.temp_dir "masc-connector-input-" "" in
  Fun.protect ~finally:(fun () -> Unix.rmdir base_path) @@ fun () ->
  let account = Keeper_oauth_account.of_string "work" |> Result.get_ok in
  let arguments = `Assoc ["rows", `List [
      `Assoc ["[REDACTED]", `String "first"; "[REDACTED]", `String "second"]]] in
  let host = Pending.host ~clock:(Eio.Stdenv.clock env) ~base_path ~keeper:"input-fixture"
      ~provider:(provider ()) ~account ~tool:"publish" ~arguments
      ~declared:(fun () -> true) |> Option.get in
  let handler = Pending.bind host ~current:(fun () -> true) in
  let deadline = Monotonic_deadline.after ~seconds:1. in
  check bool "a masked key collision cannot enter the shared read" true
    (handler.ask ~deadline Input.State_only = Error Input.Unsupported)

let cases = "live input", [
  test_case "ambiguous masked arguments cannot be offered" `Quick ambiguous_arguments;
  test_case "private answers are scoped, validated and single-use" `Quick submission;
  test_case "the call is in view but for its secrets" `Quick call_in_view;
  test_case "replacement cannot answer for a prior connection" `Quick changed_binding;
  test_case "local stop never creates a provider reply" `Quick stop;
]
