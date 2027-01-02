(* A Keeper's calls and the host's requests over the worker's MCP server, read
   with the host's own decoders. The test answers in place of the models. *)
module Call = Lane_addon_call_context
module Exact = Masc.Lane_addon_exact
module Host = Masc.Lane_addon_host_request
module J = Mcp_protocol.Jsonrpc
module Memory = Mcp_protocol_eio.Memory_transport
module Rpc = Mcp_protocol.Mcp_types
module Types = Masc.Lane_addon_types
module Worker = Madeof_worker
module Server = Worker.Server (Memory)

let check = Alcotest.(check bool)
let count = Alcotest.(check int)
let names = Alcotest.(check (list string))
let unwrap = function Ok value -> value | Error why -> Alcotest.fail why

let get name = function
  | `Assoc fields ->
    (match List.assoc_opt name fields with
     | Some value -> value
     | None -> Alcotest.failf "there is no %s" name)
  | _ -> Alcotest.failf "no object holds %s" name

let has name = function `Assoc fields -> List.mem_assoc name fields | _ -> false
let items = function `List items -> items | _ -> Alcotest.fail "no list"
let str = function `String text -> text | _ -> Alcotest.fail "no text"
let one = function [ item ] -> item | items -> Alcotest.failf "%d in place of one" (List.length items)

let root = match Sys.getenv_opt "DUNE_SOURCEROOT" with
  | Some root -> root
  | None -> Filename.concat (Filename.dirname Sys.executable_name) "../.."

let package () =
  let module Manifest = Masc.Lane_addon_manifest in
  unwrap (Result.map_error Manifest.error_to_string
            (Manifest.load ~path:(Filename.concat root "addons/madeof/lane.toml")))

let with_state act () =
  let state = Unix.realpath (Filename.temp_dir "madeof-" "") in
  let clean () =
    Array.iter (fun name -> Sys.remove (Filename.concat state name)) (Sys.readdir state);
    Unix.rmdir state in
  Fun.protect ~finally:clean (fun () -> act state)

(* One life of the worker. Another one with the same state is a restart. *)
let run state act =
  let options = match Types.with_state_directory ~directory:state (package ()).command with
    | "masc-addon-worker" :: "madeof" :: arguments -> unwrap (Worker.options_of_args arguments)
    | _ -> Alcotest.fail "the manifest starts another worker" in
  Eio_main.run @@ fun _ ->
  let client, server = Memory.create_pair () in
  let (), value = Eio.Fiber.pair
      (fun () -> unwrap (Server.run options ~now:(fun () -> 1_800_000_000.) ~transport:server))
      (fun () -> Fun.protect ~finally:(fun () -> Memory.close client) (fun () -> act client)) in
  value

let call client tool arguments =
  let id = J.Int 1 in
  let params = `Assoc [ "name", `String tool; "arguments", arguments ] in
  unwrap (Memory.write client (J.make_request ~id ~method_:"tools/call" ~params ()));
  match Memory.read client with
  | Some (Ok (J.Response response)) -> unwrap (Rpc.tool_result_of_yojson response.result)
  | _ -> Alcotest.failf "%s has no answer" tool

let of_the_host client tool arguments =
  match call client tool arguments with
  | { is_error = Some false; structured_content = Some output; _ } -> output
  | _ -> Alcotest.failf "%s failed" tool

