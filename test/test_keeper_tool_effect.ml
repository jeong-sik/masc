(* RFC a-turn-that-read-others-text-asks-before-acting-outward §3.4, layer 1:
   a tool call names what it does and whose text its result brings in. *)

open Masc

module E = Keeper_tool_effect
module V = Keeper_tool_effect_vocabulary
module L = Outside_text_laws
module Sandbox = Keeper_types_profile_sandbox

let kind = function
  | L.Within -> "within"
  | L.Answers_here -> "answers_here"
  | L.Posts_elsewhere -> "posts_elsewhere"
  | L.Hands_off -> "hands_off"
  | L.Persists -> "persists"
  | L.Writes_outside -> "writes_outside"
  | L.Sends_to_network -> "sends_to_network"
  | L.Runs_code -> "runs_code"

let writer = function
  | L.Workspace -> "workspace"
  | L.Unknown_writer -> "unknown"
  | L.Slack_account _ | L.Discord_account _ | L.Masc_person _ | L.Operator_console
  | L.Bot_app _ | L.Web_domain _ | L.Addon_output _ -> "named"

let show = function
  | E.Unresolved -> "unresolved"
  | E.Known { effect_kind; writers } ->
    let effect_kind =
      match effect_kind with
      | E.Before_call k -> kind k
      | E.At_handler -> "at_handler"
    in
    let writers =
      match writers with
      | E.Before_call ws -> "[" ^ String.concat "," (List.map writer ws) ^ "]"
      | E.At_handler -> "at_handler"
    in
    effect_kind ^ " " ^ writers

let check expected actual = Alcotest.(check string) expected expected (show actual)

let descriptor internal =
  match Keeper_tool_descriptor.descriptors_for_internal internal with
  | d :: _ -> d
  | [] -> Alcotest.failf "no descriptor for %s" internal

