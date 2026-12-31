open Theme_studio_harness

let kept_private secret value =
  check "private input stayed out of the observation" false
    (Addon_records.Json.contains (Yojson.Safe.to_string value) ~sub:secret)

let repeated n text = String.concat "" (List.init n (fun _ -> text))

let binding_and_prompt state =
  let package = package () in
  check "declared paged request listing" true (package.host_request_listing = Types.Pages);
  let binding_schema = match package.binding_schema with
    | Some schema -> schema
    | None -> Alcotest.fail "the package needs an operator-only binding" in
  let validate fields = Masc.Lane_addon_binding_schema.validate ~schema:binding_schema (`Assoc fields) in
  unwrap (validate binding);
  let name = match package.action_tool with
    | Some name -> name
    | None -> Alcotest.fail "the package needs an action tool" in
  run state @@ fun client ->
  let module Protocol = Masc.Lane_addon_worker_protocol in
  let advertised = tool_schema client name in
  let select installed =
    match Protocol.contract_of_package installed with
    | Error _ -> Alcotest.fail "invalid installation"
    | Ok contract -> unwrap (Protocol.select_action_schema contract advertised) in
  check "output disabled blocks composition" true (select {package with exact_outputs=[]} = None);
  let other = { (one package.exact_outputs) with name = "other" } in
  check "a different output cannot enable composition" true (select {package with exact_outputs=[other]} = None);
  let schema = match select package with
    | None -> Alcotest.fail "the installed output must accept actions"
    | Some schema -> schema in
  unwrap (Action.validate_schema schema);
  let form = get "action" (get "properties" schema) in
  let kind = get "const" (get "kind" (get "properties" form)) in
  let key = "scheduled-001" in
  let send action = Action.validate_input ~schema ~name (arguments key action) in
  let brief = repeated 400 "🌿" in
  let action = ["kind", kind; "brief", `String brief] in
  refused client key action;
  no_requests "empty at startup" client;
  check_status (observe client) ~state:"idle" ~pending:0 ~total:0 ~reason:`Null;
  no_requests "no request on observation" client;
  let grant = `List [`Assoc ["source_id", `String "board"]] in
  List.iter (fun invalid ->
      check "the manifest rejects this binding" true (Result.is_error (validate invalid));
      error client "lane_observe" (observation invalid);
      refused client key action;
      ignore (observe client))
    [ []; ["records", `List []]; ["sources", `List []];
      ["sources", `List [`Assoc []]; "records", `List []];
      ["records", `List [`Assoc []]; "sources", `List []];
      ["sources", grant; "records", `List []]; ["records", grant; "sources", `List []];
      ("records", `List []) :: binding; ("scope", `String "public") :: binding ];
  error client "lane_observe" (observation ~inputs:[`Assoc []] binding);
  refused client key action;
  ignore (observe client);
  refused ~owner:"another" client key action;
  refused client key (design " \u{00a0}\u{3000}");
  List.iter (fun invalid ->
      check "the host refuses invalid action fields" true (Result.is_error (send invalid));
      refused client key invalid)
    [ design ""; design (brief ^ "x"); ["kind", `String "delete"; "brief", `String brief];
      ["kind", kind]; ("brief", `String "override") :: action;
      ("schema", `Assoc []) :: action; ("model", `String "other") :: action ];
  no_requests "invalid inputs produced no work" client;
  let answer = ok client name (unwrap (send action)) in
  let store = Masc.Lane_addon_store.create ~root:state in
  let receipt = unwrap (Action.decode_result ~store answer) in
  check "accepted the advertised form" true (receipt.status = Action.Package_confirmed);
  let output = match receipt.output with
    | Some output -> output
    | None -> Alcotest.fail "the host received a confirmation without an observation" in
  check_status output ~state:"pending" ~pending:1 ~total:0 ~reason:`Null;
  kept_private brief answer;
  let request = one (requests client) in
  Alcotest.(check string) "only the installed palette output" "palette" request.output;
  check "refuse an unconfigured lane" true (request.unconfigured = Exact.Refuse_when_unconfigured);
  equal "act names the pending request" (get "request_id" receipt.result) (`String request.request_id);
  let payload = Yojson.Safe.from_string (message_text request) in
  let variation = get "variation" payload in
  equal "the complete design brief and a variation"
    (`Assoc ["brief", `String brief; "variation", variation]) payload;
  check "numeric variation" true (match variation with `Int _ -> true | _ -> false);
  error client "lane_observe" (observation ["sources", `List []]);
  no_requests "invalid replacement hides saved requests" client;
  deliver ~accepted:false client request.request_id (answered (palette "blocked"));
  error client "lane_observe" (observation ~owner:"different" binding);
  ignore (observe client);
  check "the original grant sees the same request" true (request = one (requests client))

