open Alcotest
open Test_keeper_surface_post_fixture

module Store = Masc.Keeper_chat_store
module SP = Masc.Keeper_surface_post

(* ── set_blocks ─────────────────────────────────────────────────── *)

let test_set_blocks_attaches_to_slack () =
  let block = `Assoc [ ("type", `String "section") ] in
  let resolved =
    SP.set_blocks
      (SP.To_slack { channel_id = "C1"; thread_ts = None; blocks = None })
      (Some [ block ])
  in
  check (result target string) "blocks attached"
    (Ok
       (SP.To_slack
          { channel_id = "C1"; thread_ts = None; blocks = Some [ block ] }))
    (Ok resolved)

let test_set_blocks_ignores_other_targets () =
  let block = `Assoc [ ("type", `String "section") ] in
  check target "dashboard unchanged" SP.To_dashboard
    (SP.set_blocks SP.To_dashboard (Some [ block ]));
  check target "discord unchanged"
    (SP.To_discord { channel_id = "D1" })
    (SP.set_blocks (SP.To_discord { channel_id = "D1" }) (Some [ block ]))

let test_slack_mentions_require_stable_ids () =
  let args =
    `Assoc
      [ "mention_user_ids"
      , `List [ `String "U060QL6SV1V"; `String "W123ABC"; `String "U060QL6SV1V" ]
      ]
  in
  check (result (list string) string) "deduplicated stable ids"
    (Ok [ "U060QL6SV1V"; "W123ABC" ])
    (SP.user_mentions_of_args ~surface:"slack" args);
  match
    SP.user_mentions_of_args ~surface:"slack"
      (`Assoc [ "mention_user_ids", `List [ `String "Vincent" ] ])
  with
  | Error message ->
    check bool "error points to participant and member ids" true
      (Astring.String.is_infix ~affix:"participants or members" message)
  | Ok _ -> fail "Slack display name became a mention id"

let test_discord_mentions_reject_broad_or_named_targets () =
  check (result (list string) string) "decimal snowflakes"
    (Ok [ "1234567890" ])
    (SP.user_mentions_of_args ~surface:"discord"
       (`Assoc [ "mention_user_ids", `List [ `String "1234567890" ] ]));
  List.iter
    (fun value ->
       match
         SP.user_mentions_of_args ~surface:"discord"
           (`Assoc [ "mention_user_ids", `List [ `String value ] ])
       with
       | Error _ -> ()
       | Ok _ -> failf "Discord accepted unsafe mention target %S" value)
    [ "@everyone"; "Vincent"; "<@123>"; "0"; "0001"; "18446744073709551616" ]