let test_command_result_follows_network_mode () =
  let execute = descriptor "tool_execute" in
  let check_source profile mode =
    let open Sandbox in
    let expected =
      match profile, mode with
      | (Docker | Micro_vm), Network_none -> [L.Workspace]
      | (Docker | Micro_vm), (Network_inherit | Network_policy)
      | Remote_ssh, (Network_none | Network_inherit | Network_policy) -> [L.Unknown_writer]
    in
    let actual = E.of_call ~sandbox:(profile, mode) execute (`Assoc []) in
    Alcotest.(check bool)
      (sandbox_profile_to_string profile ^ " / " ^ network_mode_to_string mode)
      true
      (actual = E.Known { effect_kind = E.Before_call L.Runs_code; writers = E.Before_call expected })
  in
  List.iter
    (fun profile -> List.iter (check_source profile) Sandbox.all_network_modes)
    Sandbox.all_sandbox_profiles

(* The store keeps no writer of a result, so a command that reads one brings
   in anyone's text, offline too. *)
let test_a_piped_result_is_not_the_workspaces () =
  let execute fields =
    E.of_call ~sandbox:Sandbox.(Docker, Network_none) (descriptor "tool_execute")
      (`Assoc (("argv", `List [ `String "wc" ]) :: fields))
  in
  check "runs_code [workspace]" (execute []);
  check "runs_code [workspace,unknown]"
    (execute [ "stdin_result", `String (String.make 64 'a') ])

(* A name or a file is read as Grep reads. Only a question starts a language
   server, which may run the project's code. *)
let test_only_a_question_runs_code () =
  let code_query fields =
    E.of_call ~sandbox:Sandbox.(Micro_vm, Network_none) (descriptor "keeper_code_query") (`Assoc fields)
  in
  let symbol = "symbol", `String "alpha" in
  check "within [workspace]" (code_query [ symbol ]);
  check "within [workspace]" (code_query [ "path", `String "a.ml" ]);
  check "runs_code [workspace]"
    (code_query [ symbol; "question", `String "hover"; "path", `String "a.ml"; "line", `Int 1 ])

(* The answer quotes the document, and the store keeps no writer of a file. *)
let test_a_published_file_is_not_the_keepers () =
  let publish document =
    E.of_call ~sandbox:Sandbox.(Docker, Network_none) (descriptor "keeper_artifact_publish")
      (`Assoc [ document ])
  in
  check "posts_elsewhere []" (publish ("content", `String "# 보고서"));
  check "posts_elsewhere [unknown]" (publish ("artifact", `String (String.make 64 'a')))

(* Who wrote what an Add-on relays is not known; which Add-on relayed it is. *)
let test_an_exported_tool_names_its_addon () =
  let export =
    Lane_addon_tool_export.create
      ~owner:(Lane_addon_tool_export.create_owner ~installation_id:"inbox" ~package_id:"inbox"
        ~instance_id:"inbox-1")
      ~tool:(Mcp_protocol.Mcp_types.make_tool ~name:"inbox_read" ())
  in
  let actual =
    E.of_call ~sandbox:Sandbox.(Docker, Network_none)
      (Keeper_lane_addon_descriptor.create export) (`Assoc [])
  in
  Alcotest.(check bool) "the installation and the tool beside an unknown writer" true
    (actual
     = E.Known
         { effect_kind = E.Before_call L.Writes_outside
         ; writers = E.Before_call [ L.Unknown_writer; L.Addon_output ("inbox", "inbox_read") ]
         })

let test_a_named_read_keeps_its_writers () =
  let export =
    Lane_addon_tool_export.create
      ~owner:
        (Lane_addon_tool_export.naming_reads
           (Lane_addon_tool_export.create_owner ~installation_id:"inbox" ~package_id:"inbox"
             ~instance_id:"inbox-1")
           ~operator_owned:true ~read_tools:[ "inbox_read" ])
      ~tool:(Mcp_protocol.Mcp_types.make_tool ~name:"inbox_read" ())
  in
  let actual =
    E.of_call ~sandbox:Sandbox.(Docker, Network_none)
      (Keeper_lane_addon_descriptor.create export) (`Assoc [])
  in
  Alcotest.(check bool) "a read brings in the same writers" true
    (actual
     = E.Known
         { effect_kind = E.Before_call L.Within
         ; writers = E.Before_call [ L.Unknown_writer; L.Addon_output ("inbox", "inbox_read") ]
         })

let test_a_dispatch_reads_its_vocabulary () =
  let keeper name = descriptor (Keeper_tool_name.to_string name) in
  let call d = E.of_call ~sandbox:Sandbox.(Docker, Network_none) d (`Assoc []) in
  check "hands_off []" (call (keeper Keeper_tool_name.Keeper_delegate));
  check "within []" (call (keeper Keeper_tool_name.Keeper_list));
  check "within [unknown]" (call (keeper Keeper_tool_name.Keeper_delegate_status));
  let listed = keeper Keeper_tool_name.Keeper_list in
  check "unresolved"
    (call { listed with Keeper_tool_descriptor.internal_name = "masc_keeper_not_a_tool" })

(* The kind stated before a call runs. What only the handler can place, and
   what the vocabulary does not have, is treated as writing outside. *)
let test_the_kind_before_a_call () =
  let same expected actual = Alcotest.(check string) expected expected (kind (V.kind actual)) in
  same "persists" (V.keeper (Keeper_tool_name.to_string Keeper_tool_name.Keeper_clear));
  same "writes_outside" (E.of_call ~sandbox:Sandbox.(Docker, Network_none)
                           (descriptor "keeper_surface_post") (`Assoc []));
  same "writes_outside" (V.keeper "masc_keeper_not_a_tool")

let slack ~thread =
  match
    Keeper_continuation_channel.slack ~sender_team_id:(Some "T1") ~team_id:(Some "T1")
      ~channel_id:"C1" ~thread_ts:thread ~user_id:"U1"
  with
  | Ok channel -> channel
  | Error message -> Alcotest.fail message

let to_slack ~channel ~thread =
  Keeper_surface_post.To_slack { channel_id = channel; thread_ts = thread; blocks = None }

