(* What the store promises: a name seen once comes back, the newest one wins,
   and an empty answer is never recorded as an answer. *)

open Alcotest
module Names = Masc.Keeper_connector_names

let with_temp_base f =
  let base_path =
    Filename.concat (Filename.get_temp_dir_name ())
      (Printf.sprintf "masc-connector-people-%d-%f" (Unix.getpid ())
         (Unix.gettimeofday ()))
  in
  Unix.mkdir base_path 0o755;
  Fun.protect
    ~finally:(fun () ->
      try Fs_compat.remove_tree base_path with _ -> ())
    (fun () -> f base_path)

let test_a_name_comes_back () =
  with_temp_base @@ fun base_dir ->
  Names.remember ~base_dir ~connector:"slack" ~scope:Names.Person ~id:"U1" ~name:"Vincent" ();
  check (option string) "the name it was told" (Some "Vincent")
    (Names.recall ~base_dir ~connector:"slack" ~scope:Names.Person ~id:"U1")

let test_an_unseen_id_says_nothing () =
  with_temp_base @@ fun base_dir ->
  Names.remember ~base_dir ~connector:"slack" ~scope:Names.Person ~id:"U1" ~name:"Vincent" ();
  check (option string) "someone else is not Vincent" None
    (Names.recall ~base_dir ~connector:"slack" ~scope:Names.Person ~id:"U2")

(* Connectors do not share an id space, and a Discord snowflake could collide
   with nothing in Slack -- but the store must not be the reason they could. *)
let test_connectors_do_not_share_names () =
  with_temp_base @@ fun base_dir ->
  Names.remember ~base_dir ~connector:"slack" ~scope:Names.Person ~id:"U1" ~name:"Vincent" ();
  check (option string) "discord does not read slack's answer" None
    (Names.recall ~base_dir ~connector:"discord" ~scope:Names.Person ~id:"U1")

(* Someone renames themselves. The newest answer is the one to speak. *)
let test_the_newest_name_wins () =
  with_temp_base @@ fun base_dir ->
  Names.remember ~base_dir ~connector:"slack" ~scope:Names.Person ~id:"U1" ~name:"Vincent" ();
  Names.remember ~base_dir ~connector:"slack" ~scope:Names.Person ~id:"U1" ~name:"Vince" ();
  check (option string) "the rename is what comes back" (Some "Vince")
    (Names.recall ~base_dir ~connector:"slack" ~scope:Names.Person ~id:"U1")

let test_repeating_a_name_does_not_grow_the_log () =
  with_temp_base @@ fun base_dir ->
  Names.remember ~base_dir ~connector:"slack" ~scope:Names.Person ~id:"U1"
    ~name:"Vincent" ();
  Names.remember ~base_dir ~connector:"slack" ~scope:Names.Person ~id:"U1"
    ~name:"Vincent" ();
  let path =
    Filename.concat base_dir ".masc/connector_names/slack-people.jsonl"
  in
  let rows =
    Fs_compat.load_file path
    |> String.split_on_char '\n'
    |> List.filter (fun line -> String.trim line <> "")
  in
  check int "one durable row for one observed name" 1 (List.length rows)

(* An empty name is the absence this store exists to answer. Recording it
   would let a blank overwrite a name and then be spoken as one. *)
let test_a_blank_is_not_an_answer () =
  with_temp_base @@ fun base_dir ->
  Names.remember ~base_dir ~connector:"slack" ~scope:Names.Person ~id:"U1" ~name:"Vincent" ();
  Names.remember ~base_dir ~connector:"slack" ~scope:Names.Person ~id:"U1" ~name:"  " ();
  check (option string) "the blank did not overwrite the name" (Some "Vincent")
    (Names.recall ~base_dir ~connector:"slack" ~scope:Names.Person ~id:"U1");
  Names.remember ~base_dir ~connector:"slack" ~scope:Names.Person ~id:"  " ~name:"Nobody" ();
  check (option string) "a blank id records nothing" None
    (Names.recall ~base_dir ~connector:"slack" ~scope:Names.Person ~id:"  ")

