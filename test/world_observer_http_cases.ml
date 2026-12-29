open Alcotest
module Json = Yojson.Safe.Util

let field name item = Json.(member name item |> to_string)
let entries key item = Json.(member key item |> to_list)
let ids key item = List.map Json.to_int (entries key item)
let numbers key item = List.map (fun row -> Json.(member "n" row |> to_int)) (entries key item)
let refs ns = "sources", `List (List.map (fun n -> `Int n) ns)
let reply fields = 200, Exact_output_fixture.openai_response (`Assoc fields)
let select ns = reply [ refs ns ]
let narrate text ns = reply [ "text", `String text; refs ns ]
let review verdict = reply [ "verdict", `String verdict ]
let supported = review "supported"
let too_large = 413, {|{"error":{"message":"fixture refusal","type":"invalid_request_error"}}|}

let row ?next ?(text = "기록") kind state title =
  let link = match next with None -> [] | Some n -> [ "next", `Int n ] in
  `Assoc
    ([ "kind", `String kind; "state", `String state; "title", `String title; "text", `String text ] @ link)
;;

let scene ?(mode = "observe") ?(question = `Null) ?(focus = `Null) ?compare_to ?(incomplete = []) rows =
  let comparison = match compare_to with None -> [] | Some n -> [ "compare_to", `Int n ] in
  Yojson.Safe.to_string
    (`Assoc
       ([ "mode", `String mode; "theme", `String "사관"; "question", question; "focus", focus
        ; "evidence", `List rows; "incomplete", `List (List.map (fun k -> `String k) incomplete)
        ] @ comparison))
;;

