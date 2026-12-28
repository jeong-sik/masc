open Theme_studio_harness

let kept_private secret value =
  check "private input stayed out of the observation" false
    (Addon_records.Json.contains (Yojson.Safe.to_string value) ~sub:secret)

let repeated n text = String.concat "" (List.init n (fun _ -> text))

let binding_and_prompt state =
  run state @@ fun client ->
  let tools = items (get "tools" (rpc client "tools/list" (`Assoc []))) in
  let advertised = one (List.filter (fun tool -> get "name" tool = `String "lane_act") tools) in
  let form = get "action" (get "properties" (get "inputSchema" advertised)) in
  let kind = get "const" (get "kind" (get "properties" form)) in
  let key = "scheduled-001" in
  let brief = repeated 400 "🌿" in
  let action = ["kind", kind; "brief", `String brief] in
  refused client key action;
  equal "empty at startup" (`List []) (`List (requests client));
  check_status (observe client) ~state:"idle" ~pending:0 ~total:0 ~reason:`Null;
  equal "no request on observation" (`List []) (`List (requests client));
  let grant = `List [`Assoc ["source_id", `String "board"]] in
  List.iter (fun invalid ->
      error client "lane_observe" (observation invalid);
      refused client key action;
      ignore (observe client))
    [ []; ["records", `List []]; ["sources", `List []];
      ["sources", grant; "records", `List []]; ["records", grant; "sources", `List []];
      ("records", `List []) :: binding; ("scope", `String "public") :: binding ];
  error client "lane_observe" (observation ~inputs:[`Assoc []] binding);
  refused client key action;
  ignore (observe client);
  refused ~owner:"another" client key action;
  List.iter (refused client key)
    [ design ""; design " \u{00a0}\u{3000}"; design (brief ^ "x");
      ["kind", `String "delete"]; ["kind", kind]; ("brief", `String "override") :: action;
      ("schema", `Assoc []) :: action; ("model", `String "other") :: action ];
  equal "invalid inputs produced no work" (`List []) (`List (requests client));
  let answer = compose client key action in
  equal "accepted the advertised form" (`String "confirmed") (get "status" answer);
  check_status (get "output" answer) ~state:"pending" ~pending:1 ~total:0 ~reason:`Null;
  kept_private brief answer;
  let request = one (requests client) in
  equal "exact" (`String "exact_output") (get "kind" request);
  equal "only the installed palette output" (`String "palette") (get "output" request);
  equal "refuse an unconfigured lane" (`String "refuse") (get "unconfigured" request);
  equal "act names the pending request" (get "request_id" (get "result" answer)) (get "request_id" request);
  let message = one (items (get "messages" request)) in
  equal "one user message" (`String "user") (get "role" message);
  let payload = Yojson.Safe.from_string (str (get "text" message)) in
  let variation = get "variation" payload in
  equal "the complete design brief and a variation"
    (`Assoc ["brief", `String brief; "variation", variation]) payload;
  check "numeric variation" true (match variation with `Int _ -> true | _ -> false);
  error client "lane_observe" (observation ["sources", `List []]);
  equal "invalid replacement hides saved requests" (`List []) (`List (requests client));
  deliver ~accepted:false client (get "request_id" request) (answered (palette "blocked"));
  error client "lane_observe" (observation ~owner:"different" binding);
  ignore (observe client);
  equal "the original grant sees the same request" request (one (requests client))

