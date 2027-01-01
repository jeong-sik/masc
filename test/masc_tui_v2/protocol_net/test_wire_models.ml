(* The Models screen reads what the server says about orders and accounts
   without guessing, and writes a step back the way it was read. *)

open Masc_tui_protocol
open Wire_models
open Wire_models_write

let answer =
  {|{"data": {"modelSettings": {
  "revision": "r1", "running": false, "changedRevision": null, "refusal": "main: nobody can be called",
  "contextCap": 400000, "defaultOrder": "main", "spareOrder": null,
  "orders": [{
    "name": "main", "contextLimit": null, "window": 200000,
    "steps": [
      { "service": "claude-code", "model": "claude-sonnet-5-6", "effort": "low",
        "thinking": null, "ownAccounts": ["claude-talk"],
        "request": [{ "key": "compaction-keep-ratio", "valueJson": "0.2" }],
        "window": 200000,
        "calls": [{ "account": "claude-talk", "runtimeId": "claude-talk.sonnet",
                    "enabled": true,
                    "standing": { "state": "DEFERRED", "cause": "WINDOW",
                                  "until": { "at": 1797914400.0, "by": "PROVIDER" } } }],
        "refusal": null },
      { "service": "workshop", "model": "inkling-2-mini", "effort": null,
        "thinking": null, "ownAccounts": null, "request": [], "window": null,
        "calls": [], "refusal": "the catalog does not say how large its window is" }
    ],
    "answersNow": null, "resumesAt": 1797914400.0,
    "takesSpare": true, "goesOnToSpare": true, "spareUnreached": []
  }],
  "services": [{
    "name": "claude-code", "label": "Claude Code", "kind": "CLIENT", "start": "BY_KEEPER",
    "accounts": [{
      "name": "claude-talk", "label": "Talk", "place": null, "enabled": true,
      "billing": "SUBSCRIPTION", "login": null, "loginCommand": "claude auth login",
      "sameLoginAs": [], "scopeId": "d41d8cd9", "standing": null,
      "accountFactNotedAt": null,
      "usage": [{ "window": "MINUTES", "minutes": 180, "label": null, "usedFraction": 0.5,
                  "remaining": null, "currency": null, "resetsAt": null,
                  "observedAt": 1797912600.0 }],
      "maxConcurrent": 4, "listsModels": false
    }],
    "undecided": false,
    "offers": [{ "model": "claude-sonnet-5-6", "window": null, "efforts": null,
                 "unverifiedEfforts": null, "thinkingSwitch": false, "takesTools": true, "takesImages": true, "makesImages": null,
                 "described": false }],
    "unknownModelEfforts": ["low", "high"]
  }],
  "keepers": [{
    "name": "planner", "order": "main", "followsDefault": true,
    "next": null, "nextAfter": [], "resumesAt": 1797914400.0,
    "skipped": [{ "order": "main", "step": 0, "account": "claude-talk",
                  "standing": { "state": "BLOCKED_ACCOUNT", "cause": "CREDENTIAL",
                                "until": null } }],
    "lastAnswered": { "runtimeId": "gone.model-high", "model": null, "effort": null,
                      "at": 1797912600.0 }
  }, {
    "name": "writer", "order": null, "followsDefault": false,
    "next": null, "nextAfter": [], "resumesAt": null, "skipped": [], "lastAnswered": null
  }, {
    "name": "novelist", "order": "main", "followsDefault": false,
    "next": { "order": "main", "step": 0, "account": "claude-talk",
              "runtimeId": "claude-talk.sonnet" },
    "nextAfter": [
      { "order": "main", "step": 1, "account": "workshop", "runtimeId": "workshop.mini" },
      { "order": "spare", "step": 0, "account": "backup", "runtimeId": "backup.mini" }
    ],
    "resumesAt": null, "skipped": [], "lastAnswered": null
  }],
  "jobs": [{
    "name": "verifier_exact", "description": null, "required": true, "enabled": true,
    "maxOutputTokens": null, "followsDefault": true,
    "steps": [
      { "service": "workshop", "model": "inkling-2-mini", "effort": null,
        "thinking": null, "ownAccounts": null, "request": [], "window": 262144,
        "calls": [], "refusal": null }
    ],
    "lacks": null, "answersNow": null, "resumesAt": null
  }, {
    "name": "librarian_memory", "description": null, "required": false, "enabled": true,
    "maxOutputTokens": null, "followsDefault": false, "steps": [],
    "lacks": "OUTPUT_LIMIT", "answersNow": null, "resumesAt": null
  }],
  "media": [{ "seat": "READS_IMAGES", "step": null, "answersNow": null,
              "picked": { "model": "inkling-2-mini", "effort": null, "account": "backup" } },
            { "seat": "MAKES_IMAGES", "step": null, "answersNow": null, "picked": null }],
  "patches": [{ "name": "review-loop", "orders": ["main"], "followsDefault": false }]
}}}|}