let test_a_post_answers_only_its_own_conversation () =
  let lands ~continuation target = kind (E.post_effect ~continuation target) in
  let here = Some (slack ~thread:(Some "1.0")) in
  let same expected actual = Alcotest.(check string) expected expected actual in
  same "answers_here" (lands ~continuation:here (to_slack ~channel:"C1" ~thread:(Some "1.0")));
  same "posts_elsewhere" (lands ~continuation:here (to_slack ~channel:"C1" ~thread:None));
  same "posts_elsewhere" (lands ~continuation:here (to_slack ~channel:"C2" ~thread:(Some "1.0")));
  same "posts_elsewhere" (lands ~continuation:None (to_slack ~channel:"C1" ~thread:(Some "1.0")));
  same "posts_elsewhere" (lands ~continuation:here Keeper_surface_post.To_dashboard);
  let dashboard =
    match Keeper_continuation_channel.dashboard ~thread_id:"t1" with
    | Ok channel -> Some channel
    | Error message -> Alcotest.fail message
  in
  same "answers_here" (lands ~continuation:dashboard Keeper_surface_post.To_dashboard);
  let own_queue =
    match Keeper_continuation_channel.keeper ~keeper_name:"k1" with
    | Ok channel -> channel
    | Error message -> Alcotest.fail message
  in
  let asks ~continuation asked = kind (E.ask_effect ~continuation ~asked) in
  same "answers_here" (asks ~continuation:here (slack ~thread:(Some "1.0")));
  same "posts_elsewhere" (asks ~continuation:dashboard own_queue)

