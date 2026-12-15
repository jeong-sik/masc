module Client = Mcp_client
module Input = Mcp_client_input
module Mcp = Mcp_protocol.Mcp_types
open Alcotest
open Yojson.Safe.Util

let form message =
  `Assoc ["method", `String "elicitation/create";
          "params", `Assoc ["message", `String message;
            "requestedSchema", `Assoc ["type", `String "object"; "properties", `Assoc []]]]

let need ?requests ?state () =
  `Assoc (["resultType", `String "input_required"]
    @ (match state with Some value -> ["requestState", `String value] | None -> [])
    @ (match requests with Some values -> ["inputRequests", `Assoc values] | None -> []))

let completed = `Assoc ["resultType", `String "complete"; "content", `List []]
let arguments = `Assoc ["repo", `String "first"; "include", `Bool false]

let catalog = [`Assoc ["name", `String "publish"; "inputSchema", `Assoc ["type", `String "object"]]]

let run ?(current = fun () -> true) ?(on_list = fun _ -> 200)
    ?(tools = fun _ -> catalog) ~ask results =
  let calls = ref [] and lists = ref 0 and results = ref results in
  let send ~deadline:_ ~url:_ ~headers:_ ~body =
    let req = Yojson.Safe.from_string body in
    let id, params = member "id" req, member "params" req in
    let method_ = member "method" req |> to_string in
    check bool "only the call offers forms" (method_ = "tools/call")
      (Mcp_transport_protocol.request_supports_form_elicitation (Some params));
    let status, result = match method_ with
      | "server/discover" -> 200,
        `Assoc ["resultType", `String "complete"; "supportedVersions", `List [`String "2026-07-28"];
                "capabilities", `Assoc ["tools", `Assoc []]]
      | "tools/list" ->
        incr lists;
        on_list !lists,
        `Assoc ["resultType", `String "complete"; "tools", `List (tools !lists)]
      | "tools/call" ->
        check string "pinned name" "publish" (member "name" params |> to_string);
        check bool "pinned arguments" true (Yojson.Safe.equal (member "arguments" params) arguments);
        calls := (id, params) :: !calls;
        (match !results with
         | result :: rest -> results := rest; 200, result
         | [] -> fail "the original operation was sent again")
      | _ -> fail "unexpected method" in
    Ok { Masc_http_client.status; headers = ["content-type", "application/json"];
         body = Yojson.Safe.to_string (`Assoc ["jsonrpc", `String "2.0"; "id", id; "result", result]) }
  in
  let post = { Client.send; deadline_s = 60. } in
  let client = Client.connect ~post ~url:"https://example.org" ~access_token:"fixture" () |> Result.get_ok in
  let binding = { Client.input_schema = `Assoc ["type", `String "object"]; read_only = None } in
  let result = Client.call_tool_interactive ~post ~catalog_authority:(Bound (Some binding))
      ~handler:{ Input.current; ask } client ~name:"publish" ~arguments in
  result, List.rev !calls, !lists

let declined = { Mcp.action = Decline; content = None }
let accepted = { Mcp.action = Accept; content = Some [] }

let rounds () =
  let state = "  opaque\n#1 " in
  let deadlines = ref [] in
  let ask ~deadline prompt =
    deadlines := deadline :: !deadlines;
    match prompt with
    | Input.Forms [a; b] ->
      check (list string) "prompt order" ["Go?"; "More?"] [a.message; b.message];
      Ok (Input.Replies [accepted; declined])
    | Forms [_] -> Ok (Replies [{ Mcp.action = Cancel; content = None }])
    | State_only -> Ok Resume
    | Forms _ -> fail "input was dropped"
  in
  let result, calls, lists = run ~ask [
    need ~state ~requests:["z.1", form "Go?"; "a", form "More?"] ();
    need ~requests:["new", form "Last?"] ();
    need ~state:"" ();
    completed] in
  check bool "completed" true (Result.is_ok result);
  check int "each input round refreshes the catalog" 4 lists;
  check int "distinct JSON-RPC ids" 4 (List.sort_uniq compare (List.map fst calls) |> List.length);
  check int "one deadline" 1 (List.sort_uniq compare !deadlines |> List.length);
  let params = List.map snd calls in
  let absent name obj = check bool name false (List.mem_assoc name (to_assoc obj)) in
  absent "requestState" (List.nth params 0);
  absent "inputResponses" (List.nth params 0);
  check string "unchanged state" state (List.nth params 1 |> member "requestState" |> to_string);
  let answers i = List.nth params i |> member "inputResponses" in
  check bool "ordered form answers bind their exact ids" true
    (Yojson.Safe.equal (answers 1) (Yojson.Safe.from_string
       {|{"z.1":{"action":"accept","content":{}},"a":{"action":"decline"}}|}));
  absent "requestState" (List.nth params 2);
  check bool "only current answers" true
    (Yojson.Safe.equal (answers 2) (Yojson.Safe.from_string {|{"new":{"action":"cancel"}}|}));
  check string "empty state survives" "" (List.nth params 3 |> member "requestState" |> to_string);
  absent "inputResponses" (List.nth params 3)

let unsupported () =
  let ask ~deadline:_ _ = fail "a partial or ambiguous request reached the operator" in
  List.iter (fun requests ->
    let result, calls, lists = run ~ask [need ~requests ~state:"opaque" ()] in
    check bool "rejected" true (result = Error (Client.Interrupted Unsupported));
    check int "never resumed" 1 (List.length calls);
    check int "no list refresh" 1 lists)
    [[]; ["one", form "A"; "one", form "B"];
     ["one", form "A"; "other", `Assoc ["method", `String "roots/list"]];
     ["url", `Assoc ["method", `String "elicitation/create"; "params", `Assoc ["mode", `String "url"]]];
     ["mixed", `Assoc ["method", `String "elicitation/create"; "method", `String "sampling/createMessage";
                        "params", member "params" (form "A")]]]

let incomplete () =
  let request = need ~requests:["one", form "First"; "two", form "Second"] () in
  List.iter (fun reply ->
    let result, calls, _ = run ~ask:(fun ~deadline:_ _ -> reply) [request] in
    check bool "remains incomplete" true (match result with Error (Client.Interrupted _) -> true | _ -> false);
    check int "no implicit send" 1 (List.length calls))
    [Error Input.Unanswered; Ok Resume; Ok (Replies [accepted]);
     Ok (Replies [declined; { declined with content = Some [] }])]

let changed_initial_binding () =
  let current = ref true in
  let on_list _ = current := false; 200 in
  let ask ~deadline:_ _ = fail "no prompt on a replaced binding" in
  let result, calls, lists = run ~ask ~on_list ~current:(fun () -> !current) [completed] in
  check bool "proven pre-send" true
    (match result with Error (Client.Initial_failure (Unsendable _)) -> true | _ -> false);
  check int "catalog was read" 1 lists;
  check int "first tool request refused" 0 (List.length calls)

let changed_catalog () =
  let changed = [`Assoc ["name", `String "publish"; "inputSchema",
      `Assoc ["type", `String "object"; "properties", `Assoc ["project", `Assoc ["type", `String "string"]]]]] in
  List.iter (fun (replacement, reason) ->
    let tools n = if n = 1 then catalog else replacement in
    let result, calls, lists = run ~tools ~ask:(fun ~deadline:_ _ -> Ok Input.Resume) [need ~state:"step" ()] in
    check bool "typed refusal after initial send" true (result = Error (Client.Interrupted reason));
    check int "one original tool call" 1 (List.length calls);
    check int "one new catalog" 2 lists)
    [[], Input.Tool_removed; changed, Input.Schema_changed]

let interrupted () =
  let ask ~deadline:_ _ = Ok Input.Resume in
  let request = need ~state:"step" () in
  let result, calls, _ = run ~ask ~on_list:(function 1 -> 200 | _ -> 401) [request] in
  check bool "no initial 401 refresh" true (result = Error (Client.Interrupted Continuation_failed));
  check int "one call" 1 (List.length calls);
  let current = ref true in
  let on_list n = if n = 2 then current := false; 200 in
  let result, calls, _ = run ~ask ~current:(fun () -> !current) ~on_list [request] in
  check bool "replaced while reading catalog" true (result = Error (Client.Interrupted Superseded));
  check int "no credential or input sent on a changed binding" 1 (List.length calls)

let cases = "interactive", [
  test_case "per-round consent, input ids, deadlines and state" `Quick rounds;
  test_case "unsupported or duplicate inputs do not reach the host" `Quick unsupported;
  test_case "partial input cannot send a tool call" `Quick incomplete;
  test_case "connection changed during the first list" `Quick changed_initial_binding;
  test_case "live catalog drift interrupts the operation" `Quick changed_catalog;
  test_case "no replay after authorization changes" `Quick interrupted;
]