(* People and channels share the store and must not share an id space. A
   Slack channel and a Slack user could in principle be told apart by their
   prefix; the store must not be the reason they could not. *)
let test_people_and_channels_do_not_collide () =
  with_temp_base @@ fun base_dir ->
  Names.remember ~base_dir ~connector:"slack" ~scope:Names.Person ~id:"X1"
    ~name:"Vincent" ();
  Names.remember ~base_dir ~connector:"slack" ~scope:Names.Channel ~id:"X1"
    ~name:"kinossam-dev" ();
  check (option string) "the person keeps their name" (Some "Vincent")
    (Names.recall ~base_dir ~connector:"slack" ~scope:Names.Person ~id:"X1");
  check (option string) "and the channel keeps its own" (Some "kinossam-dev")
    (Names.recall ~base_dir ~connector:"slack" ~scope:Names.Channel ~id:"X1")

let test_servers_have_their_own_id_space () =
  with_temp_base @@ fun base_dir ->
  Names.remember ~base_dir ~connector:"discord" ~scope:Names.Server ~id:"X1"
    ~name:"MASC Lab" ();
  Names.remember ~base_dir ~connector:"discord" ~scope:Names.Channel ~id:"X1"
    ~name:"general" ();
  check (option string) "server name" (Some "MASC Lab")
    (Names.recall ~base_dir ~connector:"discord" ~scope:Names.Server ~id:"X1");
  check (option string) "channel name" (Some "general")
    (Names.recall ~base_dir ~connector:"discord" ~scope:Names.Channel ~id:"X1")

let test_entries_project_latest_names_in_id_order () =
  with_temp_base @@ fun base_dir ->
  Names.remember ~base_dir ~connector:"slack" ~scope:Names.Person ~id:"U2"
    ~name:"Second" ();
  Names.remember ~base_dir ~connector:"slack" ~scope:Names.Person ~id:"U1"
    ~name:"First" ();
  Names.remember ~base_dir ~connector:"slack" ~scope:Names.Person ~id:"U2"
    ~name:"Renamed" ();
  check (list (pair string string)) "latest sorted projection"
    [ ("U1", "First"); ("U2", "Renamed") ]
    (Names.entries ~base_dir ~connector:"slack" ~scope:Names.Person)

let test_slack_directory_cursor_keeps_the_workspace () =
  with_temp_base @@ fun base_dir ->
  let entries () = Names.entries ~base_dir ~connector:"slack" ~scope:Names.Channel in
  let page after_id = Names.page (entries ()) ~after_id ~limit:1 in
  let take after_id =
    let page = page after_id in
    match page.mappings with
    | [ id, name ] ->
      check (option string) "cursor preserves the directory key" (Some id) page.next_after_id;
      Yojson.Safe.from_string id, name, page
    | _ -> fail "expected one Slack directory mapping"
  in
  let channel = "C01" in
  Names.remember_slack_channels ~base_dir ~team_id:"T02" [ channel, "design" ];
  Names.remember_slack_channels ~base_dir ~team_id:"T01" [ channel, "general" ];
  let key, name, first = take None in
  check bool "first key identifies both coordinates" true
    (key = `List [ `String "T01"; `String channel ]);
  check string "first workspace" "general" name;
  check bool "a second workspace awaits" true first.has_more;
  Names.remember_slack_channels ~base_dir ~team_id:"T01" [ channel, "renamed" ];
  let key, name, second = take first.next_after_id in
  check bool "the cursor reaches the other workspace after a rename" true
    (key = `List [ `String "T02"; `String channel ]);
  check string "second workspace" "design" name;
  check bool "one mapping per workspace and channel" false second.has_more;
  check (list (pair string string)) "cursor exhausted" [] (page second.next_after_id).mappings

