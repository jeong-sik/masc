(* RFC a-slack-app-shows-the-scopes-it-lacks-and-learns-its-channel-names D3,
   D4, D5: an app that opens learns the names of the channels its bot is in, a
   channel mention Slack left unlabelled then reads by that name, and only in
   that app. RFC
   the-whole-connector-name-list-is-the-operators-and-a-shared-app-keeper-names-only-its-own-channels
   D3: through the shared app, a Keeper reads only its own channels' names. *)

open Alcotest
open Masc

let ok_page ~channels ~next_cursor =
  Yojson.Safe.to_string
    (`Assoc
       [ ("ok", `Bool true)
       ; ( "channels"
         , `List
             (List.map
                (fun (id, name) ->
                   `Assoc [ ("id", `String id); ("name", `String name); ("is_channel", `Bool true) ])
                channels) )
       ; ("response_metadata", `Assoc [ ("next_cursor", `String next_cursor) ])
       ])

(* What Slack answered the Keeper app on 12-18 for a token without
   groups:read. *)
let missing_groups_read =
  {|{"ok":false,"error":"missing_scope","needed":"groups:read","provided":"channels:read"}|}

let type_name = function
  | Slack_rest_client.Public_channel -> "public"
  | Slack_rest_client.Private_channel -> "private"

let sangsu_app = Slack_app.Keeper_app { keeper_name = "sangsu-channel-names" }
let sangsu = Keeper_slack_channel_names.Own_app { keeper_name = "sangsu-channel-names" }
let luna = Keeper_slack_channel_names.Own_app { keeper_name = "luna-channel-names" }

let render ~reader text =
  Slack_wire_text.render
    ~user:(fun ~user_id:_ ~label -> label)
    ~channel:(fun ~channel_id -> Keeper_slack_channel_names.recall ~reader ~channel_id)
    text

let test_an_app_learns_its_channel_names_and_only_it_reads_them () =
  Eio_main.run @@ fun _env ->
  let asked = ref [] in
  let fetch_page ~types ~cursor =
    asked := (type_name types, cursor) :: !asked;
    let body =
      match types, cursor with
      | Slack_rest_client.Public_channel, None ->
        ok_page ~channels:[ ("C1GENERAL", "general"); ("C2RANDOM", "random") ]
          ~next_cursor:"dGVhbTpDMkRFVg=="
      | Slack_rest_client.Public_channel, Some _ ->
        ok_page ~channels:[ ("C3DEV", "dev") ] ~next_cursor:""
      | Slack_rest_client.Private_channel, (Some _ | None) -> missing_groups_read
    in
    Slack_rest_client.parse_users_conversations_response ~status:200 ~body
  in
  Keeper_slack_channel_names.learn ~app:sangsu_app ~fetch_page;
  let _, _, private_after_cursor =
    Slack_rest_client.build_users_conversations_request ~token:"xoxb-test"
      ~types:Slack_rest_client.Private_channel ~cursor:(Some "dGVhbTpDMkRFVg==")
  in
  check string "one type per request, archived left out, the cursor passed on"
    "types=private_channel&exclude_archived=true&limit=200&cursor=dGVhbTpDMkRFVg%3D%3D"
    private_after_cursor;
  check (list (pair string (option string))) "each type read alone, public to its last page"
    [ ("public", None); ("public", Some "dGVhbTpDMkRFVg=="); ("private", None) ]
    (List.rev !asked);
  check (list (option string)) "a refused type leaves the other type's names"
    [ Some "general"; Some "random"; Some "dev"; None ]
    (List.map
       (fun channel_id -> Keeper_slack_channel_names.recall ~reader:sangsu ~channel_id)
       [ "C1GENERAL"; "C2RANDOM"; "C3DEV"; "G9SECRET" ]);
  check (list (pair string string)) "an own app's Keeper lists every name, ordered by name"
    [ ("C3DEV", "dev"); ("C1GENERAL", "general"); ("C2RANDOM", "random") ]
    (match Keeper_slack_channel_names.channels ~reader:sangsu with
     | Ok channels -> channels
     | Error _ -> fail "an own app reads no binding store");
  check string "Slack's label first, then the app's name, else the wire form"
    "#general 와 #dev, #old-name, <#G9SECRET>"
    (render ~reader:sangsu "<#C1GENERAL|> 와 <#C3DEV>, <#C2RANDOM|old-name>, <#G9SECRET>");
  check string "another app's Keeper does not read them" "<#C1GENERAL>"
    (render ~reader:luna "<#C1GENERAL>");
  Keeper_slack_channel_names.remember ~reader:luna ~channel_id:"C1GENERAL" ~name:"general";
  check string "until a message reaches that app's bot from the channel" "#general"
    (render ~reader:luna "<#C1GENERAL>");
  Keeper_slack_channel_names.learn ~app:sangsu_app ~fetch_page:(fun ~types:_ ~cursor:_ ->
    Slack_rest_client.parse_users_conversations_response ~status:200
      ~body:(ok_page ~channels:[ ("C3DEV", "dev") ] ~next_cursor:""));
  check (list (option string)) "a reopened app keeps only what its token reads now"
    [ None; Some "dev" ]
    (List.map
       (fun channel_id -> Keeper_slack_channel_names.recall ~reader:sangsu ~channel_id)
       [ "C1GENERAL"; "C3DEV" ])

(* The shared bot sits in the channels of many owners. Through it, a Keeper
   names a channel bound to it, or one the shared app passed it a message
   from; never another Keeper's channel or one bound to nobody. *)
let test_through_the_shared_app_a_keeper_names_only_its_own_channels () =
  let base_path = Filename.temp_dir "slack-shared-channel-names-" "" in
  Masc_test_deps.with_workspace base_path @@ fun () ->
  Eio_main.run @@ fun env ->
  Fun.protect
    ~finally:(fun () -> Fs_compat.remove_tree base_path)
    (fun () ->
       if not (Fs_compat.has_fs ()) then Fs_compat.set_fs (Eio.Stdenv.fs env);
       let config = Workspace.default_config base_path in
       ignore (Workspace.init config ~agent_name:(Some "channel-names-test"));
       (match
          Channel_gate_slack_state.bind ~channel_id:"C5ALPHA" ~keeper_name:"alpha-shared"
            ~actor_name:"test"
        with
        | Ok (_ : Yojson.Safe.t) -> ()
        | Error detail -> fail ("bind: " ^ detail));
       let alpha = Keeper_slack_channel_names.Shared_app_keeper { keeper_name = "alpha-shared" } in
       let beta = Keeper_slack_channel_names.Shared_app_keeper { keeper_name = "beta-shared" } in
       let shared_channels channels ~types:_ ~cursor:_ =
         Slack_rest_client.parse_users_conversations_response ~status:200
           ~body:(ok_page ~channels ~next_cursor:"")
       in
       Keeper_slack_channel_names.learn ~app:Slack_app.Shared
         ~fetch_page:
           (shared_channels
              [ ("C5ALPHA", "alpha-room"); ("C6BETA", "beta-room"); ("G7SECRET", "secret") ]);
       let names reader =
         List.map
           (fun channel_id -> Keeper_slack_channel_names.recall ~reader ~channel_id)
           [ "C5ALPHA"; "C6BETA"; "G7SECRET" ]
       in
       check (list (option string)) "a Keeper names the channel bound to it, and no other"
         [ Some "alpha-room"; None; None ] (names alpha);
       check (list (option string)) "another Keeper does not name it"
         [ None; None; None ] (names beta);
       let listed reader =
         match Keeper_slack_channel_names.channels ~reader with
         | Ok channels -> channels
         | Error error ->
           fail ("bindings: " ^ Channel_gate_binding_store.binding_store_error_to_string error)
       in
       let pairs = list (pair string string) in
       check pairs "the list holds the channel bound to the Keeper"
         [ ("C5ALPHA", "alpha-room") ] (listed alpha);
       check pairs "and nothing for another Keeper" [] (listed beta);
       Keeper_slack_channel_names.remember ~reader:beta ~channel_id:"C6BETA" ~name:"beta-room";
       check (list (option string)) "a channel that passed the Keeper a message is named"
         [ None; Some "beta-room"; None ] (names beta);
       check (option string) "only for that Keeper" None
         (Keeper_slack_channel_names.recall ~reader:alpha ~channel_id:"C6BETA");
       check pairs "the list holds a channel that passed the Keeper a message"
         [ ("C6BETA", "beta-room") ] (listed beta);
       (match
          Channel_gate_slack_state.bind ~channel_id:"C6BETA" ~keeper_name:"alpha-shared"
            ~actor_name:"test"
        with
        | Ok (_ : Yojson.Safe.t) -> ()
        | Error detail -> fail ("bind C6BETA: " ^ detail));
       check (option string) "a row naming another Keeper takes the name a message gave" None
         (Keeper_slack_channel_names.recall ~reader:beta ~channel_id:"C6BETA");
       check pairs "and the list drops it" [] (listed beta);
       check pairs "the Keeper the row names lists it"
         [ ("C5ALPHA", "alpha-room"); ("C6BETA", "beta-room") ] (listed alpha);
       (match Channel_gate_slack_state.unbind ~channel_id:"C6BETA" ~actor_name:"test" with
        | Ok (_ : Yojson.Safe.t) -> ()
        | Error detail -> fail ("unbind C6BETA: " ^ detail));
       check (option string) "with no row again, the message names it again" (Some "beta-room")
         (Keeper_slack_channel_names.recall ~reader:beta ~channel_id:"C6BETA");
       Keeper_slack_channel_names.learn ~app:Slack_app.Shared
         ~fetch_page:(shared_channels [ ("C5ALPHA", "alpha-room"); ("C6BETA", "beta-room") ]);
       check (list (option string)) "a reopened shared app forgets which channels passed whom"
         [ None; None; None ] (names beta);
       check (list (option string)) "and still names a bound channel"
         [ Some "alpha-room"; None; None ] (names alpha);
       (match
          Channel_gate_slack_state.bind ~channel_id:"C5ALPHA" ~keeper_name:"beta-shared"
            ~actor_name:"test"
        with
        | Ok (_ : Yojson.Safe.t) -> ()
        | Error detail -> fail ("rebind: " ^ detail));
       check (list (option string)) "a moved binding moves the name at the next read"
         [ Some "alpha-room"; None; None ] (names beta);
       check (list (option string)) "away from the Keeper it left"
         [ None; None; None ] (names alpha);
       check pairs "the list follows the moved binding"
         [ ("C5ALPHA", "alpha-room") ] (listed beta);
       check pairs "and leaves the Keeper it left" [] (listed alpha))

let () =
  run "keeper_slack_channel_names"
    [ ( "learn"
      , [ test_case "an app learns its channel names and only it reads them" `Quick
            test_an_app_learns_its_channel_names_and_only_it_reads_them
        ; test_case "through the shared app a Keeper names only its own channels" `Quick
            test_through_the_shared_app_a_keeper_names_only_its_own_channels
        ] )
    ]
