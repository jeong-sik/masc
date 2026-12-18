(* RFC a-slack-app-shows-the-scopes-it-lacks-and-learns-its-channel-names D3,
   D4: an app that opens learns the names of the channels its bot is in, and a
   channel mention Slack left unlabelled then reads by that name. *)

open Alcotest
open Masc

let with_temp_base f =
  let base_path =
    Filename.concat
      (Filename.get_temp_dir_name ())
      (Printf.sprintf "masc-slack-channel-names-%d-%d" (Unix.getpid ()) (Random.bits ()))
  in
  Masc_test_deps.with_workspace base_path (fun () -> f base_path)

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

let test_an_app_learns_its_channel_names_and_a_mention_reads_by_them () =
  with_temp_base @@ fun base_dir ->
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
  Keeper_slack_channel_names.learn ~base_dir ~app:"the test app" ~fetch_page;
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
  let recall channel_id = Keeper_slack_channel_names.recall ~base_dir ~channel_id in
  check (list (option string)) "a refused type leaves the other type's names"
    [ Some "general"; Some "random"; Some "dev"; None ]
    (List.map recall [ "C1GENERAL"; "C2RANDOM"; "C3DEV"; "G9SECRET" ]);
  check string "Slack's label first, then the learned name, else the wire form"
    "#general 와 #dev, #old-name, <#G9SECRET>"
    (Slack_wire_text.render
       ~user:(fun ~user_id:_ ~label -> label)
       ~channel:(fun ~channel_id -> recall channel_id)
       "<#C1GENERAL|> 와 <#C3DEV>, <#C2RANDOM|old-name>, <#G9SECRET>")

let () =
  run "keeper_slack_channel_names"
    [ ( "learn"
      , [ test_case "an app learns its channel names and a mention reads by them" `Quick
            test_an_app_learns_its_channel_names_and_a_mention_reads_by_them
        ] )
    ]
