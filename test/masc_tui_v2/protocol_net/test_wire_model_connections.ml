(* Connecting an account: what the server says can be connected, what is sent
   to connect it, and what comes back, from the first question it is asked to
   the models it lists. *)

open Masc_tui_protocol
open Wire_models
open Wire_models_write

let json = Yojson.Safe.from_string

let service ?(name = {|"glm-coding"|}) ?(command = "null") by =
  Printf.sprintf
    {|{ "service": %s, "label": "GLM Coding Plan", "billing": "SUBSCRIPTION", "by": "%s",
        "command": %s, "installed": null, "misdirectedAccounts": [],
        "page": "https://example.test/keys",
        "connected": 1, "takesAnother": true,
        "suggested": { "model": "glm-5.4", "effort": "high" }, "offers": [] }|}
    name by command

let found ?(kept_login = "null") ?(variable = "null") source =
  Printf.sprintf
    {|{ "service": "glm-coding", "label": "GLM Coding Plan", "source": "%s",
        "keptLogin": %s, "variable": %s, "login": null, "sameLoginAs": ["glm-home"] }|}
    source kept_login variable

let read ~found ~services =
  Wire_model_connections.decode
    (json
       (Printf.sprintf {|{"data":{"modelConnections":{"found":[%s],"services":[%s]}}}|}
          (String.concat "," found)
          (String.concat "," services)))

let test_what_can_be_connected () =
  let read =
    read
      ~found:
        [
          found "OWN_LOGIN";
          found "OWN_LOGIN" ~variable:{|"ANTHROPIC_API_KEY"|};
          found "KEPT_LOGIN" ~kept_login:{|"glm-coding-2"|};
          found "ENVIRONMENT" ~variable:{|"ZAI_API_KEY"|};
          found "LOCAL_SERVER";
        ]
      ~services:
        [
          service "LOGIN";
          service "TERMINAL" ~command:{|"muse login"|};
          service "KEY";
          service "OPEN";
          service "ADDRESS" ~name:"null";
        ]
  in
  match read with
  | Error message -> Alcotest.fail message
  | Ok { found; connectable } ->
      Alcotest.(check bool) "each source brings what connecting it needs" true
        (List.map (fun (f : Wire_model_connections.found) -> f.source) found
         = [
             Own_login { variable = None };
             Own_login { variable = Some "ANTHROPIC_API_KEY" };
             Kept_login "glm-coding-2";
             Environment "ZAI_API_KEY";
             Local_server;
           ]);
      let way : Wire_model_connections.connectable -> _ = function
        | Service { way; name; _ } -> Some (name, way)
        | Own_server { connected } -> if connected = 1 then None else Alcotest.fail "count"
      in
      Alcotest.(check bool) "each way in is told apart, and a server of one's own has no name"
        true
        (List.map way connectable
         = [
             Some ("glm-coding", Login);
             Some ("glm-coding", Terminal "muse login");
             Some ("glm-coding", Key);
             Some ("glm-coding", Open);
             None;
           ])

let refuses what read field =
  match read with
  | Ok _ -> Alcotest.fail (what ^ " was read")
  | Error message ->
      Alcotest.(check bool)
        (Printf.sprintf "%s names %s (%s)" what field message)
        true
        (Astring.String.is_infix ~affix:field message)

let test_what_is_missing_names_its_field () =
  refuses "a way in nobody knows"
    (read ~found:[] ~services:[ service "KEY"; service "FAX" ])
    "services[1].by";
  refuses "a login in a terminal without its command"
    (read ~found:[] ~services:[ service "TERMINAL" ])
    "services[0].command";
  refuses "a service without a name"
    (read ~found:[] ~services:[ service "KEY" ~name:"null" ])
    "services[0].service";
  refuses "a kept login without its id"
    (read ~found:[ found "KEPT_LOGIN" ] ~services:[])
    "found[0].keptLogin";
  refuses "a variable without its name"
    (read ~found:[ found "ENVIRONMENT" ] ~services:[])
    "found[0].variable"

