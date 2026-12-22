(* RFC a-slack-app-shows-the-scopes-it-lacks-and-learns-its-channel-names D3,
   D4, D5: a Keeper's app that opens learns the names of the channels its bot
   is in, a channel mention Slack left unlabelled then reads by that name, and
   only for that Keeper. *)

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

let sangsu = "sangsu-channel-names"
let luna = "luna-channel-names"

let render ~keeper_name text =
  Slack_wire_text.render
    ~user:(fun ~user_id:_ ~label -> label)
    ~channel:(fun ~channel_id -> Keeper_slack_channel_names.recall ~keeper_name ~channel_id)
    ~usergroup:(fun ~usergroup_id:_ -> None)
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
  Keeper_slack_channel_names.learn ~keeper_name:sangsu ~fetch_page;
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
  Keeper_slack_channel_names.remember ~keeper_name:luna ~channel_id:"C1GENERAL" ~name:"general";
  check string "until a message reaches that app's bot from the channel" "#general"
    (render ~keeper_name:luna "<#C1GENERAL>");
  Keeper_slack_channel_names.learn ~keeper_name:sangsu ~fetch_page:(fun ~types:_ ~cursor:_ ->
    Slack_rest_client.parse_users_conversations_response ~status:200
      ~body:(ok_page ~channels:[ ("C3DEV", "dev") ] ~next_cursor:""));
  check (list (option string)) "a reopened app keeps only what its token reads now"
    [ None; Some "dev" ]
    (List.map
       (fun channel_id -> Keeper_slack_channel_names.recall ~keeper_name:sangsu ~channel_id)
       [ "C1GENERAL"; "C3DEV" ])

let () =
  run "keeper_slack_channel_names"
    [ ( "learn"
      , [ test_case "an app learns its channel names and only it reads them" `Quick
            test_an_app_learns_its_channel_names_and_only_it_reads_them
        ] )
    ]
