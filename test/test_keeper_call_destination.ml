(* What a judge is told of the place a call leaves its words in (RFC
   a-turn-that-read-others-text-asks-before-acting-outward §3.7.1). Slack is asked
   with the Keeper's own app, and no app is open here when anybody looks, so nothing
   is sent. *)

open Alcotest
open Masc
module Audience = Slack_audience_laws
module Destination = Keeper_call_destination
module Discord = Channel_gate_discord_state
module Target = Keeper_outside_text_target

let json = testable Yojson.Safe.pp Yojson.Safe.equal
let at place facts = `Assoc (("place", `String place) :: facts)

let require = function
  | Ok value -> value
  | Error detail -> fail detail
;;

(* {1 From Slack's answer} *)

let told ?(owner = fun () -> fail "only a direct message can be with the owner") channel =
  let body =
    Yojson.Safe.to_string
      (`Assoc [ "ok", `Bool true; "channel", `Assoc (("id", `String "C1") :: channel) ])
  in
  match Slack_rest_client.parse_conversation_audience_response ~status:200 ~body with
  | Ok said -> Destination.to_yojson (Slack (Destination.slack_conversation ~owner said))
  | Error error -> failf "%a" Slack_rest_client.pp_error error
;;

let test_a_channel_says_who_is_in_it () =
  List.iter
    (fun (label, private_, group, shared, invited, kind, others) ->
       check json label
         (at
            "slack"
            [ "name", `String "code-review"
            ; "kind", `String kind
            ; "members", `Int 11
            ; "other_organizations", `Bool others
            ])
         (told
            [ "name", `String "code-review"
            ; "is_im", `Bool false
            ; "is_mpim", `Bool group
            ; "is_private", `Bool private_
            ; "is_ext_shared", `Bool shared
            ; "is_pending_ext_shared", `Bool invited
            ; "num_members", `Int 11
            ]))
    [ "a public channel", false, false, false, false, "public_channel", false
    ; "a private one", true, false, false, false, "private_channel", false
    ; "a message to several people", true, true, false, false, "group_message", false
    ; "a channel of two organizations", false, false, true, false, "public_channel", true
    ; "one that waits for the other", true, false, false, true, "private_channel", true
    ]
;;

(* Slack does not say whether a direct message crosses organizations, so the judge
   does not hear that it stays in one. *)
let test_a_direct_message_says_whose_it_is () =
  let direct = [ "is_im", `Bool true; "user", `String "U1" ] in
  let elsewhere = [ "is_ext_shared", `Bool true ] in
  List.iter
    (fun (label, owner, more, facts) ->
       check json label
         (at "slack" (("kind", `String "direct_message") :: facts))
         (told ~owner:(fun () -> owner) (direct @ more)))
    [ "the owner", Some "U1", [], [ "with_owner", `Bool true ]
    ; "somebody else", Some "U2", [], [ "with_owner", `Bool false ]
    ; "maybe the owner, whose account nobody knows", None, [], []
    ; ( "the owner's account in another organization"
      , Some "U1"
      , elsewhere
      , [ "other_organizations", `Bool true ] )
    ];
  check json "a message whose other side is not named"
    (at "slack" [ "kind", `String "direct_message" ])
    (told [ "is_im", `Bool true ]);
  check json "an answer without a fact" (at "slack" []) (told [])
;;

(* {1 From a call} *)

let keeper_name = "luna"

let with_keeper f =
  Eio_main.run
  @@ fun env ->
  Masc_test_deps.with_scratch_workspace ~fs:(Eio.Stdenv.fs env)
  @@ fun config ->
  let base_path = config.Workspace.base_path in
  let meta =
    Masc_test_deps.meta_of_json_fixture
      (`Assoc [ "name", `String keeper_name; "activation_mode", `String "manual" ])
    |> require
  in
  let (_ : Keeper_registry.registry_entry) =
    Keeper_registry.register_offline ~base_path keeper_name meta
  in
  Fun.protect
    ~finally:(fun () ->
      Slack_apps.set_keeper_apps ~folder_problems:[] [];
      Keeper_registry.For_testing.unregister ~base_path keeper_name)
    (fun () -> f config meta)
;;

(* The place of a call that waits for a review. The host has the call and the target
   it resolved, and looks later. *)
let look ?continuation config meta tool fields =
  let args = `Assoc fields in
  let descriptor =
    match Keeper_tool_descriptor.descriptors_for_internal tool with
    | descriptor :: _ -> descriptor
    | [] -> failf "there is no tool %s" tool
  in
  Target.resolve ~config ~meta ~continuation ~descriptor ~args
  |> require
  |> Target.place ~config ~meta ~continuation ~tool_name:tool ~input:args
;;

let check_place config meta label ?continuation expected tool fields =
  check (option json) label expected (look ?continuation config meta tool fields ())
;;

let document =
  [ "title", `String "Plan"
  ; "summary", `String "What comes next"
  ; "format", `String "markdown"
  ; "content", `String "# Plan\n\nFirst this.\n"
  ]
;;

let stored = function
  | Ok value -> value
  | Error error -> fail (Published_artifact_store.error_message error)
;;

let test_a_document_says_whether_its_link_is_open () =
  with_keeper (fun config meta ->
    let base_path = config.Workspace.base_path in
    let id =
      let request = Published_artifact.request_of_json (`Assoc document) |> require in
      let artifact, (_ : Published_artifact.revision) =
        Published_artifact_store.publish ~base_path ~author:keeper_name request |> stored
      in
      artifact.id
    in
    let publish = "keeper_artifact_publish" and draft = "keeper_artifact_draft" in
    let target =
      `Assoc [ "artifact_id", `String id; "generation", `String (Random_id.uuid_v7 ()) ]
    in
    let is label = check_place config meta label in
    let open_link yes = Some (at "document" [ "open_link", `Bool yes ]) in
    let stored_page =
      ("artifact", `String (String.make 64 'a')) :: List.remove_assoc "content" document
    in
    let new_versions label expected =
      let revises = [ "id", `String id; "expected_revision", `Int 1 ] in
      is (label ^ ": a new version") expected publish (revises @ document);
      is (label ^ ": a stored page as a new version") expected publish (revises @ stored_page);
      is (label ^ ": a draft made public") expected draft
        [ "action", `String "publish"; "target", target; "draft_revision", `Int 1 ]
    in
    is "a new document" (open_link false) publish document;
    is "a stored page as a new document" (open_link false) publish stored_page;
    new_versions "a document nobody shared" (open_link false);
    check bool "it is shared now" true
      (Published_artifact_store.set_shared ~base_path ~id ~shared:true |> stored);
    new_versions "a shared document" (open_link true);
    is "another new document" (open_link false) publish document;
    is "a draft that is only read" None draft [ "action", `String "read"; "target", target ];
    let root =
      Filename.concat
        (Common.masc_dir_from_base_path ~base_path)
        Published_artifact_store.dirname
    in
    Fs_compat.save_file (Filename.concat root (id ^ ".share")) "no record";
    new_versions "sharing that cannot be read" (Some (at "document" [])))
;;

let test_discord_says_the_names_that_the_host_saw () =
  with_keeper (fun config meta ->
    let channel = "100000000000000001" and thread = "100000000000000002" in
    let server = "100000000000000009" in
    let (_ : Yojson.Safe.t) =
      Discord.bind ~channel_id:channel ~keeper_name ~actor_name:"operator" |> require
    in
    let is label = check_place config meta label in
    let starts_a_thread label expected =
      is label expected "keeper_surface_start_thread"
        [ "channel_id", `String channel
        ; "message_id", `String "400000000000000001"
        ; "name", `String "The plan"
        ]
    in
    starts_a_thread "a channel without a name" (Some (at "discord" []));
    (match Discord.register_channel_guild ~channel_id:channel ~guild_id:server with
     | Ok () -> ()
     | Error error -> fail (Channel_gate_discord_guild_registry.error_to_string error));
    let named scope id name =
      Keeper_connector_names.remember
        ~base_dir:config.Workspace.base_path
        ~connector:"discord"
        ~scope
        ~id
        ~name
        ()
    in
    named Keeper_connector_names.Server server "Desk";
    named Keeper_connector_names.Channel channel "dev-review";
    let the_channel = Some (at "discord" [ "server", `String "Desk"; "name", `String "dev-review" ]) in
    starts_a_thread "a thread that starts in the channel" the_channel;
    Discord.register_thread ~thread_id:thread ~parent_channel_id:channel;
    Fun.protect
      ~finally:(fun () -> Discord.unregister_thread ~thread_id:thread)
      (fun () ->
         is "a post in a thread of the channel" the_channel "keeper_surface_post"
           [ "surface", `String "discord"
           ; "channel_id", `String thread
           ; "content", `String "Done."
           ]))
;;

let question =
  let choice label = `Assoc [ "label", `String label ] in
  [ ( "questions"
    , `List
        [ `Assoc
            [ "header", `String "Lunch"
            ; "prompt", `String "Lunch now?"
            ; "mode", `String "single"
            ; "choices", `List [ choice "yes"; choice "no" ]
            ]
        ] )
  ]
;;

let test_a_question_goes_where_its_answer_comes_back () =
  with_keeper (fun config meta ->
    let is label = check_place config meta label in
    let dashboard = Keeper_continuation_channel.dashboard ~thread_id:"t1" |> require in
    let discord =
      Keeper_continuation_channel.discord ~guild_id:(Some "10") ~channel_id:"20"
        ~parent_channel_id:None ~thread_id:None ~user_id:"30" ()
      |> require
    in
    is "asked in Discord" ~continuation:discord (Some (at "discord" [])) "masc_ask" question;
    is "asked on the dashboard" ~continuation:dashboard (Some (at "masc" [])) "masc_ask" question;
    is "a post to the dashboard" ~continuation:discord (Some (at "masc" []))
      "keeper_surface_post"
      [ "surface", `String "dashboard"; "content", `String "Done." ];
    is "a call that leaves no words" ~continuation:discord None "keeper_context_status" [])
;;

let test_speech_is_heard_where_the_settings_let_it_play () =
  with_keeper (fun config meta ->
    let words = [ "message", `String "Good morning." ] in
    let with_settings label expected lines =
      let base_path = config.Workspace.base_path in
      let folder = Config_dir_resolver.base_path_config_root ~cwd:base_path base_path in
      Fs_compat.mkdir_p folder;
      Fs_compat.save_file
        (Filename.concat folder Config_dir_resolver.runtime_toml_filename)
        (String.concat "\n" (List.concat lines));
      Config_dir_resolver.reset ();
      check_place config meta label expected "keeper_voice_speak" words
    in
    let heard = Some (at "speakers" []) and kept = Some (at "masc" []) in
    let speech = [ "[voice.tts]"; {|default_model = "m"|}; {|default_voice = "v"|} ] in
    let endpoint kind address =
      [ "[[voice.tts.endpoints]]"; Printf.sprintf "id = %S" kind; Printf.sprintf "kind = %S" kind
      ; address
      ]
    in
    let makes_a_clip = endpoint "openai_compat" {|base_url = "http://127.0.0.1:1/v1"|} in
    let voice_server = endpoint "voice_mcp" {|mcp_url = "http://127.0.0.1:1/mcp"|} in
    let plays_for keepers =
      [ "[voice.local_playback]"; "enabled = true"; Printf.sprintf "agents = [%s]" keepers ]
    in
    with_settings "nobody lets it play" kept [ speech; makes_a_clip ];
    with_settings "the host plays every Keeper" heard [ speech; makes_a_clip; plays_for "" ];
    with_settings "the host plays this Keeper" heard
      [ speech; makes_a_clip; plays_for (Printf.sprintf "%S" keeper_name) ];
    with_settings "the host plays another Keeper" kept
      [ speech; makes_a_clip; plays_for {|"somebody-else"|} ];
    with_settings "a voice server may play it" heard [ speech; makes_a_clip; voice_server ];
    with_settings "the voice server is off" kept
      [ speech; makes_a_clip; voice_server; [ "enabled = false" ] ];
    with_settings "settings that cannot be read" None [ [ "[voice]"; "tts = 1" ] ];
    check_place config meta "a clip that is not played" None "keeper_voice_clip" words)
;;

(* The judge decides as for any place that the host knows nothing about. The warning
   also shows that both calls would have asked Slack. *)
let test_slack_that_cannot_be_asked_tells_no_place () =
  with_keeper (fun config meta ->
    let bot : Slack_app.bot_identity =
      { bot_user_id = "UBOT"
      ; team_id = "T1"
      ; bot_app_id = "A1"
      ; bot_name = None
      ; team_name = None
      }
    in
    Slack_apps.set_keeper_apps ~folder_problems:[]
      [ keeper_name, Slack_apps.Starting { bot_token = "test-bot-token" } ];
    (match Slack_apps.claim_keeper_hello ~keeper_name ~bot ~app_id:(Some bot.bot_app_id) with
     | Ok () -> ()
     | Error _ -> fail "the test app did not open");
    let continuation =
      Keeper_continuation_channel.slack ~sender_team_id:(Some "T1") ~team_id:(Some "T1")
        ~channel_id:"C1" ~thread_ts:None ~user_id:"U1"
      |> require
    in
    let looks =
      [ "a post", look ~continuation config meta "keeper_surface_post"
          [ "surface", `String "slack"; "content", `String "Done." ]
      ; "a question", look ~continuation config meta "masc_ask" question
      ]
    in
    (* The app closes while the call waits. With an open one, a look would ask Slack. *)
    Slack_apps.set_keeper_apps ~folder_problems:[] [];
    List.iter
      (fun (label, look) ->
         let newest = (Log.Ring.bounds ()).total - 1 in
         check (option json) (label ^ ": the judge is told no place") None (look ());
         let warnings =
           Log.Ring.recent ~min_level:(Log.level_to_int Log.Warn) ~since_seq:newest ()
         in
         check bool (label ^ ": the operator can read why") true
           (List.exists
              (fun (entry : Log.Ring.entry) ->
                 Option.equal String.equal entry.keeper_name (Some keeper_name))
              warnings))
      looks)
;;

(* {1 To the judge} *)

(* A place or a kind of conversation that joins the types does not compile here until
   it is in the chain, so the judge reads no name that its text leaves out. *)
let test_the_text_explains_every_name () =
  Prompt_registry.set_markdown_dir (Masc_test_deps.source_path "config/prompts");
  let text = Prompt_registry.get_prompt Prompt_names.judge_destination in
  let conversation kind =
    Destination.Slack
      { name = Some "n"
      ; kind = Some kind
      ; members = Some 2
      ; other_organizations = Some true
      ; with_owner = Some true
      }
  in
  let after : Destination.t -> Destination.t option = function
    | Masc -> Some Speakers
    | Speakers -> Some (Document { open_link = Some true })
    | Document _ -> Some (conversation Audience.Direct_message)
    | Slack { kind = Some Audience.Direct_message; _ } -> Some (conversation Group_message)
    | Slack { kind = Some Audience.Group_message; _ } -> Some (conversation Private_channel)
    | Slack { kind = Some Audience.Private_channel; _ } -> Some (conversation Public_channel)
    | Slack { kind = Some Audience.Public_channel | None; _ } ->
      Some (Discord { server = Some "s"; name = Some "n" })
    | Discord _ -> None
  in
  let rec from place = place :: Option.fold ~none:[] ~some:from (after place) in
  let words place =
    let facts = Yojson.Safe.Util.to_assoc (Destination.to_yojson place) in
    let named = List.filter_map Yojson.Safe.Util.to_string_option in
    let keys =
      (* These two are names of people's own, and say so. *)
      List.filter (fun key -> not (List.mem key [ "name"; "server" ])) (List.map fst facts)
    in
    keys @ named (List.filter_map (fun key -> List.assoc_opt key facts) [ "place"; "kind" ])
  in
  List.iter
    (fun word ->
       check bool ("the text explains " ^ word) true
         (String_util.contains_substring text ("`" ^ word ^ "`")))
    (List.sort_uniq String.compare
       (Keeper_gate.destination_key :: List.concat_map words (from Destination.Masc)))
;;

let () =
  run
    "Keeper call destination"
    [ ( "from Slack's answer"
      , [ test_case "a channel says who is in it" `Quick test_a_channel_says_who_is_in_it
        ; test_case "a direct message says whose it is" `Quick
            test_a_direct_message_says_whose_it_is
        ] )
    ; ( "from a call"
      , [ test_case "a document says whether its link is open" `Quick
            test_a_document_says_whether_its_link_is_open
        ; test_case "Discord says the names that the host saw" `Quick
            test_discord_says_the_names_that_the_host_saw
        ; test_case "a question goes where its answer comes back" `Quick
            test_a_question_goes_where_its_answer_comes_back
        ; test_case "speech is heard where the settings let it play" `Quick
            test_speech_is_heard_where_the_settings_let_it_play
        ; test_case "Slack that cannot be asked tells no place" `Quick
            test_slack_that_cannot_be_asked_tells_no_place
        ] )
    ; ( "to the judge"
      , [ test_case "the text explains every name" `Quick test_the_text_explains_every_name ] )
    ]
;;