let is_sent says ?call ?(along = []) target expected =
  let changes = Connect { account = { target; call }; along } in
  let submission = prepare ~expected_revision:"r1" changes in
  let sent = body submission in
  let expected =
    ("connection_id", `String (Option.get submission.connection_id))
    :: Yojson.Safe.Util.to_assoc (json expected)
  in
  Alcotest.(check bool) says true (Yojson.Safe.equal (Yojson.Safe.sort sent) (Yojson.Safe.sort (`Assoc expected)));
  Alcotest.(check bool) "reading the same request preserves its id" true
    (Yojson.Safe.equal sent (body submission));
  Alcotest.(check bool) "a second attempt has another id" true
    (submission.connection_id <> (prepare ~expected_revision:"r1" changes).connection_id)

let test_an_account_is_sent () =
  let by way_in = Of_service { service = "glm-coding"; way_in } in
  let sent with_ =
    Printf.sprintf {|{"expected_revision":"r1","service":"glm-coding","with":%s}|} with_
  in
  is_sent "the login of the person who runs the server" (by Own_login)
    (sent {|{"own_login":true}|});
  is_sent "a login that was kept" (by (Kept_login "glm-coding-2"))
    (sent {|{"kept_login":"glm-coding-2"}|});
  is_sent "a login that just ended" (by (Finished_login "l1")) (sent {|{"login":"l1"}|});
  is_sent "a variable" (by (Variable "ZAI_API_KEY")) (sent {|{"variable":"ZAI_API_KEY"}|});
  is_sent "a key" (by (Pasted_key "k")) (sent {|{"key":"k"}|});
  is_sent "a server that asks for nothing" (by Nothing_asked) (sent "{}");
  is_sent "a server of one's own has a name and no service, and always says its key"
    (At_address { address = "http://127.0.0.1:9000/v1"; key = None; label = "Attic" })
    {|{"expected_revision":"r1","label":"Attic",
       "with":{"address":"http://127.0.0.1:9000/v1","key":null}}|};
  is_sent "the first step that calls it goes along"
    ~call:{ order = "main"; model = "glm-5.4"; effort = Some Effort_high }
    (by (Variable "ZAI_API_KEY"))
    {|{"expected_revision":"r1","service":"glm-coding","with":{"variable":"ZAI_API_KEY"},
       "call":{"order":"main","model":"glm-5.4","effort":"high"}}|};
  is_sent "or what is changed once it is there"
    ~along:[ Setting (Set_default { order = "main" }) ]
    (by (Variable "ZAI_API_KEY"))
    {|{"expected_revision":"r1",
       "accounts":[{"service":"glm-coding","with":{"variable":"ZAI_API_KEY"}}],
       "changes":[{"change":"set_default","order":"main"}]}|}

