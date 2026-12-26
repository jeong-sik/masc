(* Slack_rest_client pure-helper tests.

   Verifies request shape and response classification without any HTTP
   round trip. *)

open Alcotest
module R = Slack_rest_client

let header_value headers name =
  match List.assoc_opt name headers with
  | Some v -> v
  | None -> failf "missing header %s" name

let field_string fields name =
  match List.assoc_opt name fields with
  | Some (`String value) -> value
  | Some value ->
      failf "field %s was not a string: %s" name (Yojson.Safe.to_string value)
  | None -> failf "missing field %s" name

let field_bool fields name =
  match List.assoc_opt name fields with
  | Some (`Bool value) -> value
  | Some value ->
      failf "field %s was not a bool: %s" name (Yojson.Safe.to_string value)
  | None -> failf "missing field %s" name

let assoc_fields body =
  match Yojson.Safe.from_string body with
  | `Assoc fields -> fields
  | json -> failf "body was not object: %s" (Yojson.Safe.to_string json)

let check_field_absent fields name =
  check bool (name ^ " absent") true
    (Option.is_none (List.assoc_opt name fields))

let test_build_post_message_request_url_and_headers () =
  let url, headers, _ =
    R.build_post_message_request ~token:"xoxb-secret" ~channel_id:"C123"
      ~text:"hello" ()
  in
  check string "url" "https://slack.com/api/chat.postMessage" url;
  check string "Authorization" "Bearer xoxb-secret"
    (header_value headers "Authorization");
  check string "Content-Type" "application/json"
    (header_value headers "Content-Type");
  check bool "User-Agent present" true
    (String.length (header_value headers "User-Agent") > 0)

let test_build_post_message_request_body_with_thread () =
  let _, _, body =
    R.build_post_message_request ~token:"t" ~channel_id:"C123"
      ~text:"**hello** [world](https://example.com) <@U1ALICE> <!channel>"
      ~thread_ts:"1710000000.123456" ()
  in
  let fields = assoc_fields body in
  check string "channel" "C123" (field_string fields "channel");
  check string "markdown preserved, and nobody is called"
    "**hello** [world](https://example.com) &lt;@U1ALICE> &lt;!channel>"
    (field_string fields "markdown_text");
  check_field_absent fields "text";
  check_field_absent fields "blocks";
  check string "thread_ts" "1710000000.123456" (field_string fields "thread_ts");
  check bool "links are not unfurled" false (field_bool fields "unfurl_links");
  check bool "media is not unfurled" false (field_bool fields "unfurl_media")

let test_parse_post_response_2xx_ok_returns_ts () =
  match R.parse_post_response ~status:200 ~body:{|{"ok":true,"ts":"171.42"}|} with
  | Ok "171.42" -> ()
  | Ok other -> failf "expected ts 171.42, got %s" other
  | Error err -> failf "expected Ok, got %s" (Format.asprintf "%a" R.pp_error err)

let test_parse_post_response_slack_error () =
  match
    R.parse_post_response ~status:200
      ~body:{|{"ok":false,"error":"channel_not_found"}|}
  with
  | Error (R.Slack_api { error = "channel_not_found"; _ }) -> ()
  | Ok _ -> fail "expected Slack_api error"
  | Error err ->
      failf "expected Slack_api channel_not_found, got %s"
        (Format.asprintf "%a" R.pp_error err)

(* Both connectors read the same kind of REST body, and they used to disagree
   about a repeated object key: this one took the first value through
   [List.assoc_opt], so {"ok":false,"ok":true} answered "not ok", while
   discord_rest_client rejected it. test_discord_rest_client.ml sends the same
   two bodies. *)
let test_parse_post_response_repeated_key_is_rejected () =
  match R.parse_post_response ~status:200 ~body:{|{"ok":false,"ok":true}|} with
  | Error (R.Other detail) ->
      check bool "detects a repeated key" true
        (String_util.string_contains_substring ~needle:"repeats an object key"
           detail)
  | Ok ts -> failf "expected a rejection, got ts %S" ts
  | Error err ->
      failf "expected Other, got %s" (Format.asprintf "%a" R.pp_error err)

let test_parse_post_response_repeated_key_nested_is_rejected () =
  match
    R.parse_post_response ~status:200
      ~body:{|{"ok":true,"ts":"1.0","meta":{"id":"a","id":"b"}}|}
  with
  | Error (R.Other detail) ->
      check bool "detects a repeated nested key" true
        (String_util.string_contains_substring ~needle:"repeats an object key"
           detail)
  | Ok ts -> failf "expected a rejection, got ts %S" ts
  | Error err ->
      failf "expected Other, got %s" (Format.asprintf "%a" R.pp_error err)

let test_parse_post_response_non2xx_is_http_status () =
  let body = {|{"ok":true,"ts":"171.42"}|} in
  match R.parse_post_response ~status:500 ~body with
  | Error (R.Http_status { code = 500; body = got }) ->
      check string "body" body got
  | Ok _ -> fail "expected Http_status for non-2xx"
  | Error err ->
      failf "expected Http_status, got %s" (Format.asprintf "%a" R.pp_error err)

let test_parse_post_response_2xx_non_json_is_other () =
  match R.parse_post_response ~status:200 ~body:"<html>oops</html>" with
  | Error (R.Other _) -> ()
  | Ok _ -> fail "expected Other for non-JSON"
  | Error err ->
      failf "expected Other, got %s" (Format.asprintf "%a" R.pp_error err)

let test_build_auth_test_request_url_and_headers () =
  let url, headers, body = R.build_auth_test_request ~token:"xoxb-secret" in
  check string "url" "https://slack.com/api/auth.test" url;
  check string "Authorization" "Bearer xoxb-secret"
    (header_value headers "Authorization");
  check string "empty body" "" body

(* RFC a-keeper-has-its-own-slack-app §3.3 step 2: [bots.info] names the app
   a bot token belongs to; a Keeper's app does not open without it. *)
let test_bots_info_names_the_app () =
  let answer ~status body =
    match R.parse_bots_info_response ~status ~body with
    | Ok { R.app_id; name = None } -> "app " ^ app_id
    | Ok { R.app_id; name = Some name } -> Printf.sprintf "app %s named %s" app_id name
    | Error (R.Slack_api { error; _ }) -> "slack " ^ error
    | Error (R.Http_status { code; _ }) -> Printf.sprintf "http %d" code
    | Error (R.Other _) -> "malformed"
    | Error R.Delivery_withdrawn -> "withdrawn"
    | Error (R.Network _) -> "network"
  in
  check string "the app id" "app A0KEEPER"
    (answer ~status:200 {|{"ok":true,"bot":{"id":"B42","app_id":"A0KEEPER","user_id":"U42"}}|});
  check string "the bot's name" "app A0KEEPER named sangsu"
    (answer ~status:200 {|{"ok":true,"bot":{"id":"B42","name":" sangsu ","app_id":"A0KEEPER"}}|});
  check string "a blank name" "app A0KEEPER"
    (answer ~status:200 {|{"ok":true,"bot":{"name":" ","app_id":"A0KEEPER"}}|});
  check string "no app id" "malformed" (answer ~status:200 {|{"ok":true,"bot":{"id":"B42"}}|});
  check string "an empty app id" "malformed" (answer ~status:200 {|{"ok":true,"bot":{"app_id":" "}}|});
  check string "a refusal" "slack missing_scope"
    (answer ~status:200 {|{"ok":false,"error":"missing_scope"}|});
  check string "an HTTP error" "http 503" (answer ~status:503 "")

let test_parse_auth_test_response_ok_returns_identity () =
  match
    R.parse_auth_test_response ~status:200 ~headers:[]
      ~body:{|{"ok":true,"user_id":"U123","team_id":"T999","team":"Acme Labs","bot_id":"B42"}|}
  with
  | Ok { R.user_id; team_id; team_name; bot_id; granted_scopes = _ } ->
      check string "user_id" "U123" user_id;
      check (option string) "team_id" (Some "T999") team_id;
      check (option string) "team_name" (Some "Acme Labs") team_name;
      check (option string) "bot_id" (Some "B42") bot_id
  | Error err ->
      failf "expected Ok identity, got %s" (Format.asprintf "%a" R.pp_error err)

let test_parse_auth_test_response_ok_without_team () =
  match
    R.parse_auth_test_response ~status:200 ~headers:[] ~body:{|{"ok":true,"user_id":"U123","team":"   "}|}
  with
  | Ok { R.user_id; team_id; team_name; bot_id = _; granted_scopes = _ } ->
      check string "user_id" "U123" user_id;
      check (option string) "team_id absent" None team_id;
      check (option string) "blank team_name absent" None team_name
  | Error err ->
      failf "unexpected error: %s" (Format.asprintf "%a" R.pp_error err)

(* RFC a-keeper-has-its-own-slack-app §3.3: what an opening call's failure
   means decides whether the app tries again. A name is read only when it is
   spelled exactly as the method's Errors table spells it. *)
let test_opening_call_errors_decide_a_retry () =
  let module A = Slack_app in
  let decoded error = A.call_error_of_rest error in
  let retries error = A.retryable (decoded error) in
  let slack name = R.refusal_of_code name in
  check bool "a network failure retries" true (retries
       (R.Network (Masc_http_client.Request_failed (Masc_http_client.Pool.Exchange_failed "reset"))));
  check bool "HTTP 429 retries" true
    (decoded (R.Http_status { code = 429; body = "" }) = A.Rate_limited
     && retries (R.Http_status { code = 429; body = "" }));
  check bool "HTTP 503 retries" true
    (decoded (R.Http_status { code = 503; body = "" }) = A.Server_error 503
     && retries (R.Http_status { code = 503; body = "" }));
  check bool "HTTP 404 does not" false (retries (R.Http_status { code = 404; body = "" }));
  check string "status text excludes the raw provider response"
    "HTTP 404"
    (A.call_error_to_string (decoded (R.Http_status { code = 404; body = "no such method" })));
  check bool "ratelimited retries" true (retries (slack "ratelimited"));
  check bool "service_unavailable retries" true (retries (slack "service_unavailable"));
  check bool "a fault of Slack's own retries" true (retries (slack "fatal_error"));
  check bool "invalid_auth is a rejected token" true
    (match decoded (slack "invalid_auth") with
     | A.Slack_api (A.Auth_rejected "invalid_auth") -> true
     | _ -> false);
  check bool "token_revoked does not retry" false (retries (slack "token_revoked"));
  check bool "missing_scope does not retry" false (retries (slack "missing_scope"));
  check bool "a near miss stays unknown" true
    (match decoded (slack "Invalid_auth") with
     | A.Slack_api (A.Unknown "Invalid_auth") -> true
     | _ -> false);
  check bool "a padded name is not read as the name" false (retries (slack "ratelimited "));
  check bool "an unreadable answer does not retry" false
    (retries (R.Other "ok=true but missing 'user_id'"))

(* RFC a-keeper-has-its-own-slack-app §3.3: the apps.connections.open answer
   decides whether a Keeper's own app closes for good. *)
let test_apps_connections_open_answer () =
  let module A = Slack_app in
  let read status body = Slack_socket_client.For_testing.wss_url_of_response ~status ~body in
  let closes status body =
    match read status body with
    | Ok _ -> fail "expected a failure"
    | Error error -> not (A.retryable error)
  in
  check bool "a url opens" true (read 200 {|{"ok":true,"url":"wss://x"}|} = Ok "wss://x");
  let url = "wss://test.invalid/link/?ticket=a%2Fb%3D&app_id=A" in
  check bool "a signed query is preserved" true
    (read 200 (Yojson.Safe.to_string (`Assoc [ "ok", `Bool true; "url", `String url ])) = Ok url);
  List.iter (fun invalid ->
    check bool "invalid socket URL" true
      (closes 200 (Yojson.Safe.to_string (`Assoc [ "ok", `Bool true; "url", `String invalid ]))))
    [ ""; "wss:///no-host"; "https://test.invalid"; "wss://test.invalid/#bad"; "wss://user@test.invalid" ];
  check bool "ambiguous URL closes" true
    (closes 200 {|{"ok":true,"url":"wss://one.invalid","url":"wss://two.invalid"}|});
  check bool "no retry on an ambiguous rate limit" true
    (closes 200 {|{"ok":false,"error":"ratelimited","ok":true}|});
  check bool "ok without a url closes"  true (closes 200 {|{"ok":true}|});
  check bool "invalid_auth closes" true (closes 200 {|{"ok":false,"error":"invalid_auth"}|});
  check bool "ratelimited retries" false (closes 200 {|{"ok":false,"error":"ratelimited"}|});
  check bool "ok=false without a name closes" true (closes 200 {|{"ok":false}|});
  check bool "a body that is not JSON closes" true (closes 200 "<html>");
  check bool "HTTP 429 retries" false (closes 429 "");
  check bool "HTTP 503 retries" false (closes 503 "");
  check bool "HTTP 404 closes" true (closes 404 "")

let test_parse_auth_test_response_slack_error () =
  match
    R.parse_auth_test_response ~status:200 ~headers:[]
      ~body:{|{"ok":false,"error":"invalid_auth"}|}
  with
  | Error (R.Slack_api { error = "invalid_auth"; _ }) -> ()
  | Ok _ -> fail "expected Slack_api error"
  | Error err ->
      failf "expected invalid_auth, got %s" (Format.asprintf "%a" R.pp_error err)

let test_parse_auth_test_response_ok_missing_user_id_is_other () =
  match R.parse_auth_test_response ~status:200 ~headers:[] ~body:{|{"ok":true}|} with
  | Error (R.Other _) -> ()
  | Ok ok -> failf "expected Other, got Ok user_id=%s" ok.R.user_id
  | Error err ->
      failf "expected Other, got %s" (Format.asprintf "%a" R.pp_error err)

let test_build_users_info_request_shape () =
  let url, headers, body =
    R.build_users_info_request ~token:"xoxb-secret" ~user_id:"U09L0RHPW7P"
  in
  check string "url" "https://slack.com/api/users.info" url;
  check string "Authorization" "Bearer xoxb-secret"
    (header_value headers "Authorization");
  check string "Content-Type"
    "application/x-www-form-urlencoded; charset=utf-8"
    (header_value headers "Content-Type");
  check string "body" "user=U09L0RHPW7P" body

let test_parse_users_info_ok_extracts_names () =
  let body =
    {|{"ok":true,"user":{"id":"U1","team_id":"T1","is_bot":false,"name":"vincent",
       "profile":{"display_name":"Vincent","real_name":"윤정식"}}}|}
  in
  match R.parse_users_info_response ~status:200 ~body with
  | Ok { user_id; name; real_name; display_name; team_id; is_bot } ->
      check (option string) "team_id" (Some "T1") team_id;
      check (option bool) "is_bot" (Some false) is_bot;
      check string "id" "U1" user_id;
      check (option string) "name" (Some "vincent") name;
      check (option string) "real_name" (Some "윤정식") real_name;
      check (option string) "display_name" (Some "Vincent") display_name
  | Error e -> failf "unexpected error: %a" R.pp_error e

let test_parse_users_info_blank_names_are_absent () =
  let body =
    {|{"ok":true,"user":{"id":"U1","name":"  ",
       "profile":{"display_name":"","real_name":"Real"}}}|}
  in
  match R.parse_users_info_response ~status:200 ~body with
  | Ok { name; real_name; display_name; _ } ->
      check (option string) "blank name absent" None name;
      check (option string) "blank display_name absent" None display_name;
      check (option string) "real_name kept" (Some "Real") real_name
  | Error e -> failf "unexpected error: %a" R.pp_error e

let test_parse_users_info_failures_are_typed () =
  (match
     R.parse_users_info_response ~status:200
       ~body:{|{"ok":false,"error":"missing_scope"}|}
   with
  | Error (R.Slack_api { error; _ }) -> check string "error" "missing_scope" error
  | Ok _ | Error _ -> fail "ok=false must be Slack_api");
  (match R.parse_users_info_response ~status:429 ~body:"rate limited" with
  | Error (R.Http_status { code; _ }) -> check int "status" 429 code
  | Ok _ | Error _ -> fail "non-2xx must be Http_status");
  match
    R.parse_users_info_response ~status:200 ~body:{|{"ok":true,"user":{}}|}
  with
  | Error (R.Other _) -> ()
  | Ok _ | Error _ -> fail "missing user.id must be Other"

(* The fields are those of docs.slack.dev/reference/methods/usergroups.list. *)
let test_usergroups_list_request_and_answers () =
  let url, headers, _ = R.build_usergroups_list_request ~token:"xoxb-secret" in
  check string "url" "https://slack.com/api/usergroups.list" url;
  check string "auth" "Bearer xoxb-secret" (header_value headers "Authorization");
  let read body = R.parse_usergroups_list_response ~status:200 ~body in
  (match
     read
       {|{"ok":true,"usergroups":[{"id":"S0614TZR7","handle":"admins","name":"Team Admins"},{"id":"S06158AV7","handle":"","name":"Team Owners"},{"handle":"no-id"}]}|}
   with
   | Ok groups ->
     check (list (triple string (option string) (option string)))
       "id, handle and name; a group without an id is left out"
       [ "S0614TZR7", Some "admins", Some "Team Admins"
       ; "S06158AV7", None, Some "Team Owners"
       ]
       (List.map
          (fun (group : R.usergroup) -> group.usergroup_id, group.handle, group.group_name)
          groups)
   | Error e -> failf "unexpected error: %a" R.pp_error e);
  List.iter
    (fun body ->
      match read body with
      | Error (R.Other _) -> ()
      | Error _ | Ok _ -> fail "group lookup requires one explicit success")
    [ {|{"usergroups":[]}|}
    ; {|{"ok":true,"usergroups":[],"error":"missing_scope"}|}
    ; {|{"ok":true,"usergroups":{}}|}
    ];
  match read {|{"ok":false,"error":"missing_scope"}|} with
  | Error (R.Slack_api _) -> ()
  | Ok _ | Error _ -> fail "a refusal is Slack_api"

(* The answer is the example of docs.slack.dev/reference/methods/emoji.list. *)
let test_emoji_list_request_and_answers () =
  let url, headers, _ = R.build_emoji_list_request ~token:"xoxb-secret" in
  check string "url" "https://slack.com/api/emoji.list" url;
  check string "auth" "Bearer xoxb-secret" (header_value headers "Authorization");
  let read body = R.parse_emoji_list_response ~status:200 ~body in
  (match
     read
       {|{"ok":true,"emoji":{"bowtie":"https:\/\/my.slack.com\/emoji\/bowtie\/46ec6f2bb0.png","squirrel":"https:\/\/my.slack.com\/emoji\/squirrel\/f35f40c0e0.png","shipit":"alias:squirrel"}}|}
   with
   | Ok emojis ->
     check (list (pair string (option string))) "names, and what an alias stands for"
       [ "bowtie", None; "squirrel", None; "shipit", Some "squirrel" ]
       (List.map (fun (emoji : R.custom_emoji) -> emoji.emoji_name, emoji.alias_of) emojis)
   | Error e -> failf "unexpected error: %a" R.pp_error e);
  (match read {|{"ok":false,"error":"missing_scope"}|} with
   | Error (R.Slack_api { error; _ }) -> check string "Slack's own word" "missing_scope" error
   | Error e -> failf "expected Slack_api, got %a" R.pp_error e
   | Ok _ -> fail "a refusal read as a list");
  List.iter
    (fun body ->
       match read body with
       | Error (R.Other detail) ->
         check bool "bad emoji name omitted from diagnostics" false
           (String_util.string_contains_substring ~needle:"bowtie" detail)
       | Error e -> failf "expected Other, got %a" R.pp_error e
       | Ok _ -> failf "%s read as a list" body)
    [ {|{"ok":true}|}; {|{"ok":true,"emoji":{"bowtie":1}}|} ]

let test_files_info_request_and_answers () =
  let url, headers, body = R.build_files_info_request ~token:"xoxb-secret" ~file_id:"F1" in
  check string "url" "https://slack.com/api/files.info" url;
  check string "Authorization" "Bearer xoxb-secret" (header_value headers "Authorization");
  check string "Content-Type" "application/x-www-form-urlencoded; charset=utf-8"
    (header_value headers "Content-Type");
  check string "body" "file=F1" body;
  (match
     R.parse_files_info_response ~file_id:"F1" ~status:200
       ~body:
         {|{"ok":true,"file":{"id":"F1","name":"q3.pdf","mimetype":"application/pdf","size":12,
            "file_access":"visible","url_private":"https://files.slack.com/files-pri/T1-F1/q3.pdf"},
            "comments":[]}|}
   with
  | Ok ({ Slack_file_object.if_id; if_name; if_mimetype; if_size; _ } as file) ->
      check string "id" "F1" if_id;
      check (option string) "name" (Some "q3.pdf") if_name;
      check (option string) "mimetype" (Some "application/pdf") if_mimetype;
      check (option int) "size" (Some 12) if_size;
      check (option string) "download URL"
        (Some "https://files.slack.com/files-pri/T1-F1/q3.pdf")
        (Slack_file_object.download_url file)
  | Error e -> failf "unexpected error: %a" R.pp_error e);
  (match
     R.parse_files_info_response ~file_id:"F1" ~status:200 ~body:{|{"ok":false,"error":"file_deleted"}|}
   with
  | Error (R.Slack_api { error; _ }) -> check string "error" "file_deleted" error
  | Ok _ | Error _ -> fail "ok=false must be Slack_api");
  (match R.parse_files_info_response ~file_id:"F1" ~status:200
           ~body:{|{"ok":true,"file":{"id":"F2","thumb_720":"private"}}|} with
   | Error (R.Other _) -> ()
   | Ok _ | Error _ -> fail "files.info must address the requested file");
  match R.parse_files_info_response ~file_id:"F1" ~status:200 ~body:{|{"ok":true,"file":{}}|} with
  | Error (R.Other _) -> ()
  | Ok _ | Error _ -> fail "missing file.id must be Other"

let test_build_conversations_history_percent_encodes_cursor () =
  let _url, _headers, body =
    R.build_conversations_history_request
      ~token:"xoxb-secret"
      ~channel_id:"C123"
      ~cursor:"dXNlcj0x+2/3=="
      ()
  in
  check bool "encodes + as %2B in form body" true
    ((not (String.contains body '+'))
     && String_util.contains_substring body "%2B"
     && String_util.contains_substring body "%3D%3D")

let test_build_conversations_replies_request () =
  let url, headers, body =
    R.build_conversations_replies_request
      ~token:"xoxb-secret"
      ~channel_id:"C123"
      ~thread_ts:"1700000000.000100"
      ~limit:50
      ~cursor:"dXNlcj0x+2/3=="
      ()
  in
  check string "url" "https://slack.com/api/conversations.replies" url;
  check string "bearer token" "Bearer xoxb-secret"
    (header_value headers "Authorization");
  check bool "carries channel" true
    (String_util.contains_substring body "channel=C123");
  check bool "carries thread ts" true
    (String_util.contains_substring body "ts=1700000000.000100");
  check bool "carries limit" true (String_util.contains_substring body "limit=50");
  check bool "encodes + as %2B in form body" true
    ((not (String.contains body '+'))
     && String_util.contains_substring body "%2B")

let test_build_conversations_replies_request_omits_unset_optionals () =
  let _url, _headers, body =
    R.build_conversations_replies_request
      ~token:"xoxb-secret"
      ~channel_id:"C1"
      ~thread_ts:"1.2"
      ()
  in
  check string "only channel and ts" "channel=C1&ts=1.2" body

(* The direct message example of docs.slack.dev/reference/methods/conversations.info. *)
let test_parse_conversations_info_of_a_direct_message () =
  match
    R.parse_conversations_info_response ~status:200
      ~body:{|{"ok":true,"channel":{"id":"C012AB3CD","is_im":true,"user":"U27FFLNF4"}}|}
  with
  | Ok { channel_id = _; channel_name; is_im } ->
    check (option string) "no name" None channel_name;
    check (option bool) "is_im" (Some true) is_im
  | Error e -> failf "unexpected error: %a" R.pp_error e

(* Who can see a conversation is told to a judge. A field that Slack leaves out,
   as it does for a direct message, is not a no. *)
let test_an_answer_says_who_can_see_a_conversation () =
  let read channel =
    match
      R.parse_conversation_audience_response ~status:200
        ~body:
          (Yojson.Safe.to_string
             (`Assoc
                [ "ok", `Bool true; "channel", `Assoc (("id", `String "C012AB3CD") :: channel) ]))
    with
    | Ok audience -> audience
    | Error e -> failf "unexpected error: %a" R.pp_error e
  in
  check bool "a channel" true
    (read
       [ "name", `String "general"
       ; "is_im", `Bool false
       ; "is_mpim", `Bool false
       ; "is_private", `Bool true
       ; "is_ext_shared", `Bool true
       ; "is_pending_ext_shared", `Bool false
       ; "num_members", `Int 23
       ]
     = { R.conversation_name = Some "general"
       ; im = Some false
       ; mpim = Some false
       ; private_ = Some true
       ; ext_shared = Some true
       ; pending_ext_shared = Some false
       ; im_user_id = None
       ; num_members = Some 23
       });
  check bool "a direct message" true
    (read [ "is_im", `Bool true; "is_org_shared", `Bool false; "user", `String "U27FFLNF4" ]
     = { R.conversation_name = None
       ; im = Some true
       ; mpim = None
       ; private_ = None
       ; ext_shared = None
       ; pending_ext_shared = None
       ; im_user_id = Some "U27FFLNF4"
       ; num_members = None
       });
  match
    R.parse_conversation_audience_response ~status:200
      ~body:{|{"ok":false,"error":"channel_not_found"}|}
  with
  | Error _ -> ()
  | Ok _ -> fail "a refusal says nothing about a conversation"

let test_build_conversations_members_request () =
  let url, _headers, first =
    R.build_conversations_members_request ~token:"xoxb-secret" ~channel_id:"C1" ~cursor:None
  in
  check string "url" "https://slack.com/api/conversations.members" url;
  check string "first page" "channel=C1&limit=200" first;
  let _url, _headers, next =
    R.build_conversations_members_request ~token:"xoxb-secret" ~channel_id:"C1"
      ~cursor:(Some "dXNlcjpVMDYxTkZUVDI=")
  in
  check string "next page carries the encoded cursor"
    "channel=C1&limit=200&cursor=dXNlcjpVMDYxTkZUVDI%3D" next

(* The example of docs.slack.dev/reference/methods/conversations.members. *)
let test_parse_conversations_members_response () =
  (match
     R.parse_conversations_members_response ~status:200
       ~body:
         {|{"ok":true,"members":["U023BECGF","U061F7AUR","W012A3CDE"],"response_metadata":{"next_cursor":"e3VzZXJfaWQ6IFcxMjM0NTY3fQ=="}}|}
   with
   | Ok { members; next_cursor } ->
     check (list string) "members" [ "U023BECGF"; "U061F7AUR"; "W012A3CDE" ] members;
     check (option string) "cursor" (Some "e3VzZXJfaWQ6IFcxMjM0NTY3fQ==") next_cursor
   | Error e -> failf "unexpected error: %a" R.pp_error e);
  (match
     R.parse_conversations_members_response ~status:200
       ~body:{|{"ok":true,"members":["U1"],"response_metadata":{"next_cursor":""}}|}
   with
   | Ok { next_cursor; _ } -> check (option string) "empty cursor is the last page" None next_cursor
   | Error e -> failf "unexpected error: %a" R.pp_error e);
  (match
     R.parse_conversations_members_response ~status:200
       ~body:{|{"ok":false,"error":"channel_not_found"}|}
   with
   | Error (R.Slack_api { error; outcome = R.Applied_nothing; _ }) ->
     check string "Slack's code" "channel_not_found" error
   | Error e -> failf "unexpected error: %a" R.pp_error e
   | Ok _ -> fail "a refusal read as members");
  match R.parse_conversations_members_response ~status:200 ~body:{|{"ok":true,"members":[7]}|} with
  | Error (R.Other _) -> ()
  | Error e -> failf "unexpected error: %a" R.pp_error e
  | Ok _ -> fail "members that are not strings were read"

let test_build_thread_message_request () =
  let url, _headers, body =
    R.build_thread_message_request ~token:"xoxb-secret" ~channel_id:"C1" ~ts:"1.2"
  in
  check string "url" "https://slack.com/api/conversations.replies" url;
  check string "one message of the thread"
    "channel=C1&ts=1.2&oldest=1.2&latest=1.2&inclusive=true" body

let replies_page_body =
  {|{"ok":true,"messages":[{"ts":"1700000000.000100","user":"U1","text":"root","thread_ts":"1700000000.000100"},{"ts":"1700000001.000200","user":"U2","text":"reply","thread_ts":"1700000000.000100"}],"has_more":true,"response_metadata":{"next_cursor":"abc="}}|}

let test_parse_conversations_replies_page () =
  match R.parse_conversations_replies_response ~status:200 ~body:replies_page_body with
  | Error e -> failf "expected Ok, got %a" R.pp_error e
  | Ok page ->
      check bool "has_more" true page.R.has_more;
      check (option string) "next_cursor" (Some "abc=") page.R.next_cursor;
      (match page.R.messages with
       | [ root; reply ] ->
           check string "root ts" "1700000000.000100" root.R.message.R.ts;
           check (option string) "reply author" (Some "U2") reply.R.message.R.user_id;
           check (option string) "reply thread_ts" (Some "1700000000.000100")
             reply.R.message.R.thread_ts;
           check string "reply text" "reply" reply.R.message.R.text
       | messages -> failf "expected two messages, got %d" (List.length messages))

(* A writer's workspace is [user_team], else [team], of each message; a
   message naming neither, or only a blank one, has none. *)
let test_replies_message_carries_writer_team () =
  let body =
    {|{"ok":true,"messages":[|}
    ^ {|{"ts":"1700000000.000100","user":"U1","user_team":"T1","team":"T2","text":"a"},|}
    ^ {|{"ts":"1700000001.000100","user":"U2","team":"T3","text":"b"},|}
    ^ {|{"ts":"1700000002.000100","user":"U3","user_team":" ","team":"T4","text":"c"},|}
    ^ {|{"ts":"1700000003.000100","user":"U4","user_team":"","text":"d"},|}
    ^ {|{"ts":"1700000004.000100","user":"U5","user_team":7,"text":"e"},|}
    ^ {|{"ts":"1700000005.000100","bot_id":"B1","text":"f"}],|}
    ^ {|"has_more":false}|}
  in
  match R.parse_conversations_replies_response ~status:200 ~body with
  | Error e -> failf "expected Ok, got %a" R.pp_error e
  | Ok page ->
      check (list (option string)) "writer teams"
        [ Some "T1"; Some "T3"; Some "T4"; None; None; None ]
        (List.map (fun m -> m.R.message.R.team_id) page.R.messages)

let test_replies_page_continuation () =
  let replies tail =
    R.parse_conversations_replies_response ~status:200
      ~body:({|{"ok":true,"messages":[],|} ^ tail ^ "}")
  in
  let cursor = {|"response_metadata":{"next_cursor":"ab+/="}|} in
  let last = {|"response_metadata":{"next_cursor":""}|} in
  let check_page tail expected =
    match replies tail with
    | Error e -> failf "unexpected error: %a" R.pp_error e
    | Ok page ->
        check (option string) "next cursor" expected page.R.next_cursor;
        check bool "cursor continuation" (Option.is_some expected) page.R.has_more
  in
  check_page ({|"has_more":false,|} ^ cursor) (Some "ab+/=");
  check_page cursor (Some "ab+/=");
  check_page last None;
  check_page {|"has_more":false,"response_metadata":{"next_cursor":null}|} None;
  check_page ({|"has_more":false,|} ^ last) None;
  List.iter (fun tail ->
      match replies tail with
      | Error (R.Other _) -> ()
      | Ok _ | Error _ -> failf "unusable continuation: %s" tail)
    [ {|"has_more":true|}; {|"has_more":true,|} ^ last;
      {|"has_more":true,"response_metadata":{"next_cursor":" "}|};
      {|"has_more":false,"response_metadata":{"next_cursor":27}|} ]

let test_replies_require_status_and_message_ts () =
  List.iter (fun body ->
      match R.parse_conversations_replies_response ~status:200 ~body with
      | Error (R.Other _) -> ()
      | Ok _ | Error _ -> fail "malformed page must be Other, not a Slack refusal")
    [ {|{"messages":[],"has_more":false}|};
      {|{"ok":"false","messages":[],"has_more":false}|};
      {|{"ok":true,"messages":[{"ts":""}],"has_more":false}|} ]

let test_parse_conversations_replies_errors () =
  (match
     R.parse_conversations_replies_response ~status:200
       ~body:{|{"ok":false,"error":"thread_not_found"}|}
   with
   | Error (R.Slack_api { error = "thread_not_found"; _ }) -> ()
   | Ok _ | Error _ -> fail "ok=false must be Slack_api thread_not_found");
  (match
     R.parse_conversations_replies_response ~status:200 ~body:{|{"ok":false}|}
   with
   | Error (R.Other _) -> ()
   | Ok _ | Error _ ->
     fail "ok=false without Slack's code is no Slack verdict, so it is Other");
  (match R.parse_conversations_replies_response ~status:429 ~body:"too many" with
   | Error (R.Http_status { code; _ }) -> check int "status" 429 code
   | Ok _ | Error _ -> fail "non-2xx must be Http_status");
  (* A page with neither a cursor marker nor has_more gives no end signal. *)
  (match
     R.parse_conversations_replies_response ~status:200
       ~body:{|{"ok":true,"messages":[{"ts":"1.2"}]}|}
   with
   | Error (R.Other _) -> ()
   | Ok _ | Error _ -> fail "a page without has_more must be Other");
  match
    R.parse_conversations_replies_response ~status:200
      ~body:{|{"ok":true,"messages":[{"text":"no ts"}],"has_more":false}|}
  with
  | Error (R.Other _) -> ()
  | Ok _ | Error _ -> fail "a message without ts must be Other"

(* A channel's page read for a Keeper: conversations.history with each
   message's files and reactions, continued only by cursor and read as
   strictly as a thread's page. *)
let test_parse_channel_messages_page () =
  let body =
    {|{"ok":true,"messages":[|}
    ^ {|{"ts":"1700000002.000100","user":"U2","text":"newest","files":[{"id":"F1","name":"a.png"}],|}
    ^ {|"reactions":[{"name":"eyes","count":1,"users":["U1"]}]},|}
    ^ {|{"ts":"1700000001.000100","user":"U1","text":"opens a thread","thread_ts":"1700000001.000100"}],|}
    ^ {|"has_more":true,"response_metadata":{"next_cursor":"bmV4dA=="}}|}
  in
  match R.parse_channel_messages_response ~status:200 ~body with
  | Error e -> failf "expected Ok, got %a" R.pp_error e
  | Ok page ->
      check (option string) "next_cursor" (Some "bmV4dA==") page.R.next_cursor;
      check bool "has_more" true page.R.has_more;
      (match page.R.messages with
       | [ newest; root ] ->
           check string "Slack's order, newest first" "1700000002.000100"
             newest.R.message.R.ts;
           check (list string) "files" [ "F1" ]
             (List.map (fun f -> f.Slack_file_object.if_id) newest.R.files);
           check (list string) "reactions" [ "eyes" ]
             (List.map (fun r -> r.R.reaction) newest.R.reactions);
           check (option string) "a thread's root names itself" (Some root.R.message.R.ts)
             root.R.message.R.thread_ts
       | messages -> failf "expected two messages, got %d" (List.length messages))

let test_channel_messages_continue_only_by_cursor () =
  let channel tail =
    R.parse_channel_messages_response ~status:200
      ~body:({|{"ok":true,"messages":[],|} ^ tail ^ "}")
  in
  (match channel {|"has_more":false,"response_metadata":{"next_cursor":""}|} with
   | Ok page ->
       check bool "the last page" false page.R.has_more;
       check (option string) "no cursor" None page.R.next_cursor
   | Error e -> failf "last page: %a" R.pp_error e);
  List.iter (fun body ->
      match R.parse_channel_messages_response ~status:200 ~body with
      | Error (R.Other _) -> ()
      | Ok _ | Error _ -> failf "unusable page must be Other: %s" body)
    [ {|{"ok":true,"messages":[],"has_more":true}|};
      {|{"messages":[],"has_more":false}|};
      {|{"ok":true,"messages":[{"ts":" "}],"has_more":false}|} ];
  match
    R.parse_channel_messages_response ~status:200
      ~body:{|{"ok":false,"error":"not_in_channel"}|}
  with
  | Error (R.Slack_api { error = "not_in_channel"; _ }) -> ()
  | Ok _ | Error _ -> fail "ok=false must be Slack_api not_in_channel"

let test_validate_slack_file_url_ssrf_guard () =
  let allowed =
    [ "https://files.slack.com/files-pri/T123-F456/download/shot.png"
    ; "https://files-origin.slack.com/upload/v1/abc"
    ; "https://my-team.slack.com/files/F1"
    ; "https://slack.com/api/files.info"
    ; "https://files.slack.com:443/files-pri/T1-F1/a.png"
    ]
  in
  List.iter
    (fun url ->
       match R.validate_slack_file_url url with
       | Ok got -> check string ("accepts " ^ url) url got
       | Error err -> failf "expected %s to be accepted, got %s" url err)
    allowed;
  let rejected =
    [ ""
    ; "http://files.slack.com/files-pri/T1-F1/a.png"
    ; "file:///etc/passwd"
    ; "https://evilslack.com/files/a.png"
    ; "https://files.slack.com.evil.com/files/a.png"
    ; "https://slack.com.attacker.invalid/files/a.png"
    ; "https://127.0.0.1/files/a.png"
    ; "https://169.254.169.254/latest/meta-data/"
    ; "https://localhost/files/a.png"
    ; "https://files.slack.com@evil.com/files/a.png"
    ; "https://user:pass@files.slack.com/files/a.png"
    ; "https://files.slack.com:8443/files/a.png"
    ; "https://files.slack.com/files/a.png#frag"
    ; "https://files.slack.com\\@evil.com/a.png"
    ; "https://files.slack.com"
    ; "https://.slack.com/a.png"
    ; "https://files..slack.com/a.png"
    ; "https://files.slack.com./a.png"
      (* The uri library raises on this host. *)
    ; "https://99999999999999999999.slack.com/files/a.png"
    ; "https://files.slack.com/a b.png"
    ]
  in
  List.iter
    (fun url ->
       check bool ("rejects " ^ url) true
         (Result.is_error (R.validate_slack_file_url url)))
    rejected

let test_resolve_redirect_url_blocks_non_slack_targets () =
  let base_url = "https://files.slack.com/files-pri/T1-F1/download/shot.png" in
  check bool "allows relative Slack redirect" true
    (R.resolve_redirect_url ~base_url ~location:"/files-pri/T1-F1/shot.png"
     = Ok "https://files.slack.com/files-pri/T1-F1/shot.png");
  check bool "allows subdomain Slack redirect" true
    (R.resolve_redirect_url ~base_url
       ~location:"https://files-origin.slack.com/files-pri/T1-F1/shot.png"
     = Ok "https://files-origin.slack.com/files-pri/T1-F1/shot.png");
  List.iter
    (fun location ->
       check bool ("refuses redirect to " ^ location) true
         (Result.is_error (R.resolve_redirect_url ~base_url ~location)))
    [ "https://evil.example.com/steal-token"
    ; "//evil.example.com/steal-token"
    ; "http://files.slack.com/downgrade"
    ; "https://169.254.169.254/latest/meta-data"
    ; ""
    ]

let test_upload_step1_get_upload_url_builder_and_parser () =
  let url, headers, body =
    R.build_get_upload_url_request ~token:"xoxb-upload"
      ~filename:"my chart.png" ~length:2048
  in
  check string "url" "https://slack.com/api/files.getUploadURLExternal" url;
  check string "Authorization" "Bearer xoxb-upload"
    (header_value headers "Authorization");
  check string "Content-Type"
    "application/x-www-form-urlencoded; charset=utf-8"
    (header_value headers "Content-Type");
  check bool "filename percent-encoded" true
    (String_util.contains_substring body "filename=my%20chart.png");
  check bool "length encoded" true
    (String_util.contains_substring body "length=2048");
  (match
     R.parse_get_upload_url_response ~status:200
       ~body:
         {|{"ok":true,"upload_url":"https://files.slack.com/upload/v1/tok123","file_id":"F0123456"}|}
   with
   | Ok { R.upload_url; file_id } ->
     check string "upload_url" "https://files.slack.com/upload/v1/tok123" upload_url;
     check string "file_id" "F0123456" file_id
   | Error err -> failf "unexpected error: %a" R.pp_error err);
  (match
     R.parse_get_upload_url_response ~status:200
       ~body:{|{"ok":true,"upload_url":"https://evil.example.com/upload","file_id":"F0123456"}|}
   with
   | Error (R.Other _) -> ()
   | Ok _ | Error _ -> fail "non-Slack upload_url must be rejected as Other");
  (match
     R.parse_get_upload_url_response ~status:200
       ~body:{|{"ok":false,"error":"missing_scope"}|}
   with
   | Error (R.Slack_api { error = "missing_scope"; _ }) -> ()
   | Ok _ | Error _ -> fail "missing_scope must be Slack_api")

let test_upload_step2_binary_request_builder () =
  let bytes = "\x89PNG\r\n\x1a\n" in
  (match
     R.build_upload_binary_request
       ~upload_url:"https://files.slack.com/upload/v1/tok123"
       ~content_type:"image/png" ~bytes ()
   with
   | Ok (url, headers, body) ->
     check string "url" "https://files.slack.com/upload/v1/tok123" url;
     check string "Content-Type" "image/png" (header_value headers "Content-Type");
     check bool "no Authorization header on presigned upload_url" true
       (Option.is_none (List.assoc_opt "Authorization" headers));
     check string "raw bytes preserved" bytes body
   | Error err -> failf "unexpected error: %a" R.pp_error err);
  check bool "rejects non-Slack upload_url" true
    (Result.is_error
       (R.build_upload_binary_request
          ~upload_url:"https://attacker.invalid/upload" ~bytes ()));
  (match
     R.build_upload_binary_request
       ~upload_url:"https://files.slack.com/upload/v1/tok123"
       ~content_type:"" ~bytes ()
   with
   | Ok (_, headers, _) ->
     check string "blank content_type defaults to octet-stream"
       "application/octet-stream" (header_value headers "Content-Type")
   | Error err -> failf "unexpected error: %a" R.pp_error err);
  List.iter
    (fun bad_ct ->
       check bool ("rejects invalid content_type " ^ bad_ct) true
         (Result.is_error
            (R.build_upload_binary_request
               ~upload_url:"https://files.slack.com/upload/v1/tok123"
               ~content_type:bad_ct ~bytes ())))
    [ "image/png\r\nX-Injected: 1"
    ; "image/png; charset=utf-8"
    ; "not-a-mime"
    ; "/png"
    ]

(* Slack drops [blocks] when [initial_comment] is also sent, so a message
   that carries blocks sends no comment, and a blank comment sends nothing. *)
let test_upload_step3_message_is_a_comment_or_blocks () =
  let fields_of message =
    let _url, _headers, body =
      R.build_complete_upload_request ~token:"xoxb-upload"
        ~files:[ { R.file_id = "F1"; title = None } ]
        ~channel_id:"C999" ~message ()
    in
    assoc_fields body
  in
  let first = `Assoc [ ("type", `String "markdown"); ("text", `String "Totals") ] in
  let rest = [ `Assoc [ ("type", `String "divider") ] ] in
  let blocks = first :: rest in
  let fields = fields_of (R.Blocks (first, rest)) in
  check_field_absent fields "initial_comment";
  check string "blocks go as one JSON string"
    (Yojson.Safe.to_string (`List blocks))
    (field_string fields "blocks");
  let fields = fields_of (R.Comment "   ") in
  check_field_absent fields "initial_comment";
  check_field_absent fields "blocks"

let test_upload_step3_complete_builder_and_parser () =
  let files =
    [ { R.file_id = "F1"; title = Some "Chart" }
    ; { R.file_id = "F2"; title = None }
    ]
  in
  let url, headers, body =
    R.build_complete_upload_request ~token:"xoxb-upload" ~files
      ~channel_id:"C999" ~thread_ts:"1700000000.000100"
      ~message:(R.Comment "Attached charts") ()
  in
  check string "url" "https://slack.com/api/files.completeUploadExternal" url;
  check string "Authorization" "Bearer xoxb-upload"
    (header_value headers "Authorization");
  check string "Content-Type" "application/json; charset=utf-8"
    (header_value headers "Content-Type");
  let fields = assoc_fields body in
  check string "channel_id" "C999" (field_string fields "channel_id");
  check string "thread_ts" "1700000000.000100" (field_string fields "thread_ts");
  check string "initial_comment" "Attached charts"
    (field_string fields "initial_comment");
  (match List.assoc_opt "files" fields with
   | Some (`List [ `Assoc f1; `Assoc f2 ]) ->
     check string "first id" "F1" (field_string f1 "id");
     check string "first title" "Chart" (field_string f1 "title");
     check string "second id" "F2" (field_string f2 "id");
     check_field_absent f2 "title"
   | _ -> fail "expected two completed file entries");
  (match
     R.parse_complete_upload_response ~files ~status:200
       ~body:{|{"ok":true,"files":[{"id":"F1","title":"Chart"},{"id":"F2"}]}|}
   with
   | Ok ids -> check (list string) "returned file ids" [ "F1"; "F2" ] ids
   | Error err -> failf "unexpected error: %a" R.pp_error err);
  (match
     R.parse_complete_upload_response ~files ~status:200 ~body:{|{"ok":true,"files":[]}|}
   with
   | Error (R.Other _) -> ()
   | Ok _ | Error _ -> fail "empty files list must fail");
  (match
     R.parse_complete_upload_response ~files ~status:200
       ~body:{|{"ok":false,"error":"channel_not_found"}|}
   with
   | Error (R.Slack_api { error = "channel_not_found"; _ }) -> ()
   | Ok _ | Error _ -> fail "ok=false must be Slack_api")

let test_upload_receipts_cover_exactly_the_reservations () =
  let parse expected returned =
    let files = List.map (fun file_id -> { R.file_id; title = None }) expected in
    let item id = `Assoc [ "id", `String id ] in
    let body =
      Yojson.Safe.to_string
        (`Assoc [ "ok", `Bool true; "files", `List (List.map item returned) ])
    in
    R.parse_complete_upload_response ~files ~status:200 ~body
  in
  let requested = [ "F1"; "F2" ] in
  (match parse requested [ "F2"; "F1" ] with
   | Ok ids -> check (list string) "request order" requested ids
   | Error err -> failf "unexpected error: %a" R.pp_error err);
  List.iter (fun (expected, received) ->
    match parse expected received with
    | Error (R.Other _ as e) ->
      check bool "ambiguous finalization cannot trigger resending" true
        (R.send_effect e = R.Maybe_sent)
    | Ok _ | Error _ -> fail "a missing or unrelated file was acknowledged")
    [ [], []; [ "F1" ], [ "F2" ]; [ "F1" ], requested
    ; requested, [ "F2" ]; requested, [ "F2"; "F2" ]; requested, [ "F2"; "F3" ]
    ; [ "F1"; "F1" ], [ "F1"; "F1" ]; [ " " ], [ " " ]; [ "F1 " ], [ "F1 " ]
    ; [ "\u{3000}" ], [ "\u{3000}" ]; [ "F2\u{a0}" ], [ "F2\u{a0}" ]
    ]

let test_ambiguous_slack_responses () =
  let module S = Slack_chat_stream in
  let response body = { Masc_http_client.status = 200; headers = []; body } in
  List.iter (fun body ->
    (match R.parse_post_response ~status:200 ~body with
     | Error (R.Other _ as e) ->
       check bool "not safe to replay" true (R.send_effect e = R.Maybe_sent);
       check bool "does not echo the response" false
         (String_util.string_contains_substring ~needle:"private-data"
            (Format.asprintf "%a" R.pp_error e))
     | Ok _ | Error _ -> fail "expected uncertain post");
    (match R.parse_add_reaction_response (response body) with
     | Error (R.Transport (R.Other _)) -> ()
     | Ok _ | Error _ -> fail "unexpected reaction verdict");
    match S.parse_response (response body) with
    | Error (S.Transport (R.Other _)) -> ()
    | Ok _ | Error _ -> fail "unexpected stream verdict")
    [ {|{"error":"already_reacted"}|}; {|{"ok":null,"error":"stopped_by_user"}|}
    ; {|{"ok":"false","error":"ratelimited"}|}; {|{"ok":false,"error":" "}|}
    ; {|{"ok":false,"error":"ratelimited "}|}; {|{"ok":false}|}
    ; {|{"ok":false,"error":"fatal_error\u00a0"}|}; {|{"ok":false,"error":"\u3000"}|}
    ; {|{"ok":false,"error":"\u0000"}|}; {|{"ok":false,"error":"\u007f"}|}
    ; {|{"ok":true,"ts":"1.2","error":"invalid_blocks"}|}
    ; {|{"ok":true,"private-data":1,"private-data":2}|}; "private-data"
    ; "{\"ok\":false,\"error\":\"invalid_blocks\",\"x\":\"\255\"}"
    ];
  (match S.parse_response (response {|{"ok":false,"error":"stopped_by_user"}|}) with
   | Error S.Stopped_by_user -> ()
   | Ok _ | Error _ -> fail "an explicit stop is authoritative");
  List.iter (fun body ->
    match R.parse_post_response ~status:200 ~body with
    | Error (R.Other _) -> ()
    | Ok _ | Error _ -> fail "blank timestamp")
    [ {|{"ok":true,"ts":" "}|}; {|{"ok":true,"ts":"\u3000"}|}
    ; {|{"ok":true,"ts":"23.1\u00a0"}|} ];
  let error = R.Http_status { code = 502; body = "private-data" } in
  check string "status only" "http 502" (Format.asprintf "%a" R.pp_error error)

let test_upload_staging_and_sharing () =
  let module T = R.For_testing in
  let file name : R.upload_file_spec =
    { filename = name; title = Some name; content_type = "text/plain"; bytes = name }
  in
  let one = file "one" and two = file "two" in
  let log = ref [] in
  let run ?(repeat = false) ?(fail_transfer = false) ?(lost = false) files =
    log := [];
    let add name = log := name :: !log in
    let reserve (spec : R.upload_file_spec) =
      add ("reserve " ^ spec.filename);
      Ok { R.file_id = if repeat then "F1" else "F" ^ spec.filename; upload_url = spec.filename }
    and transfer ~upload_url (spec : R.upload_file_spec) =
      check string "the matching upload URL" spec.filename upload_url;
      add ("transfer " ^ spec.filename);
      if fail_transfer then Error (R.Other "interrupted transfer") else Ok ()
    and complete refs =
      add "share";
      let titles = List.map (fun (entry : R.completed_file_ref) -> entry.title) refs in
      check (list (option string)) "titles in input order" [Some "one"; Some "two"] titles;
      if lost then Error (R.Other "lost confirmation")
      else Ok (List.map (fun (entry : R.completed_file_ref) -> entry.file_id) refs)
    in
    T.run_upload ~channel_id:"C1" ~files ~reserve ~transfer ~complete
  in
  let staged = function Error (R.Staging_failed _) -> true | Ok _ | Error _ -> false in
  check bool "validate the entire batch first" true (staged (run [one; file ""]));
  check (list string) "no request" [] !log;
  check bool "aborted binary transfer is not a share" true
    (staged (run ~fail_transfer:true [one; two]));
  check (list string) "no finalization" ["reserve one"; "transfer one"] (List.rev !log);
  check bool "block repeated reservation before the next POST" true
    (staged (run ~repeat:true [one; two]));
  check (list string) "no second transfer or completion"
    ["reserve one"; "transfer one"; "reserve two"] (List.rev !log);
  check bool "confirmation can be lost only after sharing" true
    (match run ~lost:true [one; two] with
     | Error (R.Sharing_failed (R.Other _)) -> true
     | Ok _ | Error _ -> false);
  let expected = ["reserve one"; "transfer one"; "reserve two"; "transfer two"; "share"] in
  check (list string) "complete only once even if unanswered" expected (List.rev !log);
  check bool "one result per file" true (run [one; two] = Ok ["Fone"; "Ftwo"]);
  check (list string) "two transfers share one completion" expected (List.rev !log);
  let invalid = file "" in
  match R.upload_groups [ one; invalid; two ] with
  | [Connector_laws.Upload_batch (left, []); Upload_refused (middle, _); Upload_batch (right, [])] ->
    check bool "retain valid neighbours" true (left = one && middle = invalid && right = two)
  | _ -> fail "invalid file did not stay at its original position"

let test_edit_message_request_and_response () =
  let blocks =
    Slack_tool_approval.settled_blocks ~tool_call_name:"keeper_shell"
      ~outcome_label:"승인됨" ~actor:(Some "U12345")
  in
  let url, headers, body =
    R.build_edit_message_request ~token:"xoxb-secret" ~channel_id:"C123"
      ~ts:"1700000020.000100" ~text:"keeper_shell — 승인됨" ~blocks ()
  in
  check string "chat.update url" "https://slack.com/api/chat.update" url;
  check string "Authorization" "Bearer xoxb-secret"
    (header_value headers "Authorization");
  check string "Content-Type" "application/json"
    (header_value headers "Content-Type");
  let json = Yojson.Safe.from_string body in
  check string "channel" "C123"
    Yojson.Safe.Util.(json |> member "channel" |> to_string);
  check string "ts" "1700000020.000100"
    Yojson.Safe.Util.(json |> member "ts" |> to_string);
  check int "blocks included" 1
    Yojson.Safe.Util.(json |> member "blocks" |> to_list |> List.length);
  (match R.parse_edit_message_response ~status:200 ~body:{|{"ok":true,"ts":"1700000020.000100"}|} with
   | Ok () -> ()
   | Error e -> failf "expected Ok (), got %a" R.pp_error e);
  (match R.parse_edit_message_response ~status:200 ~body:{|{"ok":false,"error":"message_not_found"}|} with
   | Error (R.Slack_api { error = "message_not_found"; _ }) -> ()
   | Ok () | Error _ -> fail "expected Slack_api message_not_found");
  (match R.parse_edit_message_response ~status:500 ~body:"err" with
   | Error (R.Http_status { code = 500; _ }) -> ()
   | Ok () | Error _ -> fail "expected Http_status 500")

let test_post_ephemeral_request_and_response () =
  let url, headers, body =
    R.build_post_ephemeral_request ~token:"xoxb-secret" ~channel_id:"C123"
      ~user_id:"U999" ~text:"unauthorized" ~thread_ts:"1700000000.000001" ()
  in
  check string "chat.postEphemeral url"
    "https://slack.com/api/chat.postEphemeral" url;
  check string "Authorization" "Bearer xoxb-secret"
    (header_value headers "Authorization");
  let json = Yojson.Safe.from_string body in
  check string "channel" "C123"
    Yojson.Safe.Util.(json |> member "channel" |> to_string);
  check string "user" "U999"
    Yojson.Safe.Util.(json |> member "user" |> to_string);
  check string "thread_ts" "1700000000.000001"
    Yojson.Safe.Util.(json |> member "thread_ts" |> to_string);
  (match R.parse_post_ephemeral_response ~status:200 ~body:{|{"ok":true,"message_ts":"1700000021.000001"}|} with
   | Ok () -> ()
   | Error e -> failf "expected Ok (), got %a" R.pp_error e);
  (match R.parse_post_ephemeral_response ~status:200 ~body:{|{"ok":false,"error":"user_not_in_channel"}|} with
   | Error (R.Slack_api { error = "user_not_in_channel"; _ }) -> ()
   | Ok () | Error _ -> fail "expected Slack_api user_not_in_channel")

(* Slack says only fatal_error and internal_error may leave a call partly
   applied; every other ok=false code applied nothing. *)
let test_parse_add_reaction_response_splits_partial_codes () =
  let parse body =
    R.parse_add_reaction_response
      { Masc_http_client.status = 200; headers = []; body }
  in
  List.iter
    (fun code ->
      match parse (Printf.sprintf {|{"ok":false,"error":%S}|} code) with
      | Error (R.Server_error { error }) -> check string "code" code error
      | Ok _ | Error (R.Rate_limited _ | R.Rejected _ | R.Transport _) ->
        failf "%s may have applied, so it is Server_error" code)
    [ "fatal_error"; "internal_error" ];
  match parse {|{"ok":false,"error":"channel_not_found"}|} with
  | Error (R.Rejected { error; _ }) -> check string "code" "channel_not_found" error
  | Ok _ | Error (R.Rate_limited _ | R.Server_error _ | R.Transport _) ->
    fail "any other code applied nothing, so it is Rejected"

(* reactions.remove answers like reactions.add; [no_reaction] means the
   message already stands as asked, which is not a refusal. *)
let test_remove_reaction_reads_no_reaction_as_absent () =
  let url, _, body =
    R.build_remove_reaction_request ~token:"xoxb-test" ~channel_id:"C1"
      ~timestamp:"1700000000.000100"
      ~name:(match R.reaction_name_of_string "eyes" with
             | Ok name -> name
             | Error detail -> fail detail)
  in
  check string "method" "https://slack.com/api/reactions.remove" url;
  check string "body names the message and the emoji"
    {|{"channel":"C1","timestamp":"1700000000.000100","name":"eyes"}|} body;
  let parse body =
    R.parse_remove_reaction_response { Masc_http_client.status = 200; headers = []; body }
  in
  (match parse {|{"ok":true}|} with
   | Ok R.Reaction_removed -> ()
   | Ok R.Reaction_already_absent | Error _ -> fail "ok:true removed it");
  (match parse {|{"ok":false,"error":"no_reaction"}|} with
   | Ok R.Reaction_already_absent -> ()
   | Ok R.Reaction_removed | Error _ -> fail "no_reaction is already absent");
  match parse {|{"ok":false,"error":"already_reacted"}|} with
  | Error (R.Rejected { error; _ }) -> check string "an add's code is a refusal here" "already_reacted" error
  | Ok _ | Error (R.Rate_limited _ | R.Server_error _ | R.Transport _) ->
    fail "already_reacted does not settle a remove"

(* RFC a-slack-app-is-one-keepers-agent §3.8: a call Slack refused with 429
   waits once when the wait fits in its time, and goes again with what is
   left. Every Slack call goes through this rule. *)
let answered status headers : Masc_http_client.response = { status; headers; body = "{}" }

(* A clock that each post moves on by [post_takes], and the waits asked of
   it. *)
let clock ~post_takes =
  let time = ref 0. in
  let waits = ref [] in
  let pause =
    { R.now = (fun () -> !time)
    ; sleep =
        (fun seconds ->
          waits := seconds :: !waits;
          time := !time +. seconds)
    }
  in
  let tick () = time := !time +. post_takes in
  waits, pause, tick

let posts ~tick answers =
  let asked = ref [] in
  let remaining = ref answers in
  let post ~timeout_sec =
    asked := timeout_sec :: !asked;
    tick ();
    match !remaining with
    | answer :: rest ->
      remaining := rest;
      Ok answer
    | [] -> Error (R.Other "no more answers")
  in
  asked, post

let status_of = function
  | Ok (response : Masc_http_client.response) -> response.status
  | Error error -> failf "transport failed: %s" (Format.asprintf "%a" R.pp_error error)

(* What a failed send proved decides whether it may go again: a request
   that never left is not sent, one Slack refuses for its own content is
   refused with Slack's code, and anything after the request may have left
   is maybe sent. *)
let test_a_failed_send_says_whether_it_left () =
  let effect_name = function
    | R.Not_sent -> "not sent"
    | R.Maybe_sent -> "maybe sent"
    | R.Refused { code } -> "refused " ^ code
  in
  let origin = { Masc_http_client.Pool.scheme = "https"; host = "slack.com"; port = 443 } in
  let pool failure = R.Network (Masc_http_client.Request_failed failure) in
  List.iter
    (fun (label, error, expected) ->
       check string label expected (effect_name (R.send_effect error)))
    [ ( "a connect that timed out"
      , pool
          (Masc_http_client.Pool.Connect_failed
             { origin; failure = Establishment_timeout; retry = Retry_unblocked })
      , "not sent" )
    ; "a request window that ran out", pool (Masc_http_client.Pool.Timed_out { after_seconds = 5. }), "maybe sent"
    ; "a reset exchange", pool (Masc_http_client.Pool.Exchange_failed "reset"), "maybe sent"
    ; "access withdrawn", R.Delivery_withdrawn, "not sent"
    ; "HTTP 429", R.Http_status { code = 429; body = "" }, "not sent"
    ; "HTTP 503", R.Http_status { code = 503; body = "" }, "maybe sent"
    ; "a content code", R.refusal_of_code "no_text", "refused no_text"
    ; "a blocks code", R.refusal_of_code "msg_blocks_too_long", "refused msg_blocks_too_long"
    ; "a token code", R.refusal_of_code "invalid_auth", "not sent"
    ; "a channel code", R.refusal_of_code "channel_not_found", "not sent"
    ; "a code Slack has not listed", R.refusal_of_code "a_future_code", "not sent"
    ; "an internal error", R.refusal_of_code "internal_error", "maybe sent"
    ; "an unread answer", R.Other "unreadable", "maybe sent"
    ]
;;

let test_withdrawn_delivery_stops_at_the_transport () =
  let module Stream = Slack_chat_stream in
  let authorize () = false in
  let withdrawn = function
    | Error R.Delivery_withdrawn -> true
    | Error _ | Ok _ -> false
  in
  let stopped = function
    | Error (Stream.Transport R.Delivery_withdrawn) -> true
    | Error _ | Ok _ -> false
  in
  let token = "fixture" and channel_id = "C1" and thread_ts = "1.1" and ts = "1.2" in
  let wait = R.Wait_once and chunks = [ Stream.Markdown_text "answer" ] in
  check bool "plain" true
    (withdrawn (R.send_message ~authorize ~token ~channel_id ~text:"reply" ()));
  check bool "blocks" true (withdrawn (R.post_message_body ~authorize ~token "{}"));
  check bool "initiate upload" true
    (match R.upload_files ~authorize ~token ~channel_id
             ~on_sharing:(fun _ -> fail "staging cannot share a file")
             ~files:[ { filename = "answer.txt"; title = None
                      ; content_type = "text/plain"; bytes = "reply" } ] () with
     | Error (R.Staging_failed R.Delivery_withdrawn) -> true
     | Ok _ | Error _ -> false);
  check bool "channel history" true (withdrawn (R.channel_messages ~authorize ~token ~channel_id ()));
  check bool "channel members" true
    (withdrawn (R.conversations_members ~authorize ~token ~channel_id ~cursor:None ()));
  check bool "thread history" true
    (withdrawn (R.conversations_replies ~authorize ~token ~channel_id ~thread_ts ()));
  check bool "writer" true (withdrawn (R.users_info ~authorize ~token ~user_id:"U1" ()));
  check bool "emoji" true (withdrawn (R.emoji_list ~authorize ~token ()));
  check bool "file details" true (withdrawn (R.files_info ~authorize ~token ~file_id:"F1" ()));
  check bool "private file" true
    (withdrawn (R.download_private_file ~authorize ~token
                  ~url:"https://files.slack.com/files-pri/T1-F1/download/shot.png" ~max_bytes:128 ()));
  check bool "open stream" true
    (stopped (Stream.start ~authorize ~wait ~token ~channel_id ~thread_ts
                ~recipient:Stream.Direct_message ~chunks ()));
  check bool "append" true (stopped (Stream.append ~authorize ~wait ~token ~channel_id ~ts ~chunks ()));
  check bool "stop" true
    (stopped (Stream.stop ~authorize ~wait ~token ~channel_id ~ts ~chunks ~blocks:[]
                ~session_status:Stream.Session_closed ()));
  check bool "approval update" true
    (withdrawn (R.edit_message ~authorize ~token ~channel_id ~ts ~text:"settled" ()));
  check bool "ephemeral" true
    (withdrawn (R.post_ephemeral ~authorize ~token ~channel_id ~user_id:"U1" ~text:"received" ()));
  check bool "rename" true
    (stopped (Stream.rename_session ~authorize ~wait ~token ~channel_id ~thread_ts ~title:"Title" ()));
  check bool "close" true
    (stopped (Stream.set_session_status ~authorize ~wait ~token ~channel_id ~thread_ts
                ~status:Stream.Session_closed ()));
  let name = match R.reaction_name_of_string "eyes" with Ok name -> name | Error why -> fail why in
  let no_mark = function
    | Error (R.Transport R.Delivery_withdrawn) -> true
    | Error _ | Ok _ -> false
  in
  check bool "add mark" true
    (no_mark (R.add_reaction ~authorize ~token ~channel_id ~timestamp:ts ~name ()));
  check bool "remove mark" true
    (no_mark (R.remove_reaction ~authorize ~token ~channel_id ~timestamp:ts ~name ()))

let test_a_wait_does_not_extend_authority () =
  let _, pause, tick = clock ~post_takes:1.0 in
  let asked, post = posts ~tick [ answered 429 [ "Retry-After", "2" ]; answered 200 [] ] in
  let allowed = ref true in
  let pause = { pause with sleep = (fun delay -> pause.sleep delay; allowed := false) } in
  let try_send () =
    R.resend_after_rate_limit ~authorize:(fun () -> !allowed) ~wait:R.Wait_once
      ~pause:(Some pause) ~timeout_sec:10. post
  in
  let withdrawn = function Error R.Delivery_withdrawn -> true | Ok _ | Error _ -> false in
  check bool "withdrawn while waiting" true (withdrawn (try_send ()));
  check bool "withdrawn before the request" true (withdrawn (try_send ()));
  check int "only the original request left" 1 (List.length !asked)

let test_cancelled_completion_post () =
  let post_state =
    testable (fun fmt -> function
      | R.In_flight -> Format.pp_print_string fmt "in flight"
      | R.Rejected_429 -> Format.pp_print_string fmt "rejected with 429") ( = )
  in
  let run label cancel_at expected =
    let events = ref [] in
    let on_post state = events := state :: !events in
    let cancel stage = if stage = cancel_at then raise (Eio.Cancel.Cancelled Exit) in
    let _, pause, tick = clock ~post_takes:1.0 in
    let retry = ref false in
    let authorize () =
      cancel (if !retry then `Reauthorize else `Authorize);
      true
    in
    let sleep delay =
      cancel `Waiting;
      pause.sleep delay;
      retry := true
    in
    let post ~timeout_sec:_ =
      cancel (if !retry then `Retry else `First_post);
      tick ();
      Ok (answered 429 [ "Retry-After", "2" ])
    in
    check_raises label (Eio.Cancel.Cancelled Exit) (fun () ->
      ignore (R.resend_after_rate_limit ~on_post ~authorize ~wait:R.Wait_once
                ~pause:(Some { pause with sleep }) ~timeout_sec:10. post));
    check (list post_state) label expected (List.rev !events)
  in
  run "first authorization" `Authorize [];
  run "first POST" `First_post [R.In_flight];
  run "waiting after 429" `Waiting [R.In_flight; Rejected_429];
  run "retry authorization" `Reauthorize [R.In_flight; Rejected_429];
  run "retry POST" `Retry [R.In_flight; Rejected_429; In_flight]

let test_a_rate_limit_that_fits_waits_once () =
  let waits, pause, tick = clock ~post_takes:1.0 in
  let asked, post =
    posts ~tick [ answered 429 [ "Retry-After", "2" ]; answered 200 [] ]
  in
  let answer =
    R.resend_after_rate_limit ~wait:R.Wait_once ~pause:(Some pause) ~timeout_sec:10.0 post
  in
  check int "the second answer is returned" 200 (status_of answer);
  check (list (float 0.)) "Slack's wait is kept" [ 2.0 ] !waits;
  check (list (float 0.)) "the second try gets what the first try and the wait left"
    [ 10.0; 7.0 ] (List.rev !asked)

let test_a_rate_limit_that_does_not_fit_is_the_answer () =
  (* Each post takes [post_takes] of the 10 seconds. *)
  let cases =
    [ "a wait as long as what is left", 1.0, R.Wait_once, [ "Retry-After", "9" ], true
    ; "a second try with less time than the first took", 2.0, R.Wait_once,
      [ "Retry-After", "7" ], true
    ; "no Retry-After", 1.0, R.Wait_once, [], true
    ; "a caller that must finish soon", 1.0, R.Return_at_once, [ "Retry-After", "1" ], true
    ; "no clock to wait with", 1.0, R.Wait_once, [ "Retry-After", "1" ], false
    ]
  in
  List.iter
    (fun (label, post_takes, wait, headers, with_clock) ->
       let waits, pause, tick = clock ~post_takes in
       let asked, post = posts ~tick [ answered 429 headers; answered 200 [] ] in
       let pause = if with_clock then Some pause else None in
       let answer = R.resend_after_rate_limit ~wait ~pause ~timeout_sec:10.0 post in
       check int (label ^ ": the 429 is the answer") 429 (status_of answer);
       check int (label ^ ": asked once") 1 (List.length !asked);
       check (list (float 0.)) (label ^ ": no wait") [] !waits)
    cases

let () =
  run "Slack_rest_client"
    [
      ( "authority", [
          test_case "withdrawn at each transport" `Quick test_withdrawn_delivery_stops_at_the_transport;
          test_case "cancellation around a completion POST and its retry" `Quick
            test_cancelled_completion_post;
          test_case "recheck after Retry-After" `Quick test_a_wait_does_not_extend_authority ] );
      ( "add_reaction",
        [
          test_case "fatal and internal codes may have applied" `Quick
            test_parse_add_reaction_response_splits_partial_codes;
          test_case "remove reads no_reaction as absent" `Quick
            test_remove_reaction_reads_no_reaction_as_absent;
        ] );
      ( "conversations_history",
        [
          test_case "percent-encodes base64 cursor" `Quick
            test_build_conversations_history_percent_encodes_cursor;
        ] );
      ( "conversations_replies",
        [
          test_case "request carries channel, ts, limit and encoded cursor" `Quick
            test_build_conversations_replies_request;
          test_case "request omits unset limit and cursor" `Quick
            test_build_conversations_replies_request_omits_unset_optionals;
          test_case "conversations.info of a direct message" `Quick
            test_parse_conversations_info_of_a_direct_message;
          test_case "an answer says who can see a conversation" `Quick
            test_an_answer_says_who_can_see_a_conversation;
          test_case "conversations.members request" `Quick
            test_build_conversations_members_request;
          test_case "conversations.members response" `Quick
            test_parse_conversations_members_response;
          test_case "request for one message" `Quick test_build_thread_message_request;
          test_case "a page keeps thread_ts, author, text and cursor" `Quick
            test_parse_conversations_replies_page;
          test_case "a message carries its writer's workspace" `Quick
            test_replies_message_carries_writer_team;
          test_case "replies follow a usable cursor and preserve history markers" `Quick
            test_replies_page_continuation;
          test_case "unreadable replies are not Slack refusals" `Quick
            test_replies_require_status_and_message_ts;
          test_case "errors keep Slack's code, status and missing ts" `Quick
            test_parse_conversations_replies_errors;
          test_case "a channel page keeps files, reactions and cursor" `Quick
            test_parse_channel_messages_page;
          test_case "a channel page continues only by cursor" `Quick
            test_channel_messages_continue_only_by_cursor;
        ] );
      ( "file_download_and_upload",
        [
          test_case "SSRF guard admits only HTTPS *.slack.com URLs" `Quick
            test_validate_slack_file_url_ssrf_guard;
          test_case "redirect guard refuses non-Slack targets" `Quick
            test_resolve_redirect_url_blocks_non_slack_targets;
          test_case "step 1 getUploadURLExternal builder and parser" `Quick
            test_upload_step1_get_upload_url_builder_and_parser;
          test_case "step 2 binary upload request builder" `Quick
            test_upload_step2_binary_request_builder;
          test_case "step 3 completeUploadExternal builder and parser" `Quick
            test_upload_step3_complete_builder_and_parser;
          test_case "exact request coverage and order" `Quick
            test_upload_receipts_cover_exactly_the_reservations;
          test_case "staging and sharing have distinct failure evidence" `Quick
            test_upload_staging_and_sharing;
          test_case "ambiguous responses grant no retry" `Quick
            test_ambiguous_slack_responses;
          test_case "step 3 message is a comment or blocks" `Quick
            test_upload_step3_message_is_a_comment_or_blocks;
        ] );
      ( "build_post_message_request",
        [
          test_case "url and headers" `Quick
            test_build_post_message_request_url_and_headers;
          test_case "body with thread" `Quick
            test_build_post_message_request_body_with_thread;
        ] );
      ( "parse_post_response",
        [
          test_case "2xx ok returns ts" `Quick
            test_parse_post_response_2xx_ok_returns_ts;
          test_case "2xx ok=false is Slack_api" `Quick
            test_parse_post_response_slack_error;
          test_case "repeated key is rejected" `Quick
            test_parse_post_response_repeated_key_is_rejected;
          test_case "nested repeated key is rejected" `Quick
            test_parse_post_response_repeated_key_nested_is_rejected;
          test_case "non-2xx is Http_status" `Quick
            test_parse_post_response_non2xx_is_http_status;
          test_case "2xx non-json is Other" `Quick
            test_parse_post_response_2xx_non_json_is_other;
        ] );
      ( "auth_test",
        [
          test_case "request url and headers" `Quick
            test_build_auth_test_request_url_and_headers;
          test_case "ok returns identity" `Quick
            test_parse_auth_test_response_ok_returns_identity;
          test_case "bots.info names the app" `Quick test_bots_info_names_the_app;
          test_case "ok without team_id" `Quick
            test_parse_auth_test_response_ok_without_team;
          test_case "ok=false is Slack_api" `Quick
            test_parse_auth_test_response_slack_error;
          test_case "ok missing user_id is Other" `Quick
            test_parse_auth_test_response_ok_missing_user_id_is_other;
          test_case "opening call errors decide a retry" `Quick
            test_opening_call_errors_decide_a_retry;
          test_case "apps.connections.open answer" `Quick
            test_apps_connections_open_answer;
        ] );
      ( "usergroups_list",
        [
          test_case "request and answers" `Quick test_usergroups_list_request_and_answers;
        ] );
      ( "emoji_list",
        [
          test_case "request and answers" `Quick test_emoji_list_request_and_answers;
        ] );
      ( "files_info",
        [
          test_case "request shape, file object and refusals" `Quick
            test_files_info_request_and_answers;
        ] );
      ( "users_info",
        [
          test_case "request shape" `Quick test_build_users_info_request_shape;
          test_case "ok extracts names" `Quick
            test_parse_users_info_ok_extracts_names;
          test_case "blank names are absent" `Quick
            test_parse_users_info_blank_names_are_absent;
          test_case "failures are typed" `Quick
            test_parse_users_info_failures_are_typed;
        ] );
      ( "send_effect",
        [
          test_case "a failed send says whether it left" `Quick
            test_a_failed_send_says_whether_it_left;
        ] );
      ( "rate_limit",
        [
          test_case "a rate limit that fits waits once" `Quick
            test_a_rate_limit_that_fits_waits_once;
          test_case "a rate limit that does not fit is the answer" `Quick
            test_a_rate_limit_that_does_not_fit_is_the_answer;
        ] );
      ( "edit_and_ephemeral",
        [
          test_case "chat.update request and response" `Quick
            test_edit_message_request_and_response;
          test_case "chat.postEphemeral request and response" `Quick
            test_post_ephemeral_request_and_response;
        ] );
    ]