let test_slack_people_keep_their_workspace () =
  with_temp_base @@ fun base_dir ->
  let name base_dir team_id = Names.slack_person_name ~base_dir ~team_id ~user_id:"U1" in
  let home = Some "T1" and other = Some "T2" in
  Names.remember ~base_dir ~connector:"slack" ~scope:Names.Person ~id:"U1" ~name:"legacy" ();
  check (option string) "unscoped historic rows are not evidence" None (name base_dir home None);
  check (option string) "home name" (Some "Ada") (name base_dir home (Some "Ada"));
  check (option string) "another workspace cannot borrow it" None (name base_dir other None);
  check (option string) "a live name needs no stored fallback" (Some "Guest")
    (name base_dir None (Some "Guest"));
  check (option string) "the other name has its own row" (Some "Lee") (name base_dir other (Some "Lee"));
  check (option string) "rename only at home" (Some "Ada K") (name base_dir home (Some "Ada K"));
  check (option string) "no bare writes" (Some "legacy")
    (Names.recall ~base_dir ~connector:"slack" ~scope:Names.Person ~id:"U1");
  (* A fresh base has no process-local directory entry. Load only the
     append-only rows to check both coordinates across a cold read. *)
  let path base_dir = Names.path ~base_dir ~connector:"slack" ~scope:Names.Person in
  let cold = Filename.concat base_dir "cold" in
  Fs_compat.mkdir_p (Filename.dirname (path cold));
  Fs_compat.save_file (path cold) (Fs_compat.load_file (path base_dir));
  check (option string) "home after a cold load" (Some "Ada K") (name cold home None);
  check (option string) "other after a cold load" (Some "Lee") (name cold other None);
  List.iter (fun team ->
    check (option string) "unknown workspace stays unknown" None (name cold team None))
    [ None; Some ""; Some " T1"; Some "T3" ]

let test_sanitize_display_name () =
  check (option string) "strips ANSI CSI/OSC and C0/C1/bidi while keeping Hangul/emoji"
    (Some "연구실 🚀 ops")
    (Names.sanitize_display_name
       " \x1b[31m연구실\x1b[0m \x1b]0;evil\x07\x00🚀\u{202E} ops\r\n\x7f ");
  check (option string) "control-only name becomes None"
    None
    (Names.sanitize_display_name "\x1b[31m\x00\x1f\r\n\t \u{202E}")