let test_dashboard_rejects_nonempty_mentions () =
  match
    SP.user_mentions_of_args ~surface:"dashboard"
      (`Assoc [ "mention_user_ids", `List [ `String "U123" ] ])
  with
  | Error _ -> ()
  | Ok _ -> fail "dashboard accepted connector mention ids"

let roster_message ~surface ~speaker_id : Store.chat_message =
  { id = "roster-message"
  ; role = Store.Role.User
  ; content = "hello"
  ; ts = 1.0
  ; attachments = None
  ; tool_call_id = None
  ; execution_id = None
  ; tool_call_name = None
  ; surface = Some surface
  ; conversation_id = None
  ; external_message_id = None
  ; workspace_id = None
  ; sender_workspace_id = None
  ; slack_bot_id = None
  ; slack_secondary_content = None
  ; dashboard_sender = None
  ; speaker =
      Some
        { Store.speaker_id = Some speaker_id
        ; speaker_name = None
        ; speaker_authority = Store.External
        }
  ; audio = None
  ; blocks = None
  ; mentions = []
  ; turn_ref = None
  ; reply_capture = None
  ; failure_kind = None
  ; stream_lifecycle = None
  ; approval_lifecycle = None
  ; delivery_provenance = None
  ; passive_quote = None
  ; disposition = Store.Conversation
  }

let test_mentions_require_exact_resolved_target_roster () =
  let messages =
    [ roster_message
        ~surface:
          (Masc.Surface_ref.Discord
             { guild_id = None
             ; channel_id = "D-current"
             ; channel_name = None
             ; parent_channel_id = None
             ; thread_id = None
             })
        ~speaker_id:"1234567890"
    ; roster_message
        ~surface:
          (Masc.Surface_ref.Discord
             { guild_id = None
             ; channel_id = "D-other"
             ; channel_name = None
             ; parent_channel_id = None
             ; thread_id = None
             })
        ~speaker_id:"9999999999"
    ; roster_message
        ~surface:
          (Masc.Surface_ref.Slack
             { team_id = None
             ; channel_id = "C-current"
             ; channel_name = None; thread_ts = Some "thread-other"
             })
        ~speaker_id:"UOTHER"
    ]
  in
  check (result unit reject) "current Discord participant is allowed" (Ok ())
    (SP.validate_user_mentions_against_roster
       ~target:(SP.To_discord { channel_id = "D-current" })
       ~messages
       [ "1234567890" ]);
  (match
     SP.validate_user_mentions_against_roster
       ~target:(SP.To_discord { channel_id = "D-current" })
       ~messages
       [ "9999999999" ]
   with
   | Error (SP.Outside_roster message) ->
     check bool "cross-channel id is named" true
       (Astring.String.is_infix ~affix:"9999999999" message)
   | Error (SP.Member_lookup_failed _) -> fail "Discord used the Slack member lookup"
   | Ok () -> fail "cross-channel Discord participant was mentionable");
  let slack_messages =
    [ roster_message
        ~surface:
          (Masc.Surface_ref.Slack
             { team_id = None
             ; channel_id = "C-current"
             ; channel_name = None
             ; thread_ts = Some "thread-other"
             })
        ~speaker_id:"UOTHERTHREAD"
    ; roster_message
        ~surface:
          (Masc.Surface_ref.Slack
             { team_id = None
             ; channel_id = "C-other"
             ; channel_name = None
             ; thread_ts = Some "thread-current"
             })
        ~speaker_id:"UOTHERCHANNEL"
    ]
  in
  check (result unit reject) "same-channel cross-thread Slack participant is allowed" (Ok ())
    (SP.validate_user_mentions_against_roster
       ~target:
         (SP.To_slack
            { channel_id = "C-current"
            ; thread_ts = Some "thread-current"
            ; blocks = None
            })
       ~messages:slack_messages
       [ "UOTHERTHREAD" ]);
  check (result unit reject) "Slack subteam user-group id is allowed" (Ok ())
    (SP.validate_user_mentions_against_roster
       ~target:
         (SP.To_slack
            { channel_id = "C-current"
            ; thread_ts = Some "thread-current"
            ; blocks = None
            })
       ~messages:[]
       [ "S01EXR354RF" ]);
  check (result (list string) string) "Slack mention_user_ids accepts S... subteam ids"
    (Ok [ "S01EXR354RF"; "U12345" ])
    (SP.user_mentions_of_args ~surface:"slack"
       (`Assoc
          [ ( "mention_user_ids"
            , `List [ `String "U12345"; `String "S01EXR354RF" ] )
          ]));
  match
    SP.validate_user_mentions_against_roster
      ~target:
        (SP.To_slack
           { channel_id = "C-current"
           ; thread_ts = Some "thread-current"
           ; blocks = None
           })
      ~messages:slack_messages
      [ "UOTHERCHANNEL" ]
  with
  | Error _ -> ()
  | Ok () -> fail "participant from another Slack channel was mentionable"

let slack_target =
  SP.To_slack { channel_id = "C-current"; thread_ts = None; blocks = None }

let slack_speaker id =
  roster_message
    ~surface:
      (Masc.Surface_ref.Slack
         { team_id = None; channel_id = "C-current"; channel_name = None; thread_ts = None })
    ~speaker_id:id

(* The roster comes first; the channel's members are asked only about the
   ids it lacks, and their answer or failure decides the rest. *)
let test_slack_mentions_fall_back_to_channel_members () =
  let asked = ref [] in
  let members answer wanted =
    asked := wanted :: !asked;
    answer
  in
  check (result unit reject) "a roster id asks no one" (Ok ())
    (SP.validate_user_mentions_against_roster
       ~slack_channel_members:(members (Error "not asked"))
       ~target:slack_target ~messages:[ slack_speaker "USPOKE" ] [ "USPOKE" ]);
  check (list (list string)) "members not read" [] !asked;
  check (result unit reject) "a silent member is mentionable" (Ok ())
    (SP.validate_user_mentions_against_roster
       ~slack_channel_members:(members (Ok [ "USILENT" ]))
       ~target:slack_target ~messages:[ slack_speaker "USPOKE" ]
       [ "USPOKE"; "USILENT" ]);
  check (list (list string)) "only the unlisted id is asked about" [ [ "USILENT" ] ] !asked;
  (match
     SP.validate_user_mentions_against_roster
       ~slack_channel_members:(members (Ok [ "USILENT" ]))
       ~target:slack_target ~messages:[] [ "USILENT"; "UOUTSIDE" ]
   with
   | Error (SP.Outside_roster message) ->
     check bool "the outsider is named" true
       (Astring.String.is_infix ~affix:"UOUTSIDE" message);
     check bool "the member is not" false
       (Astring.String.is_infix ~affix:"USILENT" message)
   | Error (SP.Member_lookup_failed _) -> fail "the member lookup succeeded"
   | Ok () -> fail "an id outside the channel was mentionable");
  (match
     SP.validate_user_mentions_against_roster
       ~slack_channel_members:(members (Error (Slack_rest_client.refusal_of_code "missing_scope")))
       ~target:slack_target ~messages:[] [ "USILENT" ]
   with
   | Error (SP.Member_lookup_failed (Slack_rest_client.Slack_api { error; _ })) ->
     check string "Slack's reason is preserved" "missing_scope" error
   | Error _ -> fail "lookup failure lost Slack's reason"
   | Ok () -> fail "a failed members read admitted the mention");
  asked := [];
  (match
     SP.validate_user_mentions_against_roster
       ~slack_channel_members:(members (Ok [ "1234567890" ]))
       ~target:(SP.To_discord { channel_id = "D-current" })
       ~messages:[] [ "1234567890" ]
   with
   | Error _ -> check (list (list string)) "Discord asks no Slack members" [] !asked
   | Ok () -> fail "Slack members admitted a Discord mention")

let members_page ?next_cursor members : Slack_rest_client.conversations_members_ok =
  { members; next_cursor }

let test_channel_members_reads_until_every_id_is_seen () =
  let module M = Masc.Keeper_slack_channel_members in
  let cursors = ref [] in
  let pages ~cursor =
    cursors := cursor :: !cursors;
    match cursor with
    | None -> Ok (members_page ~next_cursor:"p2" [ "UA"; "UB" ])
    | Some "p2" -> Ok (members_page ~next_cursor:"p3" [ "UC" ])
    | Some other -> failf "read past the last wanted id, cursor %s" other
  in
  check (result (list string) reject) "found across two pages"
    (Ok [ "UA"; "UC" ]) (M.among ~fetch_page:pages [ "UC"; "UA" ]);
  check (list (option string)) "stopped once both were seen" [ Some "p2"; None ] !cursors;
  cursors := [];
  check (result (list string) reject) "nothing wanted, nothing read" (Ok [])
    (M.among ~fetch_page:pages []);
  check (list (option string)) "no page" [] !cursors;
  let last_page ~cursor:_ = Ok (members_page [ "UA" ]) in
  check (result (list string) reject) "the last page ends the read" (Ok [ "UA" ])
    (M.among ~fetch_page:last_page [ "UA"; "UZ" ]);
  let second_page_fails ~cursor =
    match cursor with
    | None -> Ok (members_page ~next_cursor:"p2" [ "UA" ])
    | Some _ -> Error (Slack_rest_client.Other "the members read time ran out")
  in
  (match M.among ~fetch_page:second_page_fails [ "UA"; "UB" ] with
   | Error (Slack_rest_client.Other _) -> ()
   | Error other -> failf "unexpected error: %a" Slack_rest_client.pp_error other
   | Ok found -> failf "a read cut short answered %s" (String.concat "," found));
  let withdrawn ~cursor =
    match cursor with
    | None -> Ok (members_page ~next_cursor:"p2" [ "UA" ])
    | Some _ ->
      Slack_rest_client.conversations_members ~authorize:(fun () -> false)
        ~token:"xoxb-fixture" ~channel_id:"C1" ~cursor ()
  in
  (match
     SP.validate_user_mentions_against_roster
       ~slack_channel_members:(M.among ~fetch_page:withdrawn)
       ~target:slack_target ~messages:[] [ "UA"; "UB" ]
   with
   | Error (SP.Member_lookup_failed Slack_rest_client.Delivery_withdrawn) -> ()
   | Error _ | Ok () -> fail "a withdrawn lookup must discard even the first page");
  let refused ~cursor:_ = Error (Slack_rest_client.refusal_of_code "not_in_channel") in
  match M.among ~fetch_page:refused [ "UA" ] with
  | Error (Slack_rest_client.Slack_api { error; _ }) ->
    check string "Slack's code" "not_in_channel" error
  | Error other -> failf "unexpected error: %a" Slack_rest_client.pp_error other
  | Ok _ -> fail "a refused page answered members"

let test_an_answer_may_mention_its_threads_people_and_the_asker () =
  let in_thread ~channel_id ~thread_ts speaker_id =
    roster_message ~speaker_id
      ~surface:
        (Masc.Surface_ref.Slack
           { team_id = None; channel_id; channel_name = None; thread_ts = Some thread_ts })
  in
  let module Att = Masc.Keeper_external_attention in
  let att_item ?(authority = Store.External) ~channel_id ~actor_id ~preview () =
    Att.Recorded
      { event_id = "ev-" ^ channel_id ^ "-" ^ actor_id
      ; dedupe_key = "dk-" ^ channel_id ^ "-" ^ actor_id
      ; keeper_name = "k"
      ; conversation =
          { conversation_id = channel_id
          ; surface =
              Masc.Surface_ref.Slack
                { team_id = None; channel_id; channel_name = None; thread_ts = None }
          }
      ; external_message = None
      ; source_label = "slack"
      ; actor =
          { actor_id = Some actor_id
          ; display_name = None
          ; authority
          ; account = None
          }
      ; urgency = Att.Ambient
      ; content_preview = preview
      ; content_ref = None
      ; received_at = 1.0
      ; metadata = []
      ; attachments = None
      }
  in
  let ambient_ids =
    Att.slack_attention_user_ids ~channel_id:"C1"
      [ att_item ~channel_id:"C1" ~actor_id:"U1AMBIENT" ~preview:"cc <@U1INLINE>" ()
      ; att_item ~authority:Store.Owner ~channel_id:"C1" ~actor_id:"U1OWNER" ~preview:"" ()
      ; att_item ~channel_id:"C2" ~actor_id:"U2FOREIGN" ~preview:"cc <@U2INL>" ()
      ]
  in
  check (list string) "attention extracts speakers and inline mentions for target channel"
    [ "U1AMBIENT"; "U1INLINE"; "U1OWNER" ] ambient_ids;
  Fun.protect ~finally:SP.For_testing.clear_observed_slack_channel_users (fun () ->
    SP.For_testing.clear_observed_slack_channel_users ();
    SP.record_observed_slack_channel_users ~keeper_name:"k" ~channel_id:"C1"
      [ "U1OBS"; "bad-id" ];
    let observed = SP.observed_slack_channel_users ~keeper_name:"k" ~channel_id:"C1" in
    check (list string) "observed store keeps valid user ids per keeper and channel"
      [ "U1OBS" ] observed;
    check (list string) "people of this channel across threads, additional ids, and asker"
      [ "U1AMBIENT"; "U1INLINE"; "U1OBS"; "U1OWNER"; "U_ASKER"; "U_HERE"; "U_OTHER_THREAD" ]
      (SP.slack_mentionable
         ~additional_user_ids:(ambient_ids @ observed)
         ~channel_id:"C1" ~thread_ts:(Some "T1") ~asker:"U_ASKER"
         [ in_thread ~channel_id:"C1" ~thread_ts:"T1" "U_HERE"
         ; in_thread ~channel_id:"C1" ~thread_ts:"T2" "U_OTHER_THREAD"
         ; in_thread ~channel_id:"C2" ~thread_ts:"T1" "U_OTHER_CHANNEL"
         ]))

(* The strict tokens the wire keeps also determine the approval roster. *)
let test_a_post_mentions_the_people_its_text_calls () =
  let mentions = Masc.Keeper_surface_slack_post.mentions_of_post in
  check (result (list string) string) "called in the text and named beside it, each once"
    (Ok [ "S0GROUP"; "U0BESIDE"; "U0TEXT" ])
    (mentions ~mention_user_ids:[ "S0GROUP"; "U0BESIDE" ]
       "<@U0TEXT> please ask <@U0BESIDE>, then tell <@U0TEXT>");
  check (result (list string) string) "a strict inline group counts once"
    (Ok ["S1"; "W2"])
    (mentions ~mention_user_ids:[]
       "ask <!subteam^S1|@dev>, <!subteam^S1> and <@W2> about <!subteam^S9|a b> <@W3|text>");
  let question = Masc.Keeper_surface_slack_post.slack_question_blocks
      "ask <!subteam^S1|@dev> and <@W2>" in
  check (result (list string) string) "a question cannot acquire recipients"
    (Ok []) (SP.slack_mention_targets ~mention_user_ids:[] question);
  check (result (list string) string) "text that calls nobody"
    (Ok [])
    (mentions ~mention_user_ids:[]
       "@Mason <@mason> <@U> <@U0OPEN &lt;@U0ESCAPED&gt; <#C0ROOM> <!here>");
  check (result (list string) string) "an id that is chart data calls nobody"
    (Ok [ "U0READER" ])
    (mentions ~mention_user_ids:[]
       "For <@U0READER>\n\n```chart\n{\"type\":\"bar\",\"title\":\"Revenue\",\"labels\":[\"<@U0LABEL>\"],\"series\":[{\"label\":\"<!subteam^S0DATA>\",\"values\":[9]}]}\n```");
  let everyone count =
    List.init count (fun i -> Printf.sprintf "<@U0%03d>" i) |> String.concat " "
  in
  check bool "as many as one post may name" true
    (Result.is_ok (mentions ~mention_user_ids:[] (everyone SP.max_user_mentions)));
  check bool "one more, counting both places" true
    (Result.is_error (mentions ~mention_user_ids:[ "U0BESIDE" ] (everyone SP.max_user_mentions)))

let suites =
  [ ( "set_blocks"
    , [ test_case "attaches blocks to slack target" `Quick
            test_set_blocks_attaches_to_slack
      ; test_case "ignores non-slack targets" `Quick
            test_set_blocks_ignores_other_targets
      ] )
  ; ( "mentions"
    , [ test_case "Slack uses stable ids" `Quick
            test_slack_mentions_require_stable_ids
      ; test_case "Discord rejects named or broad targets" `Quick
            test_discord_mentions_reject_broad_or_named_targets
      ; test_case "dashboard rejects connector mentions" `Quick
            test_dashboard_rejects_nonempty_mentions
      ; test_case "requires exact resolved target roster" `Quick
            test_mentions_require_exact_resolved_target_roster
      ; test_case "an answer may mention its channel's people, subteams, and the asker" `Quick
            test_an_answer_may_mention_its_threads_people_and_the_asker
      ; test_case "a post mentions the people its text calls" `Quick
            test_a_post_mentions_the_people_its_text_calls
      ; test_case "Slack falls back to the channel's members" `Quick
            test_slack_mentions_fall_back_to_channel_members
      ; test_case "channel members read until every id is seen" `Quick
            test_channel_members_reads_until_every_id_is_seen
      ] )
  ]