let observe ?preset client =
  let preset = Option.to_list (Option.map (fun preset -> "preset", preset) preset) in
  let arguments = `Assoc [ "binding", `Assoc (("sources", `List []) :: preset); "sources", `List [] ] in
  unwrap (Masc.Lane_addon_packet.decode (of_the_host client "lane_observe" arguments))

let waiting client =
  let rec from after =
    let page = of_the_host client Types.host_requests_tool (Host.listing_arguments ~after) in
    match unwrap (Host.page_of_json ~after page) with
    | [] -> []
    | requests ->
      let requests = List.map (function
          | Host.Exact_output request -> request
          | _ -> Alcotest.fail "the worker asks for something else than an exact output") requests in
      requests @ from (Some (List.nth requests (List.length requests - 1)).Exact.request_id) in
  from None

let told (request : Exact.request) = match request.messages with
  | [ Exact.User { text; images = [] } ] -> Yojson.Safe.from_string text
  | _ -> Alcotest.fail "a question is one text"

let settle client (request : Exact.request) result =
  let arguments = Host.result_arguments ~request_id:request.request_id ~result in
  check "the answer is taken" true
    (unwrap (Host.accepted_of_json (of_the_host client Types.host_result_tool arguments)))

(* The host checks an answer against the schema of its output before the worker sees it. *)
let schema_of name =
  (List.find (fun (output : Types.exact_output) -> String.equal output.name name) (package ()).exact_outputs).schema

let answer client (request : Exact.request) output =
  let output = unwrap (Masc.Lane_addon_action.validate_value ~schema:(schema_of request.output) ~name:"answer" output) in
  settle client request
    (`Assoc [ "status", `String "answered"; "output", output; "slot", `String ("model-" ^ request.output) ])

let of_keeper ?(files = []) ?(keeper = "story") client tool arguments =
  let sent = Call.to_json_with_admission ~admission:None ~files:(Call.files_to_send files) ~model:None ~tool
      ~arguments:(`Assoc arguments) ~principal:(Call.Keeper keeper) in
  let result = call client Call.tool_name sent in
  match result.content with
  | [ Rpc.TextContent { text; _ } ] -> result.is_error = Some true, text
  | _ -> Alcotest.fail "a Keeper reads one text"

let given ?files ?keeper client tool arguments =
  match of_keeper ?files ?keeper client tool arguments with
  | false, text -> Yojson.Safe.from_string text
  | true, why -> Alcotest.failf "%s was refused: %s" tool why

let refused ?files client tool arguments =
  check (tool ^ " is refused") true (fst (of_keeper ?files client tool arguments))

let sheet = "# 사실\n\n| 번호 | 사실 |\n| --- | --- |\n| F1 | 달팽이관은 감겨 있다. |\n| **F2** | 안에 액체가 있다. |\n"
let page = [ "question", `String "소리는 어떻게 신경에 닿는가"; "facts", `String sheet ]
let gather client page = str (get "ideas" (given client "madeof_ideas" page))
let read client name = given client "madeof_ideas_read" [ "ideas", `String name ]

let idea ?(facts = [ "F1" ]) name =
  `Assoc (("facts", `List (List.map (fun id -> `String id) facts))
          :: List.map (fun key -> key, `String (name ^ "의 " ^ key))
            [ "insight"; "opening"; "act"; "change"; "hardest"; "phone"; "only_here"; "risk" ]
          @ [ "name", `String name ])

let different words = List.length (List.sort_uniq String.compare words)
let way_of request = str (get "name" (get "way" (told request)))

let outputs requests = List.map (fun (request : Exact.request) -> request.output) requests
let asked output requests = one (List.filter (fun (request : Exact.request) -> String.equal request.output output) requests)

let answer_ideas client =
  let requests = waiting client in
  List.iter (fun (output, name) -> answer client (asked output requests) (idea name))
    [ "idea_1", "펴 보기"; "idea_2", "따라가기"; "idea_3", "짐작하기" ]

(* Ranks as asked, whatever the ideas are called where they are read. *)
let rank client (request : Exact.request) order =
  let read = List.map (fun idea -> str (get "name" idea), get "idea" idea) (items (get "ideas" (told request))) in
  let note name = `Assoc [ "idea", List.assoc name read; "strong", `String (name ^ "의 장점"); "weak", `String (name ^ "의 약점") ] in
  answer client request (`Assoc [ "order", `List (List.map (fun name -> List.assoc name read) order);
                                  "notes", `List (List.map note order) ]);
  List.map fst read

let kept view = List.map (fun idea -> str (get "name" idea)) (items (get "kept" view))
let state view = str (get "state" view)
let ready (output : Types.output) = List.length output.rows