let test_an_account_was_connected () =
  let connect along =
    let target = Of_service { service = "glm-coding"; way_in = Own_login } in
    Connect { account = { target; call = None }; along }
  in
  let saved = {|{"ok":true,"revision":"r2","undo":[],"keys_left":[],"warnings":[]}|} in
  let account =
    {|"account":"glm-coding","orders":["main"],"jobs":["verifier_exact"],
      "seats":["reads_images"]|}
  in
  let alone =
    Printf.sprintf {|{"ok":true,"revision":"r2","undo":[],"keys_left":[],"warnings":[],%s}|} account
  in
  let with_changes accounts =
    Printf.sprintf {|{"ok":true,"revision":"r2","undo":null,"keys_left":[],"warnings":[],"accounts":[%s]}|}
      (String.concat "," accounts)
  in
  let submit changes = prepare ~expected_revision:"r1" changes in
  let receipt submission text =
    let request = body submission in
    let echo key = (key, Yojson.Safe.Util.member key request) in
    let fields = Yojson.Safe.Util.to_assoc (json text) in
    match submission.connection_id with
    | Some _ -> echo "connection_id" :: echo "expected_revision" :: fields
    | None -> fields
  in
  let decode = Wire_models_answer.decode_saved ~status:200 in
  let read changes text =
    let submission = submit changes in
    decode submission (`Assoc (receipt submission text))
  in
  let says_who (answer : (Wire_models_answer.answer, string) result) =
    match answer with
    | Ok (Saved { connected = Some { account; places }; _ }) ->
        account = "glm-coding"
        && places
           = {
               orders = [ "main" ];
               jobs = [ "verifier_exact" ];
               seats = [ Reads_images ];
             }
    | Ok (Saved { connected = None; _ } | Refused _ | Revision_conflict) | Error _ -> false
  in
  let along = [ Setting (Set_default { order = "main" }) ] in
  let entry = Printf.sprintf {|{%s,"models":null}|} account in
  let submission = submit (connect []) in
  let fields = receipt submission alone in
  let change key value = `Assoc ((key, value) :: List.remove_assoc key fields) in
  let rejected body = Result.is_error (decode submission body) in
  Alcotest.(check bool) "a receipt for the same selection on an earlier attempt" true
    (Result.is_error (decode (submit (connect [])) (`Assoc fields)));
  Alcotest.(check bool) "missing, contradictory and mixed receipts" true
    (List.for_all rejected
       [ json alone; change "ok" (`Bool false); change "error" (`String "failed");
         change "expected_revision" (`String "r0"); change "revision" (`String "r1");
         change "revision" (`String " "); change "account" (`String "");
         change "accounts" (`List [ json entry ]); change "connection_id" `Null;
         `Assoc (List.remove_assoc "ok" fields) ]);
  Alcotest.(check bool) "a refusal cannot confirm an ordinary edit either" true
    (Result.is_error (decode (submit (Edit [])) (json {|{"ok":false,"revision":"r2","undo":null,"keys_left":[],"warnings":[]}|})));
  Alcotest.(check bool) "it says what calls the account from now on" true
    (says_who (read (connect []) alone));
  Alcotest.(check bool) "in a list when more was changed" true
    (says_who (read (connect along) (with_changes [ entry ])));
  Alcotest.(check bool) "which has the account that was asked for, and no other" true
    (Result.is_error (read (connect along) (with_changes [ entry; entry ])));
  Alcotest.(check bool) "an answer that names no account is not one" true
    (Result.is_error (read (connect []) saved));
  Alcotest.(check bool) "and a change of the settings connects nothing" true
    (match read (Edit []) saved with
     | Ok (Saved { connected; _ }) -> connected = None
     | Ok (Refused _ | Revision_conflict) | Error _ -> false)

let test_an_account_was_not_connected () =
  let text =
    {|{"ok":false,"error":"refused","code":"model_settings_refused","refusals":[
       {"code":"already_connected","account":"glm-home"},
       {"code":"login_not_finished"},
       {"code":"not_on_this_computer","missing":"ZAI_API_KEY"},
       {"code":"not_a_key"},
       {"code":"key_refused"},
       {"code":"not_a_model_server","detail":"it answered with a web page"}]}|}
  in
  Alcotest.(check bool) "each says why" true
    (Wire_models_answer.decode_declined ~status:400 (json text)
     = Ok
         (Refused
            [
              Already_connected { account = "glm-home" };
              Login_not_finished;
              Not_on_this_computer { missing = "ZAI_API_KEY" };
              Not_a_key;
              Key_refused;
              Not_a_model_server { detail = "it answered with a web page" };
            ]))

let model_check () =
  let spec : Wire_models.spec =
    {
      service = "glm-coding";
      model = "glm-5.4";
      effort = None;
      thinking = None;
      accounts = Some [ "glm-home" ];
      request = [];
    }
  in
  Wire_model_check.make ~revision:(String.make 64 'a') [ spec; spec; spec ]

let check_event (request : Wire_model_check.request) text =
  `Assoc
    (("check_id", `String request.check_id)
     :: ("source_revision", `String request.revision)
     :: Yojson.Safe.Util.to_assoc (json text))

let test_an_answer_came_or_did_not () =
  let request = model_check () in
  let read text = Wire_model_check.decode request ~event:"step" (check_event request text) in
  Alcotest.(check bool) "it came" true
    (read {|{"step":0,"account":"glm-home","answered":true,"usable":true,"model":null,"seconds":1.8}|}
     = Ok
         {
           step = 0;
           outcome = Answered { account = "glm-home"; model = None; seconds = 1.8 };
         });
  let silent code : (Wire_model_check.event, string) result =
    read
      (Printf.sprintf
         {|{"step":2,"account":"glm-home","answered":false,"code":"%s",
            "message":"why","detail":null,"usable":%b}|}
         code (code = "rate_limited"))
  in
  let is why : (Wire_model_check.event, string) result =
    Ok
      {
        step = 2;
        outcome = Silent { account = "glm-home"; why; message = "why"; detail = None };
      }
  in
  Alcotest.(check bool) "it did not, and the screen knows what to do" true
    (silent "client_not_authenticated" = is Signed_out && silent "rate_limited" = is Used_up);
  Alcotest.(check bool) "or only the server's own sentence says why" true
    (silent "answer_not_valid" = is Unnamed);
  Alcotest.(check bool) "a step nobody can be asked says what a save would" true
    (read
       {|{"step":1,"account":null,"answered":false,"usable":false,
          "refusals":[{"code":"effort_not_taken","takes":["low"]}]}|}
     = Ok
         {
           step = 1;
           outcome =
             Cannot_be_asked
               [
                 Effort_not_taken
                   { place = { owner = None; step = None }; takes = [ Effort_low ] };
               ];
         })

(* The others of the same request are answered all the same. *)
let test_an_answer_that_cannot_be_read () =
  let request = model_check () in
  let decode = Wire_model_check.decode request ~event:"step" in
  let success = {|{"step":0,"account":"glm-home","answered":true,"usable":true,"model":null,"seconds":1}|} in
  let another = check_event (model_check ()) success in
  let event = check_event request success in
  let replace name value =
    let fields = Yojson.Safe.Util.to_assoc event in
    `Assoc ((name, value) :: List.remove_assoc name fields)
  in
  List.iter
    (fun mismatched -> Alcotest.(check bool) "not this check" true (Result.is_error (decode mismatched)))
    [ another; json success; replace "source_revision" (`String "other"); replace "step" (`Int 3) ];
  List.iter
    (fun bad ->
      match decode bad with
      | Ok { step = 0; outcome = Unread _ } -> ()
      | Ok _ | Error _ -> Alcotest.fail "a contradiction was trusted or lost its place")
    [
      replace "usable" (`Bool false);
      replace "account" (`String "glm-team");
      replace "code" (`String "failure");
      replace "model" (`String " ");
      replace "seconds" (`Float (-1.));
      replace "seconds" (`Float Float.infinity);
      `Assoc (("answered", `Bool true) :: Yojson.Safe.Util.to_assoc event);
    ];
  match
    decode
      (check_event request {|{"step":1,"account":"glm-home","answered":true,"usable":true,"model":null}|})
  with
  | Ok { step = 1; outcome = Unread problem } ->
      Alcotest.(check bool) "it says what is wrong with it" true
        (Astring.String.is_infix ~affix:"seconds" problem)
  | Ok _ | Error _ -> Alcotest.fail "it is told of its own step"