let read text = Wire_models_read.decode (Yojson.Safe.from_string text)

let settings () =
  match read answer with
  | Ok settings -> settings
  | Error message -> Alcotest.fail message

(* [answer] with one piece of its text replaced. *)
let with_ was now =
  match Astring.String.cut ~sep:was answer with
  | Some (before, after) -> before ^ now ^ after
  | None -> Alcotest.fail ("the answer does not say " ^ was)

let is_sent says changes expected =
  Alcotest.(check bool) says true
    (Yojson.Safe.equal
       (Yojson.Safe.sort (body (prepare ~expected_revision:"r1" (Edit changes))))
       (Yojson.Safe.sort
          (Yojson.Safe.from_string
             (Printf.sprintf {|{"expected_revision":"r1","changes":%s}|} expected))))

let test_a_step_goes_back_as_it_was_read () =
  let settings = settings () in
  let order = List.hd settings.orders in
  let steps = List.map (fun (s : step) -> s.spec) order.steps in
  is_sent "nothing is added and nothing is lost"
    [ Set_order { order = order.name; steps; max_context = None } ]
    {|[{"change":"set_order","order":"main","steps":[
       {"service":"claude-code","model":"claude-sonnet-5-6","effort":"low",
        "accounts":["claude-talk"],"request":{"compaction-keep-ratio":0.2}},
       {"service":"workshop","model":"inkling-2-mini"}],"max_context":null}]|}

let test_a_replacement_says_what_it_takes_away () =
  let replace with_ = Replace_model { service = "codex"; model = "gpt-6.2-sol"; with_ } in
  let model = "claude-opus-5-6" and service = "claude-code" in
  is_sent "what is left out stays as each step has it"
    [ replace { service; model; effort = Keep; thinking = Keep; drops_request = false } ]
    {|[{"change":"replace_model","service":"codex","model":"gpt-6.2-sol",
        "with":{"service":"claude-code","model":"claude-opus-5-6"}}]|};
  is_sent "null takes it away"
    [ replace { service; model; effort = Put Effort_high; thinking = Clear; drops_request = true } ]
    {|[{"change":"replace_model","service":"codex","model":"gpt-6.2-sol",
        "with":{"service":"claude-code","model":"claude-opus-5-6","effort":"high",
                "thinking":null,"request":null}}]|}

let test_a_job_gives_its_steps_up () =
  is_sent "an empty list would be refused"
    [ Set_job_steps { job = "verifier_exact"; steps = None } ]
    {|[{"change":"set_job","job":"verifier_exact","steps":null}]|}