let three_ideas_are_ranked_twice state_folder =
  run state_folder @@ fun client ->
  count "nothing is ready" 0 (ready (observe client));
  let name = gather client page in
  names "three are asked for" [ "idea_1"; "idea_2"; "idea_3" ] (outputs (waiting client));
  let angles = List.map (fun request -> str (get "angle" (told request))) (waiting client) in
  count "each from another side" 3 (different angles);
  count "each drawn in another way" 3 (different (List.map way_of (waiting client)));
  check "a question that nobody can answer comes back" true
    (List.for_all (fun (request : Exact.request) -> request.unconfigured = Exact.Refuse_when_unconfigured) (waiting client));
  Alcotest.(check string) "it goes on" "gathering" (state (read client name));
  answer_ideas client;
  names "then both rankings" [ "pick"; "pick" ] (outputs (waiting client));
  count "a page is ready only when it is ranked" 0 (ready (observe client));
  (match waiting client with
   | [ first; second ] ->
     check "the judge is not told who answered" false
       (List.exists (fun idea -> has "answered_by" idea) (items (get "ideas" (told first))));
     let one_way = rank client first [ "따라가기"; "펴 보기"; "짐작하기" ] in
     let other_way = rank client second [ "펴 보기"; "따라가기"; "짐작하기" ] in
     names "the second reads them backwards" (List.rev one_way) other_way
   | _ -> Alcotest.fail "two rankings were asked for");
  let view = read client name in
  Alcotest.(check string) "it is ready" "ready" (state view);
  names "the first ranking decides between equals" [ "따라가기"; "펴 보기" ] (kept view);
  count "what both said of it" 2 (List.length (items (get "strong" (List.hd (items (get "kept" view))))));
  names "the third is left out" [ "짐작하기" ]
    (List.map (fun idea -> str (get "name" idea)) (items (get "left_out" view)));
  names "nothing waits" [] (outputs (waiting client));
  let output = observe client in
  let row = one output.rows in
  Alcotest.(check string) "the row names the page" name row.subject_id;
  Alcotest.(check (option string)) "and who asked" (Some "story") row.actor

let an_unusable_answer_is_asked_once_more state_folder =
  run state_folder @@ fun client ->
  ignore (observe client);
  let name = gather client page in
  let before = asked "idea_2" (waiting client) in
  answer client before (idea ~facts:[ "F9" ] "틀린 번호");
  let again = asked "idea_2" (waiting client) in
  check "under another id" false (String.equal before.request_id again.request_id);
  check "and with the reason" true (has "last_answer_was_not_usable" (told again));
  check "the first time there was none" false (has "last_answer_was_not_usable" (told before));
  answer client again (idea ~facts:[ "F8" ] "또 틀린 번호");
  names "not a third time" [ "idea_1"; "idea_3" ] (outputs (waiting client));
  answer client (asked "idea_1" (waiting client)) (idea "펴 보기");
  answer client (asked "idea_3" (waiting client)) (idea ~facts:[ "F2" ] "짐작하기");
  names "two ideas are not ranked" [] (outputs (waiting client));
  let view = read client name in
  names "both are kept" [ "펴 보기"; "짐작하기" ] (kept view);
  check "in no order" true (get "ranked" view = `Bool false);
  count "what went wrong is told" 2 (List.length (items (get "unusable_answers" view)));
  let row_before = (one (observe client).rows).id in
  Alcotest.(check string) "the same call is the same page" name (gather client page);
  names "only what is missing is asked for" [ "idea_2" ] (outputs (waiting client));
  let anew = asked "idea_2" (waiting client) in
  check "as a question of its own" false (List.mem anew.request_id [ before.request_id; again.request_id ]);
  check "that starts afresh" false (has "last_answer_was_not_usable" (told anew));
  answer client anew (idea "따라가기");
  List.iter (fun request -> ignore (rank client request [ "따라가기"; "펴 보기"; "짐작하기" ])) (waiting client);
  let view = read client name in
  names "now they are ranked" [ "따라가기"; "펴 보기" ] (kept view);
  check "and it says so" true (get "ranked" view = `Bool true);
  check "whoever waits is told again" false (String.equal row_before (one (observe client).rows).id);
  ignore (gather client page);
  names "a page that was ranked stays as it is" [] (outputs (waiting client))

let a_page_goes_on_when_nobody_can_answer state_folder =
  run state_folder @@ fun client ->
  ignore (observe client);
  let name = gather client page in
  List.iter (fun request -> settle client request (`Assoc [ "status", `String "not_allowed" ])) (waiting client);
  names "nobody is asked again" [] (outputs (waiting client));
  let view = read client name in
  Alcotest.(check string) "it is over" "ready" (state view);
  names "without ideas" [] (kept view);
  count "and whoever waits is told" 1 (ready (observe client));
  (* The operator connects somebody, and the Keeper calls again. *)
  Alcotest.(check string) "the same call is the same page" name (gather client page);
  names "all three are asked for again" [ "idea_1"; "idea_2"; "idea_3" ] (outputs (waiting client));
  count "until then nothing is ready" 0 (ready (observe client));
  answer_ideas client;
  List.iter (fun request -> ignore (rank client request [ "짐작하기"; "펴 보기"; "따라가기" ])) (waiting client);
  names "and now there are ideas" [ "짐작하기"; "펴 보기" ] (kept (read client name))