let test_a_login_is_begun () =
  let sent into = Wire_model_login.start_body { into; rows = 24; columns = 80 } in
  Alcotest.(check bool) "for a new account of a service" true
    (sent (New_account "codex")
     = json {|{"service":"codex","terminal_size":{"rows":24,"columns":80}}|});
  Alcotest.(check bool) "or for an account that is connected" true
    (sent (Account { account = "codex-2"; scope_id = Some "s1"; revision = "r1" })
     = json
         {|{"integration_id":"codex-2","expected_revision":"r1","expected_scope_id":"s1",
            "terminal_size":{"rows":24,"columns":80}}|})

let test_a_login_is_removed () =
  Alcotest.(check bool) "by the name it was found under" true
    (Wire_model_kept_login.body ~service:"codex" ~login:"codex-2"
     = json {|{"service":"codex","kept_login":"codex-2"}|});
  let read fields =
    Wire_model_kept_login.decode_removed ~service:"codex" ~login:"codex-2" (`Assoc fields)
  in
  let service = "service", `String "codex" in
  let login = "kept_login", `String "codex-2" in
  let ok = "ok", `Bool true in
  let removed = "removed", `String "account_home" in
  Alcotest.(check bool) "the matching account home" true
    (Result.is_ok (read [ login; service; ok; removed ]));
  Alcotest.(check bool) "no other reply says which folder was deleted" true
    (List.for_all (fun fields -> Result.is_error (read fields))
      [ [ ok ]; [ ok; login; service ]; [ "ok", `Bool false; removed; login; service ];
        [ ok; removed; login; "service", `String "claude-code" ];
        [ ok; removed; service; "kept_login", `String "codex-1" ];
        [ ok; removed; service; login; login ]; [ ok; removed; service; login; "error", `String "failed" ] ])

let host_record status =
  let auth = if String.equal status "complete" then [ "authentication", `String "authenticated" ] else [] in
  `Assoc ([ "login_id", `String "l1"; "integration_id", `String "service";
            "account_ref", `String "host"; "status", `String status;
            "invocation_verified", `Bool false ] @ auth)