let test_an_input_decides_the_kind () =
  let json fields = `Assoc fields in
  check "posts_elsewhere []"
    (V.peer_artifact
       (json [ "action", `String "to_storage"; "storage", `String "team"; "path", `String "out/a.txt" ]));
  check "persists []"
    (V.peer_artifact (json [ "action", `String "to_host"; "path", `String "out/a.txt" ]));
  check "unresolved" (V.peer_artifact (json [ "action", `String "to_somewhere" ]));
  check "sends_to_network at_handler"
    (V.browser_act (json [ "action", `String "open_tab"; "url", `String "https://example.com" ]));
  check "writes_outside at_handler"
    (V.browser_act (json [ "action", `String "close_tab"; "tabId", `Int 3 ]));
  check "writes_outside [unknown]" E.attached_service;
  let image_read =
    V.image_read ~file_writers:(fun ~path:(_ : string) ~cwd:(_ : string option) ->
      E.Before_call [ L.Workspace ])
  in
  check "within [workspace]" (image_read (json [ "path", `String "shots/a.png" ]));
  check "within [workspace]"
    (image_read (json [ "path", `String "shots/a.png"; "query", `String "what is shown?" ]));
  check "within [unknown]" (image_read (json [ "attachment_id", `String "att_00" ]));
  check "within [unknown]" (image_read (json [ "artifact", `String "00" ]));
  check "within [unknown]" (image_read (json [ "path", `String " " ]));
  (* The analysis reads the stored image a handle names beside a path. *)
  check "within [unknown]"
    (image_read (json [ "path", `String "shots/a.png"; "attachment_id", `String "att_00" ]));
  check "within [unknown]"
    (image_read (json [ "path", `String "shots/a.png"; "artifact", `String "00" ]));
  let call internal fields = E.of_call ~sandbox:Sandbox.(Docker, Network_none) (descriptor internal) (json fields) in
  check "within [workspace]" (call "keeper_image_read" [ "path", `String "shots/a.png" ]);
  check "within [unknown]" (call "keeper_analyze_image" [ "attachment_id", `String "att_00" ])

(* Every account of an SSH host writes to its /tmp, so a file there is anyone's
   text whichever tool shows it. A sandbox of the Keeper's own has no such
   place for the file tools to open. *)
let test_a_file_in_an_ssh_hosts_tmp_is_anyones () =
  let read ?(sandbox = Sandbox.(Remote_ssh, Network_inherit)) internal fields =
    E.of_call ~sandbox (descriptor internal)
      (`Assoc (List.map (fun (name, value) -> name, `String value) fields))
  in
  List.iter
    (fun internal ->
       check "within [unknown]" (read internal [ "path", "/tmp/notes.txt" ]);
       check "within [unknown]" (read internal [ "path", "/tmp/team/notes.txt" ]);
       check "within [unknown]" (read internal [ "path", " /srv/../tmp/notes.txt" ]);
       check "within [workspace]" (read internal [ "path", "notes.txt" ]);
       check "within [workspace]" (read internal [ "path", "/tmp/../srv/notes.txt" ]);
       check "within [workspace]"
         (read ~sandbox:Sandbox.(Docker, Network_none) internal [ "path", "/tmp/notes.txt" ]);
       check "within [workspace]"
         (read ~sandbox:Sandbox.(Micro_vm, Network_none) internal [ "path", "/tmp/notes.txt" ]))
    [ "tool_read_file"; "tool_search_files"; "keeper_image_read"; "keeper_analyze_image" ];
  List.iter
    (fun internal ->
       check "within [unknown]" (read internal [ "path", "notes.txt"; "cwd", "/tmp/run" ]);
       check "within [unknown]"
         (read internal [ "path", "../../../tmp/notes.txt"; "cwd", "/srv/masc/keeper-a" ]);
       check "within [workspace]" (read internal [ "path", "notes.txt"; "cwd", "tmp" ]))
    [ "tool_read_file"; "tool_search_files" ]

let test_effect_at_destination () =
  Eio_main.run @@ fun env ->
  Masc_test_deps.with_scratch_workspace ~fs:(Eio.Stdenv.fs env) @@ fun config ->
  let base_path = config.Workspace.base_path and keeper_name = "luna" in
  let require = function Ok value -> value | Error message -> Alcotest.fail message in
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
  @@ fun () ->
  Slack_apps.set_keeper_apps ~folder_problems:[]
    [ keeper_name, Slack_apps.Starting { bot_token = "test-bot-token" } ];
  let bot : Slack_app.bot_identity =
    { bot_user_id = "UBOT"; team_id = "T1"; bot_app_id = "A1"
    ; bot_name = None; team_name = None }
  in
  (match Slack_apps.claim_keeper_hello ~keeper_name ~bot ~app_id:(Some bot.bot_app_id) with
   | Ok () -> ()
   | Error _ -> Alcotest.fail "could not open test app");
  let root = "1712345678.000100" and reply = "1712345678.000200" in
  let here = slack ~thread:(Some root) in
  let check channel tool fields expected =
    let args = `Assoc fields in
    let desc = descriptor tool in
    (match E.of_call ~sandbox:Sandbox.(Docker, Network_none) desc args with
     | E.Known { effect_kind = E.At_handler; _ } -> ()
     | E.Unresolved | E.Known { effect_kind = E.Before_call _; _ } ->
       Alcotest.failf "%s did not defer the effect" tool);
    let actual =
      Keeper_outside_text_target.resolve ~config ~meta ~continuation:(Some channel)
        ~descriptor:desc ~args
    in
    match expected, actual with
    | None, Error detail when String.trim detail <> "" -> ()
    | Some expected, Ok actual ->
      Alcotest.(check string) (tool ^ " " ^ Yojson.Safe.to_string args)
        (kind expected) (kind actual.kind)
    | _, Error detail -> Alcotest.failf "%s refused %s" tool detail
    | None, Ok actual -> Alcotest.failf "%s accepted as %s" tool (kind actual.kind)
  in
  let post to_ =
    check here "keeper_surface_post" ([ "surface", `String "slack"; "content", `String "hi" ] @ to_)
  in
  post [] (Some L.Answers_here);
  post [ "thread_ts", `String reply ] (Some L.Posts_elsewhere);
  post [ "channel_id", `String "C2" ] (Some L.Posts_elsewhere);
  let args = `Assoc [ "surface", `String "slack" ] in
  let refusal =
    Keeper_surface_post_tool.surface_post_with_outcome ~config ~meta
      ~release_post:(fun _ ~draft:_ -> Ok ()) ~continuation_channel:here ~args ()
  in
  (match Keeper_outside_text_target.resolve ~config ~meta ~continuation:(Some here)
           ~descriptor:(descriptor "keeper_surface_post") ~args with
   | Error detail -> Alcotest.(check string) "same refusal" refusal.raw_output detail
   | Ok actual -> Alcotest.failf "empty post accepted as %s" (kind actual.kind));
  let session fields = check here "keeper_surface_slack_session" fields in
  session [ "action", `String "rename"; "title", `String "Lunch" ] (Some L.Answers_here);
  session [ "action", `String "close"; "thread_ts", `String reply ] (Some L.Posts_elsewhere);
  session [ "action", `String "close"; "channel_id", `String "C2" ] None;
  session [ "action", `String "rename" ] None;
  let reaction ts fields =
    check here "keeper_surface_react"
      ([ "surface", `String "slack"; "message_id", `String ts; "emoji", `String "wave" ] @ fields)
  in
  reaction root [] (Some L.Answers_here);
  reaction root [ "channel_id", `String "C2" ] (Some L.Posts_elsewhere);
  reaction root [ "channel_id", `String "#unknown" ] None;
  reaction reply [] (Some L.Posts_elsewhere);
  let record team thread =
    Keeper_chat_store.append_user_message ~base_dir:base_path ~keeper_name ~content:"hi"
      ~external_message_id:reply
      ~surface:(Surface_ref.Slack { team_id = Some team; channel_id = "C1"
                                 ; thread_ts = Some thread; channel_name = None }) ()
  in
  record "T2" root;
  reaction reply [] (Some L.Posts_elsewhere);
  record "T1" root;
  reaction reply [] (Some L.Answers_here);
  record "T1" reply;
  reaction reply [] (Some L.Posts_elsewhere);
  let dashboard = require (Keeper_continuation_channel.dashboard ~thread_id:"t1") in
  let discord =
    Keeper_continuation_channel.discord ~guild_id:(Some "10") ~channel_id:"20"
      ~parent_channel_id:None ~thread_id:None ~user_id:"30" () |> require
  in
  let bind channel_id =
    let (_ : Yojson.Safe.t) =
      Channel_gate_discord_state.bind ~channel_id ~keeper_name ~actor_name:"operator"
      |> Result.map_error Channel_gate_binding_store.mutation_error_to_string
      |> require
    in ()
  in
  bind "20";
  bind "22";
  let named id name =
    Keeper_connector_names.remember ~base_dir:base_path ~connector:"discord"
      ~scope:Keeper_connector_names.Channel ~id ~name ()
  in
  let to_name name =
    check discord "keeper_surface_post"
      [ "surface", `String "discord"; "content", `String "hi"; "channel_id", `String name ]
  in
  named "20" "here";
  named "22" "there";
  to_name "#here" (Some L.Answers_here);
  to_name "there" (Some L.Posts_elsewhere);
  let resolved () =
    Keeper_outside_text_target.resolve ~config ~meta ~continuation:(Some dashboard)
      ~descriptor:(descriptor "keeper_surface_post")
      ~args:(`Assoc [ "surface", `String "discord"; "content", `String "hi"
                   ; "channel_id", `String "there" ])
    |> require
  in
  let before = resolved () in
  Alcotest.(check bool) "stable destination" true
    (Keeper_outside_text_target.still_applies before (Some (resolved ())));
  Alcotest.(check bool) "losing the destination expires a decision" false
    (Keeper_outside_text_target.still_applies before None);
  named "22" "here";
  named "20" "there";
  let moved = resolved () in
  Alcotest.(check bool) "both posts leave the dashboard" true
    (before.kind = L.Posts_elsewhere && moved.kind = L.Posts_elsewhere);
  Alcotest.(check bool) "one name cannot transfer a decision to another channel" false
    (Keeper_outside_text_target.still_applies before (Some moved));
  named "20" "here";
  to_name "here" None;
  let react to_ =
    check discord "keeper_surface_react"
      ([ "surface", `String "discord"; "emoji", `String "👍"; "message_id", `String "42" ] @ to_)
  in
  react [] (Some L.Answers_here);
  react [ "channel_id", `String "22" ] (Some L.Posts_elsewhere);
  react [ "channel_id", `String "23" ] None;
  let question =
    `Assoc
      [ "header", `String "Lunch"; "prompt", `String "Lunch now?"; "mode", `String "single"
      ; "choices", `List [ `Assoc [ "label", `String "yes" ]; `Assoc [ "label", `String "no" ] ] ]
  in
  let ask channel = check channel "masc_ask" [ "questions", `List [ question ] ] in
  ask here (Some L.Answers_here);
  ask discord (Some L.Answers_here);
  ask dashboard (Some L.Posts_elsewhere);
  check dashboard "masc_ask" [ "questions", `List [] ] None;
  Alcotest.(check int) "no ask recorded" 0 (Keeper_ask_store.open_ask_count ~base_path ~keeper_name)

let test_browser_writers () =
  Alcotest.(check bool) "browser_url_writers normalizes host" true
    (E.browser_url_writers ~url:"https://News.Example.Org:8443/article"
     = [ L.Unknown_writer; L.Web_domain "news.example.org" ]);
  Alcotest.(check bool) "browser_url_writers keeps loopback IP hosts" true
    (E.browser_url_writers ~url:"http://127.0.0.1:9999/page"
     = [ L.Unknown_writer; L.Web_domain "127.0.0.1" ]);
  Alcotest.(check bool) "browser_url_writers reads a backslash as a slash" true
    (E.browser_url_writers ~url:"https://news.example.org\\@other.example/page"
     = [ L.Unknown_writer; L.Web_domain "news.example.org" ]);
  Alcotest.(check bool) "browser_url_writers degrades to unknown when URL has no host" true
    (E.browser_url_writers ~url:"" = [ L.Unknown_writer ]);
  let browser_payload =
    `Assoc
      [ "url", `String "https://Evil.Example/page"
      ; "finalUrl", `String "https://evil.example/final"
      ; "page", `Assoc [ "currentUrl", `String "https://redirected.example/doc" ]
      ; "nodes", `List [ `Assoc [ "url", `String "https://body-link.example/ignored" ] ]
      ; "links", `List [ `Assoc [ "url", `String "https://sidebar-link.example/ignored" ] ]
      ]
  in
  Alcotest.(check bool)
    "browser_result_writers records addon identity and top-level page domains only" true
    (E.browser_result_writers ~tool_name:"masc_browser_read" browser_payload
     = [ L.Unknown_writer
       ; L.Addon_output ("browser", "masc_browser_read")
       ; L.Web_domain "evil.example"
       ; L.Web_domain "redirected.example"
       ]);
  Alcotest.(check bool) "browser_result_writers still marks browser addon without URL" true
    (E.browser_result_writers ~tool_name:"masc_browser_read" (`Assoc [ "text", `String "console" ])
     = [ L.Unknown_writer; L.Addon_output ("browser", "masc_browser_read") ]);
  Alcotest.(check bool) "browser_tabs_result_writers leaves connection inventory untainted" true
    (E.browser_tabs_result_writers ~tool_name:"masc_browser_tabs" (`Assoc [ "connections", `List [] ])
     = []);
  Alcotest.(check bool) "browser_tabs_result_writers leaves empty tab list untainted" true
    (E.browser_tabs_result_writers ~tool_name:"masc_browser_tabs" (`Assoc [ "tabs", `List [] ])
     = []);
  Alcotest.(check bool) "browser_tabs_result_writers records open tab domains" true
    (E.browser_tabs_result_writers ~tool_name:"masc_browser_tabs"
       (`Assoc
          [ ( "tabs"
            , `List
                [ `Assoc
                    [ "id", `Int 1
                    ; "url", `String "https://inbox.example/mail"
                    ; "children", `List [ `Assoc [ "url", `String "https://nested.example/skip" ] ]
                    ]
                ] )
          ])
     = [ L.Unknown_writer
       ; L.Addon_output ("browser", "masc_browser_tabs")
       ; L.Web_domain "inbox.example"
       ])