let replay state =
  let brief = "매일 새벽 같은 요청" and key = "occurrence-a" in
  let pending = run state (fun client ->
      ignore (observe client);
      let id = submit client key brief in
      equal "same action ID" id (submit client key brief);
      refused client key (design "다른 분위기");
      one (requests client)) in
  let id = get "request_id" pending in
  let colours = palette ~name:"빛 · L’été" "lagoon" in
  let settled = set "usage" (`Assoc ["input_tokens", `Int 100; "output_tokens", `Int 40]) (answered colours) in
  let published = run state (fun client ->
      let owner = "reopened" in
      ignore (observe ~owner client);
      equal "the pending request survived a restart" pending (one (requests client));
      deliver ~accepted:false client (`String "unknown") settled;
      deliver client id settled;
      equal "no work remains" (`List []) (`List (requests client));
      let view = observe ~owner client in
      kept_private brief view;
      check_status view ~state:"published" ~pending:0 ~total:1 ~reason:`Null;
      equal "unmodified output" colours (one (palettes view));
      one (rows "themes/palettes" view)) in
  run state @@ fun client ->
  ignore (observe client);
  equal "settled action replays without calling the model" id (submit client key brief);
  refused client key (design "different");
  deliver client id (Yojson.Safe.sort settled);
  deliver ~accepted:false client id (answered (palette "other"));
  equal "no extra generation" (`List []) (`List (requests client));
  equal "same stable row" published (one (rows "themes/palettes" (observe client)))

let acceptance state =
  let borderline = `Assoc [
      "id", `String "near"; "name", `String (repeated 60 "🍁"); "base", `String "dark";
      "background", `String "#000000"; "panel", `String "#000000";
      "text", `String "#959595"; "accent", `String "#757575"; "action", `String "#757575" ] in
  let light = `Assoc [
      "id", `String "day"; "name", `String "새벽"; "base", `String "quiet";
      "background", `String "#dcf2ec"; "panel", `String "#f3fbf5";
      "text", `String "#143f49"; "accent", `String "#116464"; "action", `String "#903e50" ] in
  let private_reason = "fixture-private-provider-diagnostic" in
  let rejected = run state (fun client ->
      ignore (observe client);
      deliver client (submit client "dark" "밝은 글씨") (answered borderline);
      deliver client (submit client "light" "밝은 바탕") (answered light);
      let check_catalog view =
        equal "accepted only the legible palettes" (`List [light; borderline]) (`List (palettes view)) in
      check_catalog (observe client);
      let reject key reason result =
        let id = submit client key "새 팔레트" in
        deliver client id result;
        let view = observe client in
        kept_private private_reason view;
        check_status view ~state:"rejected" ~pending:0 ~total:2 ~reason:(`String reason);
        check_catalog view;
        equal "a rejection is terminal" (`List []) (`List (requests client));
        id in
      let candidate = set "id" (`String "new") borderline in
      let malformed = [
        "text", "#949494"; "accent", "#747474"; "action", "#747474";
        "panel", "#333333"; "background", "#333333"; "base", "light"; "base", "system";
        "background", "#a0_123"; "panel", "#fff"; "action", "url(x)";
        "id", "-wrong"; "id", "Mixed"; "id", String.make 41 'a';
        "name", "\u{00a0}"; "name", "\u{3000}숲"; "name", "Forest\u{00a0}";
        "name", "a\u{200d}b"; "name", "a\nb"; "name", repeated 61 "🍁";
        "name", "<script>"; "name", "https://example.org"; "name", "body{color:red}";
        "css", "body{}" ] in
      List.iteri (fun n (field, value) ->
          ignore (reject (string_of_int n) "invalid_palette"
                    (answered (set field (`String value) candidate)))) malformed;
      let duplicate = match candidate with
        | `Assoc fields -> `Assoc (("id", `String "new") :: fields)
        | _ -> Alcotest.fail "missing candidate" in
      ignore (reject "repeated" "invalid_palette" (answered duplicate));
      ignore (reject "extra" "invalid_result" (set "other" `Null (answered candidate)));
      ignore (reject "missing" "invalid_result" (`Assoc ["status", `String "answered"]));
      ignore (reject "unrecognized" "invalid_result" (`Assoc ["status", `String "new_status"]));
      ignore (reject "malformed" "invalid_result" `Null);
      ignore (reject "provider" "invalid_palette"
                (`Assoc ["status", `String "invalid_output"; "detail", `String private_reason]));
      reject "unconfigured" "host_refused"
        (`Assoc ["status", `String "not_allowed"; "reason", `String private_reason])) in
  run state @@ fun client ->
  check_status (observe client) ~state:"rejected" ~pending:0 ~total:2 ~reason:(`String "host_refused");
  deliver ~accepted:false client rejected (answered (palette "late"));
  equal "rejected action replay" rejected (submit client "unconfigured" "새 팔레트");
  equal "never retry rejected output" (`List []) (`List (requests client))