let a_restart_loses_nothing state_folder =
  let name, requests = run state_folder (fun client ->
      ignore (observe client);
      let name = gather client page in
      name, waiting client) in
  run state_folder @@ fun client ->
  check "the questions are word for word the same before anything is observed" true (requests = waiting client);
  let first = asked "idea_1" requests in
  answer client first (idea "펴 보기");
  answer client first (idea "펴 보기");
  names "an answer that comes twice counts once" [ "idea_2"; "idea_3" ] (outputs (waiting client));
  let stranger = Host.result_arguments ~request_id:"unknown" ~result:(`Assoc [ "status", `String "not_allowed" ]) in
  check "an answer to no question is not taken" false
    (unwrap (Host.accepted_of_json (of_the_host client Types.host_result_tool stranger)));
  ignore (observe client);
  Alcotest.(check string) "the same call is the same page" name (gather client page);
  names "and asks nobody again" [ "idea_2"; "idea_3" ] (outputs (waiting client))

let no_part_of_a_table_disappears state_folder =
  run state_folder @@ fun client ->
  ignore (observe client);
  let header = "| 번호 | 사실 |\n| --- | --- |\n" in
  let first = header ^ "| F1 | 하나 |\n" and later = "| F3 | 셋 |\n| F4 | 넷 |\n" in
  let refuse text line detail =
    let args = [ "question", `String "어느 사실인가"; "facts", `String text ] in
    let rejected, why = of_keeper client "madeof_ideas" args in
    check "the page is refused before asking a model" true rejected;
    let points_to part = check why true (String_util.contains_substring why part) in
    points_to (Printf.sprintf "line %d" line);
    points_to detail in
  refuse ("표입니다.\n" ^ first ^ later) 2 "blank line";
  refuse (first ^ "\n둘째 표:\n" ^ header ^ later) 6 "blank line";
  refuse (first ^ "| F2 | 둘\n" ^ later) 4 "both ends";
  refuse (first ^ "| F2 | 둘 | (추정)\n" ^ later) 4 "both ends";
  refuse (first ^ "| [F2](https://example.invalid) | 둘 |\n" ^ later) 4 "plain fact number";
  refuse (first ^ "| F2[^1] | 둘 |\n" ^ later ^ "\n[^1]: 각주\n") 4 "plain fact number";
  refuse (first ^ "| **F1** | 둘 |\n" ^ later) 4 "F1";
  refuse (first ^ "| F2 |   |\n" ^ later) 4 "content";
  names "no partial gathering was created" [] (outputs (waiting client))

let facts_are_numbered_by_data_rows state_folder =
  let header = "| 번호 | 사실 |\n| --- | --- |\n" in
  let example = "```markdown\n" ^ header ^ "| F9 | 예시 |\n```\n" in
  let with_facts text = ("facts", `String text) :: List.remove_assoc "facts" page in
  let name = run state_folder (fun client ->
      ignore (observe client);
      List.iter (fun text -> refused client "madeof_ideas" (with_facts text))
        [ example; header; header ^ "| F1 |   |\n"; header ^ "| F1 |　|\n";
          sheet ^ "\n" ^ header ^ "| F2 | 다른 사실 |\n" ];
      let file = [ "example", { Call.mime_type = "text/markdown"; bytes = example } ] in
      refused client "madeof_ideas" ~files:file (("facts_file", `String "example") :: List.remove_assoc "facts" page);
      names "no questions about examples, empty rows or ambiguous numbers" [] (outputs (waiting client));
      let text = example ^ "\n" ^ sheet ^ "| `A|B` | 첫 번째 관찰 |\n\n" ^ header ^ "| F 3 | 다른 관찰 |\n" in
      let text = String.concat "\r\n" (String.split_on_char '\n' text) in
      let name = gather client (with_facts text) in
      List.iter (fun (part, id) ->
          let before = asked part (waiting client) in
          answer client before (idea ~facts:[ id ] "근거가 없는 시안");
          let again = asked part (waiting client) in
          check "ask again about the unsupported citation" false (String.equal before.request_id again.request_id);
          check "give the reason" true (has "last_answer_was_not_usable" (told again)))
        [ "idea_1", "F9"; "idea_2", "F*1"; "idea_3", "F3" ];
      name) in
  run state_folder @@ fun client ->
  let reply part facts title = answer client (asked part (waiting client)) (idea ~facts title) in
  reply "idea_1" [ "F2"; "A|B" ] "첫 시안";
  reply "idea_2" [ "**F2**"; "F 3" ] "둘째 시안";
  reply "idea_3" [ "번호" ] "제목을 인용한 시안";
  count "the completed page is ready after observation" 1 (ready (observe client));
  names "only data rows support a retained idea" [ "첫 시안"; "둘째 시안" ] (kept (read client name));
  names "the header is not a third fact" [] (outputs (waiting client))