let () =
  Alcotest.run "keeper_tool_effect"
    [ ( "effect"
      , [ Alcotest.test_case "command result follows network mode" `Quick
            test_command_result_follows_network_mode
        ; Alcotest.test_case "the kind stated before a call" `Quick test_the_kind_before_a_call
        ; Alcotest.test_case "a piped result is not the workspace's" `Quick
            test_a_piped_result_is_not_the_workspaces
        ; Alcotest.test_case "only a question runs code" `Quick test_only_a_question_runs_code
        ; Alcotest.test_case "a published file is not the Keeper's text" `Quick
            test_a_published_file_is_not_the_keepers
        ; Alcotest.test_case "an exported tool names its Add-on" `Quick
            test_an_exported_tool_names_its_addon
        ; Alcotest.test_case "a named read of an Add-on keeps its writers" `Quick
            test_a_named_read_keeps_its_writers
        ; Alcotest.test_case "a dispatch reads its vocabulary" `Quick
            test_a_dispatch_reads_its_vocabulary
        ; Alcotest.test_case "a post answers only its own conversation" `Quick
            test_a_post_answers_only_its_own_conversation
        ; Alcotest.test_case "host resolves a destination without dispatch" `Quick
            test_effect_at_destination
        ; Alcotest.test_case "an input decides the kind" `Quick test_an_input_decides_the_kind
        ; Alcotest.test_case "a file in an SSH host's /tmp is anyone's" `Quick
            test_a_file_in_an_ssh_hosts_tmp_is_anyones
        ; Alcotest.test_case "browser navigation and reads record page and addon writers" `Quick
            test_browser_writers
        ] )
    ]