let host_start =
  match Wire_setup_login.decode_setup_login_receipt ~scope:Host (host_record "running") with
  | Ok receipt -> receipt
  | Error message -> Alcotest.fail message

let test_a_login_is_followed () =
  let frame started event raw =
    Wire_setup_login.decode_event ~scope:Host ~integration_id:"service" ~started ~event raw
    |> Result.map Wire_model_login.of_event
  in
  let read = frame (Some host_start) in
  let error = `Assoc (("message", `String "why") :: Yojson.Safe.Util.to_assoc (host_record "failed")) in
  Alcotest.(check bool) "from its start to its end" true
    (frame None "started" (host_record "running") = Ok (Begun host_start)
     && read "screen" (json {|{"text":"Sign in"}|}) = Ok (Wrote { is_screen = true; text = "Sign in" })
     && read "device_code" (json {|{"login_id":"l1","code":"AB-12"}|})
        = Ok (Page { address = None; code = Some "AB-12" })
     && read "complete" (host_record "complete") = Ok (Signed_in { login = "l1" })
     && read "error" error = Ok (Not_signed_in "why"));
  Alcotest.(check bool) "events belong to one running login" true
    (Result.is_error (frame None "complete" (host_record "complete"))
     && Result.is_error (read "started" (host_record "running"))
     && Result.is_error (read "resumed" (`Assoc []))
     && Result.is_error (read "device_code" (json {|{"login_id":"other","code":"AB-12"}|}))
     && Result.is_error (read "auth_url" (json {|{"login_id":"l1","url":"file:///tmp/code"}|})));
  let ready data = read "input_ready" (json data) in
  Alcotest.(check bool) "only the delivery frame can release a pending key" true
    (ready "{}" = Ok Input_taken && Result.is_error (ready "null")
     && Result.is_error (ready {|{"login_id":"other"}|}))

let test_a_login_is_looked_up () =
  Alcotest.(check string) "by its name" "/api/v1/setup/host-accounts/login/l1"
    (Wire_model_login.state_path ~login:"l1");
  let decode = Wire_model_login.decode_state ~started:host_start in
  let read status = decode (host_record status) in
  Alcotest.(check bool) "it is still open, somebody signed in, nobody did, or nobody knows" true
    (List.map read [ "running"; "complete"; "failed"; "cancelled"; "interrupted" ]
     = Ok Wire_model_login.Still_runs
       :: Ok Wire_model_login.Somebody_got_in
       :: Ok Wire_model_login.Nobody_got_in
       :: Ok Wire_model_login.Nobody_knows
       :: [ Ok Wire_model_login.Nobody_knows ]);
  let fields = Yojson.Safe.Util.to_assoc (host_record "complete") in
  let replace key = `Assoc ((key, `String "other") :: List.remove_assoc key fields) in
  Alcotest.(check bool) "status for a different or unconfirmed account is unusable" true
    (Result.is_error (read "paused")
     && List.for_all (fun body -> Result.is_error (decode body))
          [ replace "login_id"; replace "integration_id"; replace "account_ref";
            `Assoc (List.remove_assoc "authentication" fields); `Assoc (List.remove_assoc "login_id" fields) ])

let test_an_account_lists_its_models () =
  let request = Wire_model_listing.prepare ~revision:"r1" ~account:"desk" in
  let read ?(status = 200) ?(sent = request) rest =
    Wire_model_listing.decode sent ~status
      (json (Printf.sprintf
         {|{"ok":true,"account":"desk","source_revision":"r1","listing_id":%S,"models":[{"model":"a/b",%s}]}|}
         request.listing_id rest))
  in
  let row = {|"window":null,"takes_tools":null,"takes_images":null,"efforts":null,"thinking_switch":true|} in
  let sent = Wire_model_listing.body request in
  let field key = Yojson.Safe.Util.(member key sent |> to_string) in
  Alcotest.(check (list string)) "one listing on the settings that were read"
    [ "r1"; "desk"; request.listing_id ]
    (List.map field [ "expected_revision"; "account"; "listing_id" ]);
  List.iter
    (fun sent ->
      Alcotest.(check bool) "a different listing cannot answer it" true
        (Result.is_error (read ~sent row)))
    [ { request with source_revision = "r2" }; { request with account = "other" };
      Wire_model_listing.prepare ~revision:"r1" ~account:"desk" ];
  Alcotest.(check bool) "a bare list confirms nothing" true
    (Result.is_error (Wire_model_listing.decode request ~status:200 (json {|{"models":[]}|})));
  Alcotest.(check bool) "a list that was only accepted is not ready" true
    (Result.is_error (read ~status:202
        {|"window":null,"takes_tools":null,"takes_images":null,"efforts":null,"thinking_switch":true|}));
  Alcotest.(check bool) "what its server says" true
    (read
       {|"window":262144,"takes_tools":true,"takes_images":false,"efforts":["low","high"],
         "thinking_switch":false|}
     = Ok
         (Models
            [
              {
                model = "a/b";
                window = Some 262_144;
                takes_tools = Some true;
                takes_images = Some false;
                efforts = Some [ Effort_low; Effort_high ];
                thinking_switch = false;
              };
            ]));
  Alcotest.(check bool) "what it does not say is not made up" true
    (read
       {|"window":null,"takes_tools":null,"takes_images":null,"efforts":null,
         "thinking_switch":true|}
     = Ok
         (Models
            [
              {
                model = "a/b";
                window = None;
                takes_tools = None;
                takes_images = None;
                efforts = None;
                thinking_switch = true;
              };
            ]));
  Alcotest.(check bool) "an effort nobody knows is not passed over" true
    (Result.is_error
       (read
          {|"window":null,"takes_tools":null,"takes_images":null,"efforts":["huge"],
            "thinking_switch":false|}));
  let conflict status =
    Wire_model_listing.decode_declined ~status
      (json {|{"error":"read the settings again","code":"revision_conflict"}|})
  in
  Alcotest.(check bool) "read settings after a conflict" true
    (conflict 409 = Ok Settings_changed && Result.is_error (conflict 400));
  let declined text = Wire_model_listing.decode_declined ~status:400 (json text) in
  Alcotest.(check bool) "why there is no list is read as why a change is not saved" true
    (declined
       {|{"ok":false,"error":"refused","code":"model_settings_refused",
          "refusals":[{"code":"key_refused","message":"refused"}]}|}
     = Ok (Declined [ Key_refused ]));
  Alcotest.(check bool) "another answer is told as it came" true
    (Result.is_error (declined {|{"error":"no such account","code":"invalid_request"}|}))

let () =
  Alcotest.run "wire model connections"
    [
      ( "reading",
        [
          Alcotest.test_case "what can be connected" `Quick test_what_can_be_connected;
          Alcotest.test_case "what is missing" `Quick test_what_is_missing_names_its_field;
        ] );
      ( "connecting",
        [
          Alcotest.test_case "what is sent" `Quick test_an_account_is_sent;
          Alcotest.test_case "it was connected" `Quick test_an_account_was_connected;
          Alcotest.test_case "it was not" `Quick test_an_account_was_not_connected;
        ] );
      ( "signing in",
        [
          Alcotest.test_case "it is begun" `Quick test_a_login_is_begun;
          Alcotest.test_case "it is removed" `Quick test_a_login_is_removed;
          Alcotest.test_case "it is followed" `Quick test_a_login_is_followed;
          Alcotest.test_case "it is looked up" `Quick test_a_login_is_looked_up;
        ] );
      ( "asking",
        [
          Alcotest.test_case "whether an answer comes" `Quick test_an_answer_came_or_did_not;
          Alcotest.test_case "what cannot be read" `Quick test_an_answer_that_cannot_be_read;
          Alcotest.test_case "which models there are" `Quick test_an_account_lists_its_models;
        ] );
    ]
