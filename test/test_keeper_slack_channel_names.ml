(* RFC a-slack-app-shows-the-scopes-it-lacks-and-learns-its-channel-names D3,
   D4, D5: a Keeper's app that opens learns the names of the channels its bot
   is in, a channel mention Slack left unlabelled then reads by that name, and
   only for that Keeper. *)

open Alcotest
open Masc

module Channels = Keeper_slack_channel_names

let with_app keeper_name team_id f =
  let book = Channels.open_app ~keeper_name ~team_id in
  Fun.protect ~finally:(fun () -> Channels.close book) (fun () -> f book)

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

let sangsu = "sangsu-channel-names"
let luna = "luna-channel-names"
let conversation_types = Slack_rest_client.[ Public_channel; Private_channel ]

let render ~keeper_name text =
  Slack_wire_text.render
    ~user:(fun ~user_id:_ ~label -> label)
    ~channel:(fun ~channel_id -> Keeper_slack_channel_names.recall ~keeper_name ~channel_id)
    ~usergroup:(fun ~usergroup_id:_ -> None)
    text

let test_an_app_learns_its_channel_names_and_only_it_reads_them () =
  Eio_main.run @@ fun _env ->
  with_app sangsu "T1" @@ fun first ->
  with_app luna "T1" @@ fun other ->
  let asked = ref [] in
  let fetch_page ~types ~cursor =
    asked := (type_name types, cursor) :: !asked;
    let body =
      match types, cursor with
      | Slack_rest_client.Public_channel, None ->
        ok_page ~channels:[ ("C1GENERAL", "general"); ("C2RANDOM", "random")
                          ; ("   ", "blank"); (" C1GENERAL ", "padded") ]
          ~next_cursor:"dGVhbTpDMkRFVg=="
      | Slack_rest_client.Public_channel, Some _ ->
        ok_page ~channels:[ ("C3DEV", "dev") ] ~next_cursor:""
      | Slack_rest_client.Private_channel, (Some _ | None) -> missing_groups_read
    in
    Slack_rest_client.parse_users_conversations_response ~status:200 ~body
  in
  Channels.learn first ~conversation_types ~fetch_page;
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
       (fun channel_id -> Keeper_slack_channel_names.recall ~keeper_name:sangsu ~channel_id)
       [ "C1GENERAL"; "C2RANDOM"; "C3DEV"; "G9SECRET" ]);
  check (list (pair string string)) "an own app's Keeper lists every name, ordered by name"
    [ ("C3DEV", "dev"); ("C1GENERAL", "general"); ("C2RANDOM", "random") ]
    (Keeper_slack_channel_names.channels ~keeper_name:sangsu);
  check string "Slack's label first, then the app's name, else the wire form"
    "#general 와 #dev, #old-name, <#G9SECRET>"
    (render ~keeper_name:sangsu "<#C1GENERAL|> 와 <#C3DEV>, <#C2RANDOM|old-name>, <#G9SECRET>");
  check string "another Keeper's app does not read them" "<#C1GENERAL>"
    (render ~keeper_name:luna "<#C1GENERAL>");
  Channels.remember other ~channel_id:"C1GENERAL" ~name:"general";
  check string "until a message reaches that app's bot from the channel" "#general"
    (render ~keeper_name:luna "<#C1GENERAL>");
  with_app sangsu "T1" @@ fun reopened ->
  Channels.learn reopened ~conversation_types ~fetch_page:(fun ~types:_ ~cursor:_ ->
    Slack_rest_client.parse_users_conversations_response ~status:200
      ~body:(ok_page ~channels:[ ("C3DEV", "dev") ] ~next_cursor:""));
  check (list (option string)) "a reopened app keeps only what its token reads now"
    [ None; Some "dev" ]
    (List.map
       (fun channel_id -> Keeper_slack_channel_names.recall ~keeper_name:sangsu ~channel_id)
       [ "C1GENERAL"; "C3DEV" ])

let test_late_page_cannot_repopulate_a_replaced_app () =
  Eio_main.run @@ fun _env ->
  let keeper_name = luna in
  let channel_id = "C0SHARED" in
  let old = Channels.open_app ~keeper_name ~team_id:"T1" in
  let replacement = ref None in
  Fun.protect
    ~finally:(fun () -> Channels.close old; Option.iter Channels.close !replacement)
  @@ fun () ->
  Channels.remember old ~channel_id ~name:"old";
  Channels.learn old ~conversation_types ~fetch_page:(fun ~types ~cursor:_ ->
    (match types with
     | Slack_rest_client.Public_channel ->
       let next = Channels.open_app ~keeper_name ~team_id:"T2" in
       replacement := Some next;
       check (list (pair string string)) "replacement starts empty" []
         (Channels.channels ~keeper_name);
       Channels.remember next ~channel_id ~name:"current"
     | Slack_rest_client.Private_channel -> ());
    Slack_rest_client.parse_users_conversations_response ~status:200
      ~body:(ok_page ~channels:[ channel_id, "late"; "C0PRIVATE", "private" ] ~next_cursor:""));
  Channels.close old;
  check bool "no directory for the old workspace" true
    (Option.is_none (Channels.for_app ~keeper_name ~team_id:"T1"));
  check (list (pair string string)) "old writes and a late close leave the new list intact"
    [ channel_id, "current" ] (Channels.channels ~keeper_name);
  let current = Option.get (Channels.for_app ~keeper_name ~team_id:"T2") in
  Channels.close current;
  Channels.remember current ~channel_id ~name:"after-close";
  check (option string) "a closed app has no mention lookup" None
    (Channels.recall ~keeper_name ~channel_id);
  check (list (pair string string)) "a closed app has no channels" []
    (Channels.channels ~keeper_name)

let test_a_cursor_cycle_ends_only_its_own_list () =
  Eio_main.run @@ fun _env ->
  with_app luna "T1" @@ fun book ->
  let requests = ref [] in
  Channels.learn book ~conversation_types ~fetch_page:(fun ~types ~cursor ->
    let key = type_name types, cursor in
    if List.mem key !requests then fail "the same page was requested twice";
    requests := key :: !requests;
    let channels, next_cursor =
      match types, cursor with
      | Slack_rest_client.Public_channel, None -> [ "CA", "alpha" ], Some "first"
      | Slack_rest_client.Public_channel, Some "first" -> [], Some "second"
      | Slack_rest_client.Public_channel, Some "second" -> [ "CB", "beta" ], Some "first"
      | Slack_rest_client.Private_channel, None -> [], Some "first"
      | Slack_rest_client.Private_channel, Some "first" -> [ "CG", "gamma" ], None
      | _ -> fail "unexpected cursor"
    in
    Slack_rest_client.parse_users_conversations_response ~status:200
      ~body:(ok_page ~channels ~next_cursor:(Option.value ~default:"" next_cursor)));
  check (list (pair string string)) "keeps the last page and reads private channels"
    [ "CA", "alpha"; "CB", "beta"; "CG", "gamma" ] (Channels.channels ~keeper_name:luna)

let () =
  run "keeper_slack_channel_names"
    [ ( "learn"
      , [ test_case "an app learns its channel names and only it reads them" `Quick
            test_an_app_learns_its_channel_names_and_only_it_reads_them
        ; test_case "old pages and close cannot affect a replacement" `Quick
            test_late_page_cannot_repopulate_a_replaced_app
        ; test_case "a cursor cycle stops only that channel type" `Quick
            test_a_cursor_cycle_ends_only_its_own_list
        ] )
    ]