let test_a_model_is_described_as_far_as_it_is_known () =
  let service = "workshop" and model = "house-1" and max_context = 32_768 in
  is_sent "what nobody said is left out"
    [
      Setting
        (Describe_model
           {
             service; model; max_context; tools_support = None; efforts = None;
             images_support = None;
           });
    ]
    {|[{"change":"describe_model","service":"workshop","model":"house-1",
        "max_context":32768}]|};
  is_sent "the efforts are those it takes"
    [
      Setting
        (Describe_model
           {
             service; model; max_context; tools_support = Some true;
             efforts = Some [ Effort_low; Effort_high ]; images_support = Some false;
           });
    ]
    {|[{"change":"describe_model","service":"workshop","model":"house-1",
        "max_context":32768,"tools_support":true,"efforts":["low","high"],
        "images_support":false}]|}

let test_what_is_not_said_stays_unsaid () =
  let settings = settings () in
  let order = List.hd settings.orders in
  let service = List.hd settings.services in
  Alcotest.(check bool) "nobody answers now, and when somebody will" true
    (order.answers_now = None && order.resumes_at = Some 1797914400.0);
  Alcotest.(check bool) "an order nobody can run has no context size" true
    (match read (with_ {|"contextLimit": null, "window": 200000|}
                   {|"contextLimit": null, "window": null|})
     with
     | Ok { orders = [ { window; _ } ]; _ } -> window = None
     | Ok _ | Error _ -> false);
  Alcotest.(check (list (option string))) "a step the server goes past says why"
    [ None; Some "the catalog does not say how large its window is" ]
    (List.map (fun (s : step) -> s.refusal) order.steps);
  Alcotest.(check (list (option string))) "a Keeper may be on no order"
    [ Some "main"; None; Some "main" ]
    (List.map (fun (k : keeper) -> k.order) settings.keepers);
  Alcotest.(check (list (list (pair string string)))) "who is called after the first call fails"
    [ []; []; [ ("main", "workshop"); ("spare", "backup") ] ]
    (List.map
       (fun (k : keeper) ->
         List.map (fun (p : keeper_position) -> (p.order, p.account)) k.next_after)
       settings.keepers);
  Alcotest.(check (option string)) "why the server takes none of it, in its own words"
    (Some "main: nobody can be called")
    (match settings.file with
    | Rejected why -> Some why
    | Running | Unread _ | No_model_yet -> None);
  Alcotest.(check bool) "and of what the settings no longer have only the id is left" true
    ((List.hd settings.keepers).last_answered
     = Some
         { runtime_id = "gone.model-high"; model = None; effort = None; at = 1797912600.0 });
  Alcotest.(check bool) "a job is told from the order whose steps it goes by" true
    (match settings.jobs with
     | [
      { steps = Followed [ _ ]; lacks = None; _ };
      { steps = No_steps; lacks = Some Output_limit; _ };
     ] ->
         true
     | _ -> false);
  Alcotest.(check bool) "an Add-on's job that the settings say nothing of is told from both" true
    (match read (with_ {|"lacks": "OUTPUT_LIMIT"|} {|"lacks": "TABLE"|}) with
     | Ok { jobs = [ _; { steps = No_steps; lacks = Some Table; _ } ]; _ } -> true
     | Ok _ | Error _ -> false);
  Alcotest.(check bool) "what MASC picked to read images" true
    (List.map (fun (m : media) -> m.picked) settings.media
     = [ Some { model = "inkling-2-mini"; effort = None; account = "backup" }; None ]);
  Alcotest.(check bool) "the patches with the orders they call" true
    (settings.patches
     = [ { name = "review-loop"; orders = [ "main" ]; follows_default = false } ]);
  Alcotest.(check bool) "a service that names no efforts is not one without" true
    ((List.hd service.offers).efforts = None);
  Alcotest.(check bool) "of a model it does not name it says them once" true
    (service.unknown_model_efforts = Some [ Effort_low; Effort_high ]);
  Alcotest.(check (option string)) "an account can need a terminal to sign in"
    (Some "claude auth login") (List.hd service.accounts).login_command;
  Alcotest.(check bool) "a window of minutes keeps its length" true
    ((List.hd (List.hd service.accounts).usage).window = Minutes 180)

