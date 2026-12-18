(** The answer to an attach request has one definition: the server writes it
    with [to_json] and [masc identity attach] reads it with [of_json]. These
    cases pin the fields the other readers (the dashboard, the TUI) depend on,
    check that each answer survives the round trip, and that any other value
    is refused with the field that did not read. *)

module Answer = Keeper_identity_attach_answer

let account text =
  match Keeper_oauth_account.of_string text with
  | Ok account -> account
  | Error problem -> Alcotest.failf "account %S: %s" text problem

let subject =
  { Answer.keeper = "vin"
  ; provider = "figmadesktop"
  ; account = account "default"
  ; provider_label = "Figma Desktop"
  }

let attached =
  Answer.Attached
    { subject; tool_count = 10; message = "vin attached Figma Desktop (10 tools discovered)." }

let sign_in ~client =
  Answer.Sign_in_at
    { subject = { subject with provider = "slack"; provider_label = "Slack" }
    ; authorize_url = "https://slack.example/oauth?state=s"
    ; attempt_id = "a1"
    ; expires_in_sec = 600.0
    ; client
    }

let wire answer = Yojson.Safe.to_string (Answer.to_json answer)

let read text = Answer.of_json (Yojson.Safe.from_string text)

let field_names_are_pinned () =
  Alcotest.(check string) "attached"
    {|{"keeper":"vin","provider":"figmadesktop","account":"default","provider_label":"Figma Desktop","attached":true,"tool_count":10,"message":"vin attached Figma Desktop (10 tools discovered)."}|}
    (wire attached);
  Alcotest.(check string) "sign-in"
    {|{"keeper":"vin","provider":"slack","account":"default","provider_label":"Slack","authorize_url":"https://slack.example/oauth?state=s","attempt_id":"a1","expires_in":600.0,"client":"registered","registration_client_name":"masc"}|}
    (wire (sign_in ~client:(Answer.Registered_as "masc")));
  Alcotest.(check string) "sign-in with the client document"
    {|{"keeper":"vin","provider":"slack","account":"default","provider_label":"Slack","authorize_url":"https://slack.example/oauth?state=s","attempt_id":"a1","expires_in":600.0,"client":"document"}|}
    (wire (sign_in ~client:Answer.Client_document))

let round_trip () =
  List.iter
    (fun (name, answer) ->
      match Answer.of_json (Answer.to_json answer) with
      | Ok read_back -> Alcotest.(check bool) name true (read_back = answer)
      | Error problem -> Alcotest.failf "%s: refused its own writing: %s" name problem)
    [ "attached", attached
    ; "sign-in, registered", sign_in ~client:(Answer.Registered_as "masc")
    ; "sign-in, client document", sign_in ~client:Answer.Client_document
    ; "sign-in, operator app", sign_in ~client:Answer.Operator_app
    ]

let expect_error ~name text =
  match read text with
  | Error _ -> ()
  | Ok answer ->
    Alcotest.failf "%s: read as an answer: %s" name (String.concat " / " (Answer.lines answer))

let subject_fields = {|"keeper":"vin","provider":"x","account":"default","provider_label":"X"|}

let refused_shapes () =
  let with_subject rest = Printf.sprintf "{%s,%s}" subject_fields rest in
  expect_error ~name:"both shapes"
    (with_subject {|"authorize_url":"https://s","attempt_id":"a","expires_in":1.0,"attached":true,"tool_count":1,"message":"m"|});
  expect_error ~name:"attached without a count" (with_subject {|"attached":true,"message":"m"|});
  expect_error ~name:"attached without a message" (with_subject {|"attached":true,"tool_count":1|});
  expect_error ~name:"attached false" (with_subject {|"attached":false,"tool_count":0,"message":"m"|});
  expect_error ~name:"sign-in without an attempt" (with_subject {|"authorize_url":"https://s","expires_in":1.0,"client":"document"|});
  expect_error ~name:"sign-in without a client"
    (with_subject {|"authorize_url":"https://s","attempt_id":"a","expires_in":1.0|});
  expect_error ~name:"registered without its name"
    (with_subject {|"authorize_url":"https://s","attempt_id":"a","expires_in":1.0,"client":"registered"|});
  expect_error ~name:"a name on the client document"
    (with_subject {|"authorize_url":"https://s","attempt_id":"a","expires_in":1.0,"client":"document","registration_client_name":"m"|});
  expect_error ~name:"an unknown client"
    (with_subject {|"authorize_url":"https://s","attempt_id":"a","expires_in":1.0,"client":"other"|});
  expect_error ~name:"sign-in without a window" (with_subject {|"authorize_url":"https://s","attempt_id":"a"|});
  expect_error ~name:"window not written as the server writes it"
    (with_subject {|"authorize_url":"https://s","attempt_id":"a","expires_in":"600"|});
  expect_error ~name:"neither" (with_subject {|"message":"m"|});
  expect_error ~name:"no label"
    {|{"keeper":"vin","provider":"x","account":"default","attached":true,"tool_count":3,"message":"m"}|};
  expect_error ~name:"no keeper"
    {|{"provider":"x","account":"default","provider_label":"X","attached":true,"tool_count":3,"message":"m"}|};
  expect_error ~name:"account that is not an account"
    {|{"keeper":"vin","provider":"x","account":"Not An Account","provider_label":"X","attached":true,"tool_count":3,"message":"m"}|};
  expect_error ~name:"not an object" {|["attached"]|}

let () =
  Alcotest.run "keeper_identity_attach_answer"
    [ ( "wire"
      , [ Alcotest.test_case "field names are pinned" `Quick field_names_are_pinned
        ; Alcotest.test_case "each answer survives the round trip" `Quick round_trip
        ; Alcotest.test_case "other shapes are refused" `Quick refused_shapes
        ] )
    ]
