open Alcotest
module Check = Server_connector_check

let unused : Check.clients =
  { discord = (fun ~token:_ -> fail "unexpected Discord request")
  ; slack = (fun ~token:_ -> fail "unexpected Slack request")
  ; telegram = (fun _ -> fail "unexpected Telegram request")
  ; imessage = (fun ~db_path:_ -> fail "unexpected local database check")
  }

let expect clients body expected =
  let target = match Check.parse body with Some t -> t | None -> fail "valid target rejected" in
  let json = Check.check clients target in
  let open Yojson.Safe.Util in
  check (list string) "no payload, account, credential, URL or error detail"
    ["checked_at"; "keeper"; "name"; "schema"; "status"] (keys json |> List.sort String.compare);
  check string "response version" "masc.connector_check.v1" (member "schema" json |> to_string);
  let request = Yojson.Safe.from_string body in
  List.iter (fun field -> check bool field true (member field json = member field request)) ["name"; "keeper"];
  check string "verdict" expected (member "status" json |> to_string)

let targets () =
  List.iter (fun body -> check bool "refused" true (Option.is_none (Check.parse body)))
    ["{"; "{}"; {|{"name":"smtp"}|}; {|{"name":"discord","token":"mine"}|};
     {|{"name":"slack","name":"slack"}|}; {|{"name":"telegram","keeper":"other"}|};
     {|{"name":"slack","keeper":""}|}; {|{"name":"imessage","path":"/tmp/other"}|};
     {|{"name":"slack","keeper":"one","keeper":"two"}|}; {|{"name":"webhook","url":"https://example.org"}|}]

let discord () =
  let body = {|{"name":"discord"}|} in
  let reply f expected = expect {unused with discord=f} body expected in
  let bot = `Assoc ["id", `String "324"; "bot", `Bool true] in
  Env_config_discord.configure_connector Disabled;
  expect unused body "disabled";
  Env_config_discord.configure_connector (Invalid_configuration "sensitive setup detail");
  expect unused body "invalid_config";
  Env_config_discord.configure_connector Enabled;
  Env_config_discord.configure_file_token (Some "discord-fixture");
  Channel_gate_discord_state.record_ready ~bot_user_id:"324" ~bot_user_name:None ~guild_ids:[];
  reply (fun ~token -> check string "configured client" "discord-fixture" token; Ok bot) "verified";
  reply (fun ~token:_ -> Ok (`Assoc ["id", `String "324"])) "invalid_response";
  reply (fun ~token:_ -> Ok (`Assoc ["id", `String "333"; "bot", `Bool true])) "identity_mismatch";
  reply (fun ~token:_ -> Error (Discord_api {request_id="r";http_status=401;code=0})) "unauthorized";
  reply (fun ~token:_ -> Error (Http_status {request_id="r";code=403;body_bytes=100})) "forbidden";
  reply (fun ~token:_ -> Error (Network "private response")) "unavailable";
  reply (fun ~token:_ -> Env_config_discord.configure_file_token (Some "rotated"); Ok bot) "changed"

let telegram () =
  let body = {|{"name":"telegram"}|} in
  Env_config_telegram.configure_connector Enabled;
  Env_config_telegram.configure_file_token (Some "telegram-fixture");
  let state = Channel_gate_telegram_state.record_poll_ok in
  state ~bot_user_id:9797979797L ~next_offset:(Some 44L);
  let get status json =
    let post ~url ~body =
      check string "only getMe, never updates" "https://api.telegram.org/bottelegram-fixture/getMe" url;
      check string "no chat or update offset" "{}" body;
      Ok (status, json) in
    {unused with telegram=(fun bot -> Telegram_rest_client.get_me ~post bot ())} in
  let ok = get 200 {|{"ok":true,"result":{"id":9797979797,"first_name":"Only","is_bot":true}}|} in
  expect ok body "verified";
  expect (get 429 {|{"ok":false,"error_code":429,"description":"private"}|}) body "rate_limited";
  expect (get 429 {|{"detail":"busy"}|}) body "rate_limited";
  expect (get 503 {|{"detail":"busy"}|}) body "unavailable";
  expect (get 200 {|{"detail":"busy"}|}) body "invalid_response";
  expect (get 200 {|{"ok":true,"result":{"id":987,"is_bot":false,"first_name":"No"}}|}) body "invalid_response";
  state ~bot_user_id:777L ~next_offset:None;
  expect ok body "identity_mismatch";
  check bool "check never adopts remote identity" true
    (Channel_gate_telegram_state.current_bot_user_id () = Some 777L)

let slack () =
  let keeper_name = "delta" in
  let own = {|{"keeper":"delta","name":"slack"}|} and shared = {|{"name":"slack"}|} in
  Env_config_slack.configure_connector Enabled;
  Env_config_slack.configure_shared_file_tokens (Some ("app", "shared-bot"));
  Slack_apps.set_keeper_apps ~folder_problems:[] [keeper_name, Starting {bot_token="own-bot"}];
  let identity = {|{"ok":true,"user_id":"U2","bot_id":"B2","team_id":"T1"}|} in
  let answer token_expected body =
    {unused with slack=(fun ~token ->
       check string "only selected credential" token_expected token;
       Slack_rest_client.parse_auth_test_response ~status:200 ~headers:[] ~body)} in
  expect unused own "inactive";
  expect (answer "shared-bot" identity) shared "verified";
  expect (answer "shared-bot" {|{"error":"invalid_auth"}|}) shared "invalid_response";
  expect (answer "shared-bot" {|{"ok":"false","error":"invalid_auth"}|}) shared "invalid_response";
  expect (answer "shared-bot" {|{"ok":false,"error":"invalid_auth"}|}) shared "unauthorized";
  expect (answer "shared-bot" {|{"ok":false,"error":"ratelimited"}|}) shared "rate_limited";
  expect (answer "shared-bot" {|{"ok":true,"user_id":"U2","team_id":"T1"}|}) shared "invalid_response";
  let bot : Slack_app.bot_identity = {bot_user_id="U2";team_id="T1";bot_app_id="A2";bot_name=None;team_name=None} in
  check bool "dedicated app ready" true
    (Result.is_ok (Slack_apps.claim_keeper_hello ~keeper_name ~bot ~app_id:(Some "A2")));
  expect (answer "own-bot" identity) own "verified";
  expect (answer "own-bot" {|{"ok":true,"user_id":"U2","bot_id":"B2","team_id":"T9"}|}) own "identity_mismatch";
  let during =
    {unused with slack=(fun ~token:_ ->
       Slack_apps.remove_keeper_app ~keeper_name;
       Slack_rest_client.parse_auth_test_response ~status:200 ~headers:[] ~body:identity)} in
  expect during own "changed";
  expect unused own "inactive"

let local () =
  let body = {|{"name":"imessage"}|} in
  Env_config_imessage.configure_connector Disabled;
  expect unused body "disabled";
  Env_config_imessage.configure_connector Enabled;
  let db result = {unused with imessage=(fun ~db_path:_ -> result)} in
  expect (db (Ok ())) body "schema_ready";
  expect (db (Error (Db_missing "path"))) body "db_missing";
  expect (db (Error (Access_denied "path"))) body "db_denied";
  expect (db (Error (Query_failed "SQLite detail"))) body "db_unreadable"

let () =
  run "connector checks" [
    "operator", [test_case "closed targets" `Quick targets;
                 test_case "Discord bot and rotation" `Quick discord;
                 test_case "Telegram without polling" `Quick telegram;
                 test_case "Slack never switches apps" `Quick slack;
                 test_case "Messages local only" `Quick local]]