let replay state =
  let brief = "매일 새벽 같은 요청" and key = "occurrence-a" in
  let pending = run state (fun client ->
      ignore (observe client);
      let id = submit client key brief in
      Alcotest.(check string) "same action ID" id (submit client key brief);
      refused client key (design "다른 분위기");
      one (requests client)) in
  let id = pending.request_id in
  let colours = palette ~name:"빛 · L’été" "lagoon" in
  let package = package () in
  let output = one package.exact_outputs in
  check "only the package can define the palette schema" true
    (output.request_schema = Types.Package_schema_only && pending.schema = None);
  let validate = Exact.validate_answer ~output pending in
  List.iter (fun candidate ->
      check "the host refuses out-of-schema answers" true (Result.is_error (validate candidate)))
    [set "css" (`String "body{}") colours; set "base" (`String "unknown") colours];
  let usage = Some { Exact.input_tokens = 100; output_tokens = 40 } in
  let settled = Exact.final_to_json (Exact.Call_final
      (Exact.Answered {output = unwrap (validate colours); answered_by = Exact.Patch_walk {patch_id = "studio"; walk_id = "painter"}; usage})) in
  run state (fun client ->
      (* A rejected first observation also ends the recovery window. *)
      error client "lane_observe" (observation ["sources", `List []]);
      no_requests "a rejected first binding blocks replay" client;
      deliver ~accepted:false client id settled);
  let published = run state (fun client ->
      let owner = "reopened" in
      (* The initial host walk can finish before the first lane_observe. *)
      refused client "new" (design "새 요청");
      check "the pending request survived a restart" true (pending = one (requests client));
      deliver ~accepted:false client "unknown" settled;
      deliver client id settled;
      no_requests "no work remains" client;
      let view = observe ~owner client in
      kept_private brief (Types.output_to_json view);
      let declared = match package.outputs with
        | ["themes", Types.Selected_lanes lanes] -> lanes
        | _ -> Alcotest.fail "the package needs a named selection of theme lanes" in
      let observed = List.map (fun (row : Types.row) -> row.lane_id) view.rows in
      Alcotest.(check (list string)) "the worker emits both declared lanes"
        (List.sort String.compare declared) (List.sort String.compare observed);
      check_status view ~state:"published" ~pending:0 ~total:1 ~reason:`Null;
      equal "unmodified output" colours (one (palettes view));
      let row = one (rows "themes/palettes" view) in
      equal "the title matches the display name" (get "name" colours) (`String row.title);
      equal "the subject matches the palette" (get "id" colours) (`String row.subject_id);
      row) in
  run state @@ fun client ->
  let unavailable = page_reader client (`String "lagoon") in
  equal "no gallery before the binding" (`String "palette_unavailable") (get "kind" unavailable);
  no_requests "published results do not call the model on restart" client;
  ignore (observe client);
  Alcotest.(check string) "settled action replays without calling the model" id (submit client key brief);
  refused client key (design "different");
  deliver client id (Yojson.Safe.sort settled);
  deliver ~accepted:false client id (answered (palette "other"));
  no_requests "no extra generation" client;
  let replayed = one (rows "themes/palettes" (observe client)) in
  equal "same stable row" (Types.row_to_json published) (Types.row_to_json replayed)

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
        kept_private private_reason (Types.output_to_json view);
        check_status view ~state:"rejected" ~pending:0 ~total:2 ~reason:(`String reason);
        check_catalog view;
        no_requests "a rejection is terminal" client;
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
      ignore (reject "two answerers" "invalid_result"
                (set "patch_walk" (`Assoc ["patch_id", `String "studio"; "walk_id", `String "painter"])
                   (answered candidate)));
      ignore (reject "unrecognized" "invalid_result" (`Assoc ["status", `String "new_status"]));
      ignore (reject "malformed" "invalid_result" `Null);
      ignore (reject "provider" "invalid_palette"
                (Exact.final_to_json (Exact.Call_final (Exact.Invalid_output {detail = private_reason}))));
      reject "unconfigured" "host_refused"
        (Exact.final_to_json (Exact.Not_allowed {reason = private_reason}))) in
  run state @@ fun client ->
  check_status (observe client) ~state:"rejected" ~pending:0 ~total:2 ~reason:(`String "host_refused");
  deliver ~accepted:false client rejected (answered (palette "late"));
  Alcotest.(check string) "rejected action replay" rejected (submit client "unconfigured" "새 팔레트");
  no_requests "never retry rejected output" client

let duplicate_and_order state =
  run state @@ fun client ->
  ignore (observe client);
  let submit_one key = submit client key "반복하는 요청" in
  let first = submit_one "first" in
  let second = submit_one "second" in
  let third = submit_one "third" in
  let variations = List.map message_text (requests client) in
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
            let seen = List.fold_left (fun seen (item : Exact.request) ->
                item.request_id :: seen) seen batch in
            (match seen with
             | latest :: _ -> listed (Some latest) seen
             | [] -> Alcotest.fail "a nonempty page had no cursor") in
      Alcotest.(check (list string)) "every request across bounded listings"
        (List.sort String.compare pending) (listed None []);
      List.iter2 (fun id i -> deliver client id (answered (colour i))) pending indices;
      let view = observe client in
      check_status view ~state:"published" ~pending:0 ~total:count ~reason:`Null;
      let cursor = get "next_before" (status view) in
      check "the observation has older palettes" true (cursor <> `Null);
      palettes view, cursor) in
  run state @@ fun client ->
  ignore (observe client);
  deliver client (submit client "new" "new") (answered (colour count));
  let older = page_reader client in
  let rec collect previous = function
    | `Null -> []
    | cursor ->
        check "palette cursor advances" false (List.mem cursor previous);
        let result = older cursor in
        equal "read-only page" (`String "palette_page") (get "kind" result);
        items (get "palettes" result) @ collect (cursor :: previous) (get "next_before" result) in
  let remembered = page @ collect [] cursor in
  equal "no palette lost, repeated or inserted between pages"
    (`List (List.rev_map colour indices)) (`List remembered);
  equal "unknown cursor" (`String "palette_unavailable")
    (get "kind" (older (`String "absent")));
  no_requests "reads did not start any work" client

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
      error client Types.host_result_tool (delivery request output);
      check_status (observe client) ~state:"pending" ~pending:1 ~total:0 ~reason:`Null);
  fixture "DROP TRIGGER fail_delivery";
  run state @@ fun client ->
  Alcotest.(check string) "failed publication left its original request" request (one (requests client)).request_id;
  ignore (observe client);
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