let sent call =
  check bool "the observer never gets tools" true (List.mem (Json.member "tools" call) [ `Null; `List [] ]);
  let user = List.find (fun row -> Json.member "role" row = `String "user") (entries "messages" call) in
  let words =
    match Json.member "content" user with
    | `String text -> text
    | `List parts -> String.concat "" (List.map (field "text") parts)
    | _ -> fail "no observation"
  in
  check bool "no secret crossed the provider boundary" false
    (String_util.contains_substring words "synthetic-private");
  Yojson.Safe.from_string words
;;

let run ~serve ~configure ~ask =
  let calls = ref [] and remaining = ref [] in
  let endpoint =
    serve (fun _ body ->
      calls := Yojson.Safe.from_string body :: !calls;
      match !remaining with
      | response :: rest -> remaining := rest; response
      | [] -> reply [])
  in
  configure endpoint;
  let request status body responses =
    calls := [];
    remaining := responses;
    let actual, answer = ask body in
    check int (Yojson.Safe.to_string answer) status actual;
    let requests = List.rev !calls in
    check int "only required calls reached the provider" (List.length responses) (List.length requests);
    if status <> 200 then check bool "a refused draft stays private" true (Json.member "text" answer = `Null);
    answer, List.map sent requests
  in
  let memory n = row "memory" "updated" (Printf.sprintf "r%d" n) in
  let board = row "board" "public" "광장" in
  let compare first second = scene ~focus:(`Int 1) ~compare_to:second [ first; memory 8 ] in
  let pinned = scene ~focus:(`Int 2) [ board; memory 8 ] in
  List.iter
    (fun body -> ignore (request 400 body []))
    [ "{}"; scene []; scene ~focus:(`Int 3) [ board ]; scene [ row "private" "sent" "letter" ]
    ; scene [ row "board" "direct" "letter" ]; scene [ row "board" "unlisted" "letter" ]
    ; scene [ row "goal" "free-form" "status" ]; scene [ row "task" "executing" "wrong kind" ]
    ; scene ~mode:"imagine" [ board ]; compare board 2; compare (memory 7) 1; compare (memory 7) 3
    ; scene ~question:(`String (String.make 2049 'q')) [ board ]
    ; scene [ row ~next:2 "turn" "waiting" "dawn"; memory 8 ]
    ; scene [ row ~next:2 "task" "done" "work" ]
    ];
  let limit = Env_config_runtime.Transport.max_body_bytes_env in
  Masc_test_deps.with_process_env limit None (fun () ->
    Masc_test_deps.with_saved_value limit (string_of_int (String.length pinned - 1)) (fun () ->
      ignore (request 413 pinned [])));
  let long =
    Yojson.Safe.to_string
      (`Assoc [ "password", `String ("synthetic-private" ^ String.make 800 'x'); "topic", `String "open-topic" ])
  in
  let imagine =
    scene ~mode:"imagine" ~question:(`String "바뀐다면?") ~focus:(`Int 2)
      [ row ~text:long "board" "public" long; memory 8 ]
  in
  let answer, sent = request 200 imagine [ narrate "두 번째 장면" [ 2; 1 ]; supported ] in
  check string "the answering model" "openrouter.z-ai-glm-5.3-flash" (field "runtime_id" answer);
  check string "the reviewing model" "openrouter.z-ai-glm-5.3-flash" (field "reviewer_runtime_id" answer);
  check (list string) "no selection vote on a pinned question" [] (Json.filter_string (entries "selector_runtime_ids" answer));
  check (list int) "citation order" [ 2; 1 ] (ids "sources" answer);
  (match sent with
   | [ draft; judge ] ->
     check string "imagine arrived at review" "imagine" (field "mode" judge);
     check (list int) "direct reading" [ 1; 2 ] (numbers "evidence" draft);
     let post = List.hd (entries "evidence" draft) in
     List.iter (fun name ->
       check bool "mask before fitting" true (String_util.contains_substring (field name post) "open-topic"))
       [ "title"; "text" ];
     check (list int) "review follows citations" [ 2; 1 ] (numbers "evidence" judge)
   | _ -> fail "expected a direct reading and a review");
  List.iter
    (fun ns ->
      let invalid = narrate "invented" ns in
      ignore (request 503 pinned [ invalid; invalid ]))
    [ [ 1 ]; [ 2; 3 ]; [ 2; 2 ]; [] ];
  let compared, _ =
    request 200 (compare (memory 7) 2) [ narrate "one side" [ 1 ]; narrate "both" [ 1; 2 ]; supported ]
  in
  check (list int) "comparison needs both endpoints" [ 1; 2 ] (ids "sources" compared);
  check string "one-sided draft advanced to the next model" "openrouter.deepseek-deepseek-v4-flash"
    (field "runtime_id" compared);
  (* A full question with the relevant path well past the first screen. The
     unchosen details take the scene beyond 64 KiB and never leave the host. *)
  let quiet = List.init 100 (fun i ->
    row ~text:(String.make 700 'p') "goal" "completed" (Printf.sprintf "goal-%d" i)) in
  let whole =
    scene ~question:(`String "바다 팀은 무슨 일을 해?") ~incomplete:[ "board" ]
      (quiet @ [ row ~next:102 "turn" "tool" "tide"; row ~next:103 "task" "in_progress" "등불"
               ; row "goal" "executing" "야간 운항" ])
  in
  let answer, sent =
    request 200 whole [ select [ 101 ]; narrate "항구" [ 103; 101 ]; supported ]
  in
  check (list int) "follow both real links" [ 101; 102; 103 ] (ids "selected" answer);
  check (list int) "preserve original numbers" [ 103; 101 ] (ids "sources" answer);
  (match sent with
   | [ choose; draft; judge ] ->
     let catalog = entries "catalog" choose in
     check int "every visible heading reached selection" 103 (List.length catalog);
     check bool "the catalog has no excerpts" true (List.for_all (fun r -> Json.member "text" r = `Null) catalog);
     check (list int) "only selected records and their links reach narration" [ 101; 102; 103 ] (numbers "evidence" draft);
     check (list int) "the reviewer sees only actually cited records" [ 103; 101 ] (numbers "evidence" judge);
     check string "review sees what the model wrote" "항구" (field "draft" judge);
     check string "state is independent of commentary" "executing" (field "state" (List.hd (entries "evidence" judge)));
     List.iter (fun input ->
       check (list string) "source gaps" [ "board" ] (Json.filter_string (entries "incomplete" input));
       let goals = List.filter (fun r -> field "kind" r = "goal") (entries "counts" input) in
       let count state = List.find (fun r -> field "state" r = state) goals |> Json.member "count" |> Json.to_int in
       check int "completed in the whole read" 100 (count "completed");
       check int "executing in the whole read" 1 (count "executing"))
       sent
   | _ -> fail "expected selection, narration and review");
  ignore (request 409 whole [ select [] ]);
  ignore (request 503 whole [ select [ 104 ]; select [ 1; 1 ] ]);
  let outside = narrate "not selected" [ 1 ] in
  ignore (request 503 whole [ select [ 103 ]; outside; outside ]);
  let wrong = narrate "야간 운항이 완료됐습니다." [ 103 ] in
  List.iter (fun verdict ->
    let _, calls = request 409 whole [ select [ 103 ]; wrong; review verdict ] in
    check (list string) "do not shop for another verdict" [ "select"; "narrate"; "review" ] (List.map (field "stage") calls))
    [ "unsupported"; "insufficient" ];
  ignore (request 503 whole [ select [ 103 ]; wrong; review "unknown"; review "unknown" ]);
  let pages = scene [ board; memory 3; memory 4; memory 5 ] in
  let answer, sent =
    request 200 pages
      [ too_large; too_large; select []; select [ 4 ]; narrate "r5" [ 4 ]; supported ]
  in
  check (list int) "a page cannot renumber the last record" [ 4 ] (ids "sources" answer);
  (match sent with
   | _ :: _ :: left :: right :: _ ->
     check (list int) "first portion" [ 1; 2 ] (numbers "catalog" left);
     check (list int) "rest of the catalog" [ 3; 4 ] (numbers "catalog" right)
   | _ -> fail "the refused input was not split");
  ignore (request 503 pages [ too_large; too_large; select [ 3 ]; select [ 3 ] ]);
  (* A valid selection on the left must never become a partial answer if
     the other page fails, even when it names positions from the left. *)
  ignore (request 503 pages [ too_large; too_large; select [ 2 ]; select [ 1 ]; select [ 1 ] ]);
  ignore (request 413 (scene [ board ]) [ too_large; too_large ]);
  ignore (request 413 pages [ select [ 1 ]; too_large; too_large ])
;;