let duplicate_and_order state =
  run state @@ fun client ->
  ignore (observe client);
  let submit_one key = submit client key "반복하는 요청" in
  let first = submit_one "first" in
  let second = submit_one "second" in
  let third = submit_one "third" in
  let payload item = get "text" (one (items (get "messages" item))) in
  let variations = List.map payload (requests client) in
  check "the same brief gets distinct variations" true
    (List.length (List.sort_uniq Stdlib.compare variations) = 3);
  let early = palette "early" in
  let late = palette ~base:"dark" "late" in
  deliver client second (answered early);
  check_status (observe client) ~state:"published" ~pending:2 ~total:1 ~reason:`Null;
  deliver client third (answered (palette ~name:"다른 이름" ~action:"#FFC98A" "duplicate"));
  check_status (observe client) ~state:"rejected" ~pending:1 ~total:1 ~reason:(`String "duplicate_palette");
  deliver client first (answered late);
  deliver client (submit_one "reuse") (answered (palette ~action:"#ffffff" "early"));
  let view = observe client in
  check_status view ~state:"rejected" ~pending:0 ~total:2 ~reason:(`String "duplicate_id");
  equal "settlement order, even with identical names and clocks" (`List [late; early]) (`List (palettes view))

let pages state =
  let count = 140 in
  let indices = List.init count Fun.id in
  let key i = Printf.sprintf "shade-%03d" i in
  let colour i = palette ~action:(Printf.sprintf "#fff%03x" i) (key i) in
  let page, cursor = run state (fun client ->
      ignore (observe client);
      let brief = repeated 400 "🌿" in
      let pending = List.map (fun i -> submit client (key i) brief) indices in
      let rec listed after seen =
        match requests ?after client with
        | [] -> List.rev seen
        | batch ->
            let seen = List.fold_left (fun previous item ->
                let current = str (get "request_id" item) in
                (match previous with
                 | [] -> ()
                 | last :: _ -> check "request cursor advances" true (String.compare last current < 0));
                current :: previous) seen batch in
            (match seen with
             | latest :: _ -> listed (Some (`String latest)) seen
             | [] -> Alcotest.fail "a nonempty page had no cursor") in
      Alcotest.(check (list string)) "every request across bounded listings"
        (List.map str pending |> List.sort String.compare) (listed None []);
      List.iter2 (fun id i -> deliver client id (answered (colour i))) pending indices;
      let view = observe client in
      check_status view ~state:"published" ~pending:0 ~total:count ~reason:`Null;
      let cursor = get "next_before" (status view) in
      check "the observation has older palettes" true (cursor <> `Null);
      palettes view, cursor) in
  run state @@ fun client ->
  ignore (observe client);
  deliver client (submit client "new" "new") (answered (colour count));
  let rec collect previous = function
    | `Null -> []
    | cursor ->
        check "palette cursor advances" false (List.mem cursor previous);
        let result = older client cursor in
        equal "read-only page" (`String "palette_page") (get "kind" result);
        items (get "palettes" result) @ collect (cursor :: previous) (get "next_before" result) in
  let remembered = page @ collect [] cursor in
  equal "no palette lost, repeated or inserted between pages"
    (`List (List.rev_map colour indices)) (`List remembered);
  equal "unknown cursor" (`String "palette_unavailable")
    (get "kind" (older client (`String "absent")));
  equal "reads did not start any work" (`List []) (`List (requests client))

let failed_write state =
  let request = run state (fun client ->
      ignore (observe client);
      submit client "fixture" "끝까지 남는 요청") in
  let fixture sql =
    let db = Sqlite3.db_open ~mode:`NO_CREATE (Filename.concat state "theme-studio.sqlite3") in
    Fun.protect ~finally:(fun () -> ignore (Sqlite3.db_close db : bool)) (fun () ->
        check "installed storage fault" true (Sqlite3.exec db sql = Sqlite3.Rc.OK)) in
  fixture "CREATE TRIGGER fail_delivery BEFORE UPDATE ON requests BEGIN SELECT RAISE(ABORT, 'fixture'); END";
  let output = answered (palette "recovered") in
  run state (fun client ->
      ignore (observe client);
      error client "lane_host_result" (delivery request output);
      check_status (observe client) ~state:"pending" ~pending:1 ~total:0 ~reason:`Null);
  fixture "DROP TRIGGER fail_delivery";
  run state @@ fun client ->
  ignore (observe client);
  equal "failed publication left its original request" request (get "request_id" (one (requests client)));
  deliver client request output;
  check_status (observe client) ~state:"published" ~pending:0 ~total:1 ~reason:`Null

let () =
  let case label f = Alcotest.test_case label `Quick (with_state f) in
  Alcotest.run "theme_studio_worker" [
    "host", [
      case "only an operator binding and a well-formed action can create work" binding_and_prompt;
      case "request and result replay survive restart" replay;
      case "invalid palettes and failed generations are terminal" acceptance;
      case "out-of-order replies preserve unique IDs and colours" duplicate_and_order;
      case "older palettes and pending requests are reachable across pages" pages;
      case "a failed settlement is recovered on restart" failed_write;
    ]
  ]