let a_sheet_can_be_a_file state_folder =
  run state_folder @@ fun client ->
  refused client "madeof_ideas" page;  (* The settings come with the first observation. *)
  ignore (observe client);
  let question = List.remove_assoc "facts" page in
  let by_file = ("facts_file", `String "kept-1") :: question in
  let file bytes = [ "kept-1", { Call.mime_type = "text/markdown"; bytes } ] in
  ignore (given client "madeof_ideas" by_file ~files:(file sheet));
  Alcotest.(check string) "the questions carry what is in it" sheet
    (str (get "facts" (told (asked "idea_1" (waiting client)))));
  refused client "madeof_ideas" by_file;
  refused client "madeof_ideas" by_file ~files:(file "표가 없는 글");
  refused client "madeof_ideas" question;
  refused client "madeof_ideas" (("facts_file", `String "kept-1") :: page) ~files:(file sheet);
  refused client "madeof_ideas" (("kind", `String "없는 종류") :: page);
  count "nothing was asked for those" 3 (List.length (waiting client))

let way ?kinds name =
  `Assoc ([ "name", `String name; "shows", `String "보여 주는 것"; "scenes", `List [ `String "장면" ]; "trap", `String "함정" ]
          @ Option.to_list (Option.map (fun kinds -> "kinds", `List (List.map (fun kind -> `String kind) kinds)) kinds))

let preset ways =
  `Assoc [
      "think", `String "내 지시"; "judge", `String "내 심사";
      "angles", `List [ `String "하나"; `String "둘"; `String "셋" ]; "standard", `List [ `String "기준" ];
      "kinds", `List [ `Assoc [ "name", `String "origin"; "begin", `String "처음"; "turn", `String "고비"; "trap", `String "함정" ] ];
      "ways", `List ways ]

let an_installation_brings_its_preset state_folder =
  let preset = preset [ way "평면"; way "입체"; way "소리" ] in
  let schema = Option.get (package ()).binding_schema in
  let lets_through fields = Masc.Lane_addon_binding_schema.validate ~schema (`Assoc (("sources", `List []) :: fields)) in
  unwrap (lets_through []);
  unwrap (lets_through [ "preset", preset ]);
  check "a part of a preset is refused" true
    (Result.is_error (lets_through [ "preset", `Assoc [ "think", `String "내 지시" ] ]));
  run state_folder @@ fun client ->
  let in_use () = str (get "preset" (given client "madeof_ideas_read" [])) in
  ignore (observe client);
  Alcotest.(check string) "without one the example is in use, and it says so" "example" (in_use ());
  ignore (observe client ~preset);
  Alcotest.(check string) "its own takes the place of that" "installation" (in_use ());
  let listed = given client "madeof_ideas_read" [] in
  names "its kinds are listed" [ "origin" ] (List.map str (items (get "kinds" listed)));
  ignore (gather client (("kind", `String "origin") :: page));
  let second = asked "idea_2" (waiting client) in
  Alcotest.(check (option string)) "its instructions" (Some "내 지시") second.system;
  Alcotest.(check string) "its angle" "둘" (str (get "angle" (told second)));
  Alcotest.(check string) "where such a page begins" "처음" (str (get "begin" (get "staging" (told second))));
  (* The page that was begun ends under the preset that it began with. *)
  ignore (observe client);
  answer_ideas client;
  List.iter (fun (request : Exact.request) ->
      Alcotest.(check (option string)) "its judge" (Some "내 심사") request.system) (waiting client)

let the_ways_that_suit_a_question_go_first state_folder =
  let named = [ "origin" ] in
  let preset = preset [ way "평면"; way ~kinds:named "입체"; way "소리"; way ~kinds:named "시간" ] in
  let elsewhere = `Assoc [ "name", `String "other"; "begin", `String "처음"; "turn", `String "고비"; "trap", `String "함정" ] in
  let with_other_kind = function
    | `Assoc fields -> `Assoc (List.map (function
        | "kinds", `List kinds -> "kinds", `List (elsewhere :: kinds)
        | field -> field) fields)
    | _ -> Alcotest.fail "a preset is an object" in
  run state_folder @@ fun client ->
  ignore (observe client ~preset:(with_other_kind preset));
  let other = ("kind", `String "other") :: page in
  ignore (gather client other);
  let asked_first = waiting client in
  let dealt = List.sort String.compare (List.map way_of asked_first) in
  count "one way for each idea" 3 (different dealt);
  check "both that suit every question are there" true (List.for_all (fun way -> List.mem way dealt) [ "평면"; "소리" ]);
  let before = asked "idea_1" asked_first in
  answer client before (idea ~facts:[ "F9" ] "틀린 번호");
  Alcotest.(check string) "asked once more, an idea keeps its way" (way_of before)
    (way_of (asked "idea_1" (waiting client)));
  let by_idea = List.map (fun (request : Exact.request) -> request.output, way_of request) (waiting client) in
  answer_ideas client;
  let way_of_idea read = str (get "name" read), str (get "way" read) in
  let expected = List.sort compare [ "펴 보기", List.assoc "idea_1" by_idea; "따라가기", List.assoc "idea_2" by_idea;
                                     "짐작하기", List.assoc "idea_3" by_idea ] in
  let pairs = Alcotest.(check (list (pair string string))) in
  List.iter (fun request ->
      pairs "the judge reads each with its way" expected
        (List.sort compare (List.map way_of_idea (items (get "ideas" (told request))))))
    (waiting client);
  List.iter (fun request -> ignore (rank client request [ "따라가기"; "펴 보기"; "짐작하기" ])) (waiting client);
  let view = read client (gather client other) in
  pairs "and so does whoever draws the page" expected
    (List.sort compare (List.map way_of_idea (items (get "kept" view) @ items (get "left_out" view))))

let a_way_suits_kinds_that_there_are state_folder =
  run state_folder @@ fun client ->
  let observed ways =
    (call client "lane_observe" (`Assoc [ "binding", `Assoc [ "sources", `List []; "preset", preset ways ]; "sources", `List [] ]))
      .is_error = Some false in
  check "one of a known kind is taken" true (observed [ way "평면"; way ~kinds:[ "origin" ] "입체"; way "소리" ]);
  check "one of no known kind is refused" false (observed [ way "평면"; way ~kinds:[ "orgin" ] "입체"; way "소리" ]);
  check "two of one name are refused" false (observed [ way "평면"; way "평면"; way "소리" ])

let only_keepers_are_served state_folder =
  run state_folder @@ fun client ->
  ignore (observe client);
  let sent = Call.to_json ~tool:"madeof_ideas" ~arguments:(`Assoc page) ~principal:Call.Operator in
  check "nobody else gathers ideas" true ((call client Call.tool_name sent).is_error = Some true);
  names "and nothing is asked" [] (outputs (waiting client))

let () =
  let case name act = Alcotest.test_case name `Quick (with_state act) in
  Alcotest.run "madeof" [
    "ideas", [
      case "three ideas are ranked twice and two are kept" three_ideas_are_ranked_twice;
      case "an unusable answer is asked once more" an_unusable_answer_is_asked_once_more;
      case "a page goes on when nobody can answer" a_page_goes_on_when_nobody_can_answer;
      case "a restart loses nothing" a_restart_loses_nothing ];
    "what it is given", [
      case "a malformed row never truncates a fact sheet" no_part_of_a_table_disappears;
      case "only data rows number the facts" facts_are_numbered_by_data_rows;
      case "a sheet can be a file" a_sheet_can_be_a_file;
      case "an installation brings its preset" an_installation_brings_its_preset;
      case "the ways that suit a question go first" the_ways_that_suit_a_question_go_first;
      case "a way suits kinds that there are" a_way_suits_kinds_that_there_are;
      case "only Keepers are served" only_keepers_are_served ] ]