let test_chat_projection_enriches_connector_locations () =
  with_temp_base @@ fun base_dir ->
  Names.remember ~base_dir ~connector:"discord" ~scope:Names.Server ~id:"100"
    ~name:"\x1b[31m연구실\n" ();
  Names.remember ~base_dir ~connector:"discord" ~scope:Names.Channel ~id:"200"
    ~name:"general" ();
  Names.remember ~base_dir ~connector:"discord" ~scope:Names.Channel ~id:"201"
    ~name:"\x1b[31m\x00" ();
  Names.remember ~base_dir ~connector:"slack" ~scope:Names.Server ~id:"T1"
    ~name:"Acme" ();
  Names.remember ~base_dir ~connector:"slack" ~scope:Names.Channel ~id:"C1"
    ~name:"old-unscoped-name" ();
  Names.remember_slack_channels ~base_dir ~team_id:"T1" [ "C1", "ops" ];
  Names.remember_slack_channels ~base_dir ~team_id:"T2" [ "C1", "design\x07" ];
  Names.remember ~base_dir ~connector:"telegram" ~scope:Names.Channel ~id:"-100999"
    ~name:"운영팀 그룹" ();
  let field k = function
    | `Assoc fs -> List.assoc_opt k fs
    | _ -> None
  in
  let proj s = Masc.Keeper_chat_projection.surface_to_projected_json ~base_dir s in
  (* Discord persisted row without stored channel_name resolves both guild & channel *)
  let d_full =
    proj
      (Masc.Surface_ref.Discord
         { guild_id = Some "100"; channel_id = "200"; channel_name = None
         ; parent_channel_id = None; thread_id = None })
  in
  check bool "discord server_name sanitized" true
    (field "server_name" d_full = Some (`String "연구실"));
  check bool "discord channel_name recalled" true
    (field "channel_name" d_full = Some (`String "general"));
  (* Stored channel_name takes precedence after sanitizing *)
  let d_stored =
    proj
      (Masc.Surface_ref.Discord
         { guild_id = Some "100"; channel_id = "200"
         ; channel_name = Some "  live-room\x07 "
         ; parent_channel_id = None; thread_id = None })
  in
  check bool "stored channel_name wins and strips controls" true
    (field "channel_name" d_stored = Some (`String "live-room"));
  (* Control-only cached name and unknown guild are omitted honestly *)
  let d_unknown =
    proj
      (Masc.Surface_ref.Discord
         { guild_id = None; channel_id = "201"; channel_name = None
         ; parent_channel_id = None; thread_id = None })
  in
  check bool "DM omits server_name" true (field "server_name" d_unknown = None);
  check bool "control-only channel_name omitted" true
    (field "channel_name" d_unknown = None);
  let slack team_id channel_name =
    proj (Masc.Surface_ref.Slack { team_id; channel_id = "C1"; channel_name; thread_ts = None })
  in
  let s_full = slack (Some "T1") None in
  check bool "slack server_name" true (field "server_name" s_full = Some (`String "Acme"));
  check bool "slack channel_name" true (field "channel_name" s_full = Some (`String "ops"));
  check bool "the same channel id in a different workspace" true
    (field "channel_name" (slack (Some "T2") None) = Some (`String "design"));
  check bool "the label recorded with the message wins" true
    (field "channel_name" (slack (Some "T2") (Some "original")) = Some (`String "original"));
  List.iter
    (fun team_id ->
       check bool "a bare id cannot fill in missing workspace evidence" true
         (field "channel_name" (slack team_id None) = None))
    [ None; Some ""; Some " "; Some " T1"; Some "T2 "; Some "T3" ];
  let gate address =
    proj (Masc.Surface_ref.Gate { label = "slack"; address = ("channel_id", "C1") :: address })
    |> field "channel_name"
  in
  check bool "generic Slack surfaces also require a workspace" true (gate [] = None);
  check bool "generic Slack surfaces use the same workspace key" true
    (gate [ "team_id", "T2" ] = Some (`String "design"));
  (* Telegram Gate resolves chat_id -> server_name *)
  let tg_surface =
    Masc.Keeper_telegram_coordinates.surface ~bot_user_id:777L ~chat_id:(-100999L)
      ~message_thread_id:None ~direct_messages_topic_id:None ~reply_to_message_id:None
  in
  let tg_proj = proj tg_surface in
  check bool "telegram group projected as server_name" true
    (field "server_name" tg_proj = Some (`String "운영팀 그룹"));
  check bool "telegram omits channel_name" true (field "channel_name" tg_proj = None);
  (* Backwards compatibility: Surface_ref.of_json still parses projected Discord/Slack/Telegram *)
  check bool "discord roundtrip compatible" true (Result.is_ok (Masc.Surface_ref.of_json d_full));
  check bool "slack roundtrip compatible" true (Result.is_ok (Masc.Surface_ref.of_json s_full));
  check bool "telegram roundtrip compatible" true (Result.is_ok (Masc.Surface_ref.of_json tg_proj))

let () =
  run "connector names"
    [ ( "recall"
      , [ test_case "a name comes back" `Quick test_a_name_comes_back
        ; test_case "an unseen id says nothing" `Quick
            test_an_unseen_id_says_nothing
        ; test_case "connectors do not share names" `Quick
            test_connectors_do_not_share_names
        ; test_case "the newest name wins" `Quick test_the_newest_name_wins
        ; test_case "repeating a name does not grow the log" `Quick
            test_repeating_a_name_does_not_grow_the_log
        ; test_case "a blank is not an answer" `Quick
            test_a_blank_is_not_an_answer
        ; test_case "people and channels do not collide" `Quick
            test_people_and_channels_do_not_collide
        ; test_case "servers have their own id space" `Quick
            test_servers_have_their_own_id_space
        ; test_case "entries expose latest names in ID order" `Quick
            test_entries_project_latest_names_in_id_order
        ; test_case "Slack pagination keeps each workspace's key" `Quick
            test_slack_directory_cursor_keeps_the_workspace
        ; test_case "Slack people use their home workspace across cold loads" `Quick
            test_slack_people_keep_their_workspace
        ; test_case "sanitize_display_name" `Quick
            test_sanitize_display_name
        ; test_case "chat projection enriches connector locations" `Quick
            test_chat_projection_enriches_connector_locations
        ] )
    ]