let test_a_file_that_is_not_read_yet () =
  let file now =
    let was =
      {|"running": false, "changedRevision": null, "refusal": "main: nobody can be called"|}
    in
    Result.map (fun settings -> settings.file) (read (with_ was now))
  in
  let is_read what now expected = Alcotest.(check bool) what true (file now = Ok expected) in
  is_read "it runs the file" {|"running": true, "changedRevision": null, "refusal": null|}
    Running;
  is_read "it goes on with the settings it had"
    {|"running": true, "changedRevision": "r5", "refusal": null|}
    (Unread { revision = "r5"; is_running = true });
  is_read "it runs nothing" {|"running": false, "changedRevision": "r5", "refusal": null|}
    (Unread { revision = "r5"; is_running = false });
  is_read "it has no model yet" {|"running": false, "changedRevision": null, "refusal": null|}
    No_model_yet

let refuses what was now field =
  match read (with_ was now) with
  | Ok _ -> Alcotest.fail (what ^ " was read")
  | Error message ->
      Alcotest.(check bool)
        (Printf.sprintf "%s names %s (%s)" what field message)
        true
        (Astring.String.is_infix ~affix:field message)

let test_an_unknown_value_names_its_field () =
  refuses "an effort" {|"effort": "low"|} {|"effort": "fast"|} "orders[0].steps[0].effort";
  refuses "a state" {|"DEFERRED"|} {|"PAUSED"|}
    "orders[0].steps[0].calls[0].standing.state";
  refuses "a start" {|"BY_KEEPER"|} {|"RANDOM"|} "services[0].start";
  refuses "what a job lacks" {|"OUTPUT_LIMIT"|} {|"PATIENCE"|} "jobs[1].lacks";
  refuses "minutes without a number" {|"minutes": 180|} {|"minutes": null|}
    "services[0].accounts[0].usage[0].minutes"

let declined ?(status = 400) text = Wire_models_answer.decode_declined ~status (Yojson.Safe.from_string text)

let test_a_refusal_names_its_step () =
  let text =
    {|{"ok":false,"error":"refused","code":"model_settings_refused","refusals":[
       {"code":"effort_not_taken","order":"main","step":1,"takes":["low","medium"]},
       {"code":"unknown_window","job":"verifier_exact","step":0,"service":"s","model":"m"},
       {"code":"nobody_answers","seat":"makes_images"},
       {"code":"count_missing","account":"codex-home","job":"verifier_exact"},
       {"code":"deadline_missing","account":"glm-home","job":"verifier_exact"},
       {"code":"limit_missing","job":"librarian_memory"},
       {"code":"cannot_judge","job":"verifier_exact","step":0,"service":"s","model":"m",
        "detail":"why"},
       {"code":"answer_form_unstated","job":"verifier_exact","step":0,"service":"s",
        "model":"m","keys":["max-context"]},
       {"code":"service_does_no_jobs","job":"verifier_exact","step":0,"service":"s",
        "model":"m"},
       {"code":"reads_no_images","seat":"reads_images","service":"s","model":"m"},
       {"code":"makes_no_images","seat":"makes_images","service":"s","model":"m"},
       {"code":"model_in_use","service":"s","model":"m","orders":["main"],"jobs":[],
        "seats":["reads_images"]},
       {"code":"differs_only_in_case","kind":"model","service":"s","name":"M","known":"m"},
       {"code":"differs_only_in_case","kind":"order","name":"Main","known":"main"}]}|}
  in
  let seat which : Wire_models_answer.place = { owner = Some (In_seat which); step = None } in
  let first : Wire_models_answer.place =
    { owner = Some (In_job "verifier_exact"); step = Some 0 }
  in
  Alcotest.(check bool) "each on its own step" true
    (declined text
     = Ok
         (Refused
            [
              Effort_not_taken
                {
                  place = { owner = Some (In_order "main"); step = Some 1 };
                  takes = [ Effort_low; Effort_medium ];
                };
              Unknown_window { place = first; service = "s"; model = "m" };
              Nobody_answers { place = seat Makes_images };
              Count_missing { account = "codex-home" };
              Deadline_missing { account = "glm-home" };
              Limit_missing { job = "librarian_memory" };
              Cannot_judge { place = first; service = "s"; model = "m" };
              Answer_form_unstated { place = first; service = "s"; model = "m" };
              Service_does_no_jobs { place = first; service = "s"; model = "m" };
              Reads_no_images { place = seat Reads_images; model = "m" };
              Makes_no_images { place = seat Makes_images; model = "m" };
              Model_in_use
                {
                  service = "s"; model = "m";
                  places = { orders = [ "main" ]; jobs = []; seats = [ Reads_images ] };
                };
              Differs_only_in_case
                { named = Model_name { service = "s" }; name = "M"; known = "m" };
              Differs_only_in_case { named = Order_name; name = "Main"; known = "main" };
            ]));
  Alcotest.(check bool) "another revision is not a refusal" true
    (declined ~status:409 {|{"ok":false,"error":"changed","code":"revision_conflict"}|}
     = Ok Revision_conflict);
  Alcotest.(check bool) "a failure with no code is not one either" true
    (Result.is_error (declined {|{"ok":false,"error":"the file is locked"}|}))

