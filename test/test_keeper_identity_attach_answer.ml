(** Reading what the server answers to an attach request. The two accepted
    shapes carry the fields [Server_keeper_oauth.start] writes: the
    no-sign-in attach ([attach_without_login]) and the browser sign-in
    ([Oauth_exchange]). Anything else is refused with what was missing. *)

module Answer = Masc.Keeper_identity_attach_answer

let read text = Answer.of_json (Yojson.Safe.from_string text)

let expect_error ~name text =
  match read text with
  | Error _ -> ()
  | Ok answer ->
    Alcotest.failf "%s: read as an answer: %s" name (String.concat " / " (Answer.lines answer))

let attached_without_sign_in () =
  match
    read
      {|{"keeper":"vin","provider":"figmadesktop","account":"default",
         "provider_label":"Figma Desktop","attached":true,"tool_count":10,
         "message":"vin attached Figma Desktop with no sign-in (10 tools discovered)."}|}
  with
  | Ok (Answer.Attached { provider_label; tool_count }) ->
    Alcotest.(check string) "label" "Figma Desktop" provider_label;
    Alcotest.(check int) "tools" 10 tool_count
  | Ok (Answer.Sign_in_at _) -> Alcotest.fail "an attached answer read as a sign-in"
  | Error problem -> Alcotest.failf "refused: %s" problem

let sign_in_started () =
  match
    read
      {|{"keeper":"vin","provider":"slack","account":"default","provider_label":"Slack",
         "authorize_url":"https://slack.example/oauth?state=s","attempt_id":"a1",
         "expires_in":600.0,"registration_client_name":"masc"}|}
  with
  | Ok (Answer.Sign_in_at { provider_label; authorize_url; expires_in_sec }) ->
    Alcotest.(check string) "label" "Slack" provider_label;
    Alcotest.(check string) "url" "https://slack.example/oauth?state=s" authorize_url;
    Alcotest.(check (float 0.0)) "window" 600.0 expires_in_sec
  | Ok (Answer.Attached _) -> Alcotest.fail "a sign-in answer read as attached"
  | Error problem -> Alcotest.failf "refused: %s" problem

let whole_second_window () =
  match read {|{"provider_label":"Slack","authorize_url":"https://s","expires_in":600}|} with
  | Ok (Answer.Sign_in_at { expires_in_sec; _ }) ->
    Alcotest.(check (float 0.0)) "window" 600.0 expires_in_sec
  | Ok (Answer.Attached _) | Error _ -> Alcotest.fail "an integer window was not read"

let refused_shapes () =
  expect_error ~name:"both shapes"
    {|{"provider_label":"X","authorize_url":"https://s","expires_in":1,"attached":true,"tool_count":1}|};
  expect_error ~name:"attached without a count" {|{"provider_label":"X","attached":true}|};
  expect_error ~name:"attached false" {|{"provider_label":"X","attached":false,"tool_count":0}|};
  expect_error ~name:"no label" {|{"attached":true,"tool_count":3}|};
  expect_error ~name:"sign-in without a window" {|{"provider_label":"X","authorize_url":"https://s"}|};
  expect_error ~name:"neither" {|{"provider_label":"X"}|};
  expect_error ~name:"not an object" {|["attached"]|}

let () =
  Alcotest.run "keeper_identity_attach_answer"
    [ ( "of_json"
      , [ Alcotest.test_case "attached with no sign-in" `Quick attached_without_sign_in
        ; Alcotest.test_case "browser sign-in started" `Quick sign_in_started
        ; Alcotest.test_case "sign-in window in whole seconds" `Quick whole_second_window
        ; Alcotest.test_case "other shapes are refused" `Quick refused_shapes
        ] )
    ]