let undo_of text =
  match Wire_models_answer.decode_saved ~status:200 (prepare ~expected_revision:"r1" (Edit [])) (Yojson.Safe.from_string text) with
  | Ok (Saved { undo; _ }) -> undo
  | Ok (Refused _ | Revision_conflict) | Error _ -> Alcotest.fail "it was saved"

let test_undo_is_not_read () =
  let changes = {|[{"change":"set_default","order":null},{"change":"new_kind","x":[1]}]|} in
  let undo =
    undo_of (Printf.sprintf {|{"ok":true,"revision":"r2","undo":%s,"keys_left":[],"warnings":[]}|} changes)
  in
  match undo with
  | None -> Alcotest.fail "the save can be taken back"
  | Some undo ->
      Alcotest.(check bool) "it goes back exactly as it came" true
        (Yojson.Safe.equal
           (body (prepare ~expected_revision:"r2" (Undo undo)))
           (`Assoc
             [
               ("expected_revision", `String "r2");
               ("changes", Yojson.Safe.from_string changes);
             ]));
      Alcotest.(check (list (option bool)))
        "a save that cannot be taken back is not one that changed nothing"
        [ None; Some true ]
        (List.map
           (fun text -> Option.map takes_nothing_back (undo_of text))
           [
             {|{"ok":true,"revision":"r2","undo":null,"keys_left":[],"warnings":[]}|};
             {|{"ok":true,"revision":"r2","undo":[],"keys_left":[],"warnings":[]}|};
           ])

let () =
  Alcotest.run "wire models"
    [
      ( "reading",
        [
          Alcotest.test_case "a step goes back as it was read" `Quick
            test_a_step_goes_back_as_it_was_read;
          Alcotest.test_case "what is not said" `Quick test_what_is_not_said_stays_unsaid;
          Alcotest.test_case "a file that is not read yet" `Quick
            test_a_file_that_is_not_read_yet;
          Alcotest.test_case "an unknown value" `Quick
            test_an_unknown_value_names_its_field;
        ] );
      ( "a change",
        [
          Alcotest.test_case "a replacement" `Quick
            test_a_replacement_says_what_it_takes_away;
          Alcotest.test_case "a job without its own steps" `Quick
            test_a_job_gives_its_steps_up;
          Alcotest.test_case "a described model" `Quick
            test_a_model_is_described_as_far_as_it_is_known;
        ] );
      ( "the answer to a save",
        [
          Alcotest.test_case "a refusal" `Quick test_a_refusal_names_its_step;
          Alcotest.test_case "undo" `Quick test_undo_is_not_read;
        ] );
    ]
