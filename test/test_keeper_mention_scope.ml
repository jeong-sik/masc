(* Keeper mention reactivity.

   Two pure cores are tested here:
   - the boundary mention parse + match (parse at append,
     match persisted ids; the substring bug that made "@alicex" /
     "email@alice.com" false-match "@alice" must not recur).
   - pending message acknowledgement: stable row ids advance only through the
     exact source range injected into a completed turn. *)

open Alcotest

module MS = Masc.Keeper_world_observation_message_scope
module Store = Masc.Keeper_chat_store
module Lane = Masc.Keeper_lane_mentions

let targets = [ "alice" ]

(* Boundary-parse-then-match: the P4 equivalent of the deleted
   read-time [line_mentions]. *)
let lm content =
  Lane.ids_match
    ~target_ids:(Lane.target_ids_of targets)
    (Lane.mention_ids_of_content content)

let test_plain_mention () = check bool "@alice by another" true (lm "hey @alice look")

let test_alicex_not_matched () =
  check bool "@alicex is a different token" false (lm "ping @alicex now")
;;

let test_email_not_matched () =
  check bool "email@alice.com is one token" false (lm "send to email@alice.com")
;;

let test_case_insensitive () = check bool "@ALICE" true (lm "PING @ALICE NOW")
let test_trailing_punct () = check bool "@alice, comma" true (lm "ok @alice, thanks")
let test_no_mention () = check bool "no @target" false (lm "just chatting here")

let test_empty_targets () =
  check bool "no targets to match" false
    (Lane.ids_match
       ~target_ids:(Lane.target_ids_of [])
       (Lane.mention_ids_of_content "@alice"))
;;

let msg ~role ?(id = "test-msg") ?(ts = 1.0) ?(surface = None) ?(speaker = None)
    ?(audio = None)
    ?(turn_ref = None) content
  : Store.chat_message
  =
  { id
  ; role
  ; content
  ; ts
  ; attachments = None
  ; tool_call_id = None
  ; execution_id = None
  ; tool_call_name = None
  ; surface
  ; conversation_id = None
  ; external_message_id = None
  ; workspace_id = None
  ; sender_workspace_id = None
  ; dashboard_sender = None
  ; speaker
  ; audio
  ; blocks = None
  ; mentions = Masc.Keeper_lane_mentions.mention_ids_of_content content
  ; turn_ref
  ; reply_capture = None
  ; failure_kind = None
  ; stream_lifecycle = None
  ; approval_lifecycle = None
  ; delivery_provenance = None
  ; passive_quote = None
  ; disposition = Store.Conversation
  }
;;

let contents pms = List.map snd pms

let pending_mentions messages =
  MS.pairs_of_kind MS.Mention (MS.pending_messages_of_messages ~targets messages)
;;

let pending_scope messages =
  MS.pairs_of_kind MS.Scope (MS.pending_messages_of_messages ~targets messages)
;;

let turn_ref n = Some (Ids.Turn_ref.make ~trace_id:"trace-scope" ~absolute_turn:n)

let test_unanswered_mention_is_pending () =
  let messages = [ msg ~role:Store.Role.User ~ts:10.0 "@alice please look" ] in
  check (list string) "no later own line -> pending" [ "@alice please look" ]
    (contents (pending_mentions messages))
;;

let test_answered_mention_is_cleared () =
  let turn_ref = turn_ref 1 in
  let messages =
    [ msg ~role:Store.Role.User ~ts:10.0 ~turn_ref "@alice please look"
    ; msg ~role:Store.Role.Assistant ~ts:11.0 ~turn_ref "on it"
    ]
  in
  check (list string) "own line after mention -> cleared" []
    (contents (pending_mentions messages))
;;

let test_rementioned_after_reply_is_pending () =
  let turn_ref = turn_ref 2 in
  let messages =
    [ msg ~role:Store.Role.User ~ts:10.0 ~turn_ref "@alice first"
    ; msg ~role:Store.Role.Assistant ~ts:11.0 ~turn_ref "done"
    ; msg ~role:Store.Role.User ~ts:12.0 "@alice again"
    ]
  in
  check (list string) "new mention after reply -> pending" [ "@alice again" ]
    (contents (pending_mentions messages))
;;

(* 2026-09-10 drain investigation: a checkpoint/defer boundary persists an
   empty-content assistant Utterance row as the carrier of its typed status
   block, stamped with the same delivery key as the user message it follows.
   That row never spoke, so it must not mark the user message answered —
   before the guard, the user's chat line silently never reached a turn. *)
let test_empty_carrier_row_does_not_answer_the_delivery () =
  let provenance slot =
    let request_id =
      Keeper_chat_delivery_identity.Request_id.of_string "kmsg-drain-carrier"
      |> Result.get_ok
    in
    Some
      { Keeper_chat_delivery_identity.delivery_key =
          Keeper_chat_delivery_identity.Operation request_id
      ; transcript_slot = slot
      }
  in
  let user =
    { (msg ~role:Store.Role.User ~id:"u1" ~ts:10.0 "@alice status?") with
      delivery_provenance = provenance Keeper_chat_delivery_identity.Accepted_user
    }
  in
  let empty_carrier =
    { (msg ~role:Store.Role.Assistant ~id:"a1" ~ts:11.0 "") with
      blocks =
        Some
          [ Masc.Keeper_chat_blocks.Status
              { kind = Masc.Keeper_chat_blocks.Continuation_checkpoint }
          ]
    ; delivery_provenance =
        provenance Keeper_chat_delivery_identity.Terminal_result
    }
  in
  let spoken_reply =
    { (msg ~role:Store.Role.Assistant ~id:"a2" ~ts:12.0 "on it") with
      delivery_provenance =
        provenance Keeper_chat_delivery_identity.Terminal_result
    }
  in
  (* A media-only reply is persisted with empty content and completes as
     Delivered — it is the answer, and nothing follows it. *)
  let media_reply =
    { (msg ~role:Store.Role.Assistant ~id:"a3" ~ts:12.0 "") with
      blocks =
        Some
          [ Masc.Keeper_chat_blocks.Image
              { src = "masc://media/1.png"; cap = None; mime_type = None }
          ]
    ; delivery_provenance =
        provenance Keeper_chat_delivery_identity.Terminal_result
    }
  in
  check (list string) "empty carrier row leaves the message pending"
    [ "@alice status?" ]
    (contents (pending_mentions [ user; empty_carrier ]));
  check (list string) "a spoken reply still answers the delivery" []
    (contents (pending_mentions [ user; spoken_reply ]));
  check (list string) "a media-only reply answers the delivery" []
    (contents (pending_mentions [ user; media_reply ]))
;;

let test_assistant_self_mention_ignored () =
  let messages = [ msg ~role:Store.Role.Assistant ~ts:10.0 "@alice note to self" ] in
  check (list string) "own assistant line is never a pending mention" []
    (contents (pending_mentions messages))
;;

let speaker_with authority : Store.speaker option =
  Some { speaker_id = None; speaker_name = None; speaker_authority = authority }
;;

let owner = speaker_with Store.Owner
let external_ = speaker_with Store.External
let keeper_speaker = speaker_with Store.Keeper

(* Fleet layer: keeper broadcasts projected into this keeper's transcript.
   The two reactive lanes admit only rows addressed to this keeper, so without
   this layer a projected broadcast reaches the dashboard and never the prompt.
   These cases pin the layer's boundary against both lanes. *)

let agent_surface = Some Masc.Surface_ref.Agent
let fleet_contents fms = List.map (fun (f : MS.fleet_message) -> f.fleet_content) fms
let fleet ~limit messages = MS.fleet_messages_of_messages ~limit ~targets messages

let test_projected_broadcast_reaches_the_layer () =
  let messages =
    [ msg ~role:Store.Role.User ~ts:10.0 ~surface:agent_surface
        ~speaker:external_ "deploy is green"
    ]
  in
  check (list string) "unaddressed keeper speech is fleet context"
    [ "deploy is green" ]
    (fleet_contents (fleet ~limit:10 messages))
;;

let test_browser_operator_broadcast_is_ambient_until_mentioned () =
  let surface = Some Masc.Surface_ref.Broadcast in
  let ambient =
    msg ~role:Store.Role.User ~id:"operator-status" ~surface ~speaker:owner
      "the workspace will restart tonight"
  in
  let addressed =
    msg ~role:Store.Role.User ~id:"operator-request" ~surface ~speaker:owner
      "@alice please check the restart"
  in
  let messages = [ ambient; addressed ] in
  check (list string) "operator broadcasts are not direct messages"
    [] (contents (pending_scope messages));
  check (list string) "the unaddressed broadcast remains in fleet context"
    [ ambient.content ] (fleet_contents (fleet ~limit:10 messages));
  check (list string) "the addressed broadcast still enters the mention lane"
    [ addressed.content ] (contents (pending_mentions messages))
;;

let test_addressed_row_is_not_fleet () =
  let messages =
    [ msg ~role:Store.Role.User ~ts:10.0 ~surface:agent_surface
        ~speaker:external_ "@alice take this"
    ]
  in
  check (list string) "a row addressed to me belongs to the mention lane only" []
    (fleet_contents (fleet ~limit:10 messages));
  check (list string) "and it is still a pending mention" [ "@alice take this" ]
    (contents (pending_mentions messages))
;;

(* Another Keeper's direct message is Keeper speech, not the
   operator's, but it was still sent to this Keeper: it stays a watermarked
   scope line, so an unanswered one is raised again, and it is not fleet
   context. A Keeper's broadcast is fleet context and not a scope line. *)
let test_keeper_direct_row_is_scope_not_fleet () =
  let messages =
    [ msg ~role:Store.Role.User ~ts:10.0 ~surface:agent_surface
        ~speaker:keeper_speaker "can you take task-12?"
    ]
  in
  check (list string) "a direct Keeper line is a scope line"
    [ "can you take task-12?" ]
    (contents (pending_scope messages));
  check (list string) "and it is not fleet context" []
    (fleet_contents (fleet ~limit:10 messages))
;;

let test_keeper_broadcast_row_is_fleet_not_scope () =
  let messages =
    [ msg ~role:Store.Role.User ~ts:10.0 ~surface:(Some Masc.Surface_ref.Broadcast)
        ~speaker:keeper_speaker "deploy is green"
    ]
  in
  check (list string) "a Keeper broadcast is fleet context" [ "deploy is green" ]
    (fleet_contents (fleet ~limit:10 messages));
  check (list string) "and it is not a scope line" []
    (contents (pending_scope messages))
;;

let test_owner_row_is_not_fleet () =
  let messages =
    [ msg ~role:Store.Role.User ~ts:10.0 ~surface:agent_surface ~speaker:owner
        "status?"
    ]
  in
  check (list string) "an Owner line belongs to the scope lane only" []
    (fleet_contents (fleet ~limit:10 messages))
;;

let test_connector_row_is_not_fleet () =
  let discord =
    Some
      (Masc.Surface_ref.Discord
         { guild_id = None
         ; channel_id = "c1"
         ; channel_name = None
         ; parent_channel_id = None
         ; thread_id = None
         })
  in
  let messages =
    [ msg ~role:Store.Role.User ~ts:10.0 ~surface:discord ~speaker:external_
        "channel chatter"
    ]
  in
  check (list string) "connector chatter is not fleet speech" []
    (fleet_contents (fleet ~limit:10 messages))
;;

let test_own_assistant_line_is_not_fleet () =
  let messages =
    [ msg ~role:Store.Role.Assistant ~ts:10.0 ~surface:agent_surface "I said this" ]
  in
  check (list string) "the keeper's own output is not inbound fleet speech" []
    (fleet_contents (fleet ~limit:10 messages))
;;

let test_zero_limit_disables_the_layer () =
  let messages =
    [ msg ~role:Store.Role.User ~ts:10.0 ~surface:agent_surface
        ~speaker:external_ "deploy is green"
    ]
  in
  check (list string) "limit 0 turns the section off" []
    (fleet_contents (fleet ~limit:0 messages))
;;

let test_limit_keeps_the_newest_in_arrival_order () =
  let row n =
    msg ~role:Store.Role.User ~id:(Printf.sprintf "row-%d" n)
      ~ts:(float_of_int n) ~surface:agent_surface ~speaker:external_
      (Printf.sprintf "note %d" n)
  in
  let messages = List.map row [ 1; 2; 3; 4; 5 ] in
  check (list string) "newest two, still oldest-first" [ "note 4"; "note 5" ]
    (fleet_contents (fleet ~limit:2 messages))
;;

(* The partition itself, which the per-case tests above do not check: one
   message list, and every classifiable row lands in exactly one of the two
   sections. This is what [lane_of] makes structural — the lanes take its
   [Some], the fleet layer its [None]. *)
let test_rows_partition_across_lanes_and_fleet () =
  let messages =
    [ msg ~role:Store.Role.User ~id:"m1" ~ts:10.0 ~surface:agent_surface
        ~speaker:external_ "@alice take this"
    ; msg ~role:Store.Role.User ~id:"m2" ~ts:11.0 ~surface:agent_surface
        ~speaker:owner "status?"
    ; msg ~role:Store.Role.User ~id:"m3" ~ts:12.0 ~surface:agent_surface
        ~speaker:external_ "fleet note"
    ]
  in
  let pending =
    MS.pending_messages_of_messages ~targets messages
    |> List.map (fun (m : MS.pending_message) -> m.content)
  in
  let fleet = fleet_contents (fleet ~limit:10 messages) in
  check (list string) "lanes take the addressed rows"
    [ "@alice take this"; "status?" ] pending;
  check (list string) "fleet takes what no lane claimed" [ "fleet note" ] fleet;
  check (list string) "no row is in both"
    [] (List.filter (fun c -> List.mem c fleet) pending);
  check int "every row is placed exactly once"
    (List.length messages) (List.length pending + List.length fleet)
;;

let test_owner_unmentioned_line_is_scope () =
  let messages = [ msg ~role:Store.Role.User ~ts:10.0 ~speaker:owner "can you check the deploy" ] in
  check (list string) "operator without @ -> scope" [ "can you check the deploy" ]
    (contents (pending_scope messages))
;;

let test_owner_mention_is_not_scope () =
  (* an owner line that mentions is a mention, not a scope message (disjoint) *)
  let messages = [ msg ~role:Store.Role.User ~ts:10.0 ~speaker:owner "@alice check it" ] in
  check (list string) "owner mention excluded from scope" []
    (contents (pending_scope messages))
;;

let test_external_unmentioned_is_not_scope () =
  let messages = [ msg ~role:Store.Role.User ~ts:10.0 ~speaker:external_ "random channel chatter" ] in
  check (list string) "external without @ -> ignored" []
    (contents (pending_scope messages))
;;

let test_answered_owner_line_is_cleared () =
  let turn_ref = turn_ref 3 in
  let messages =
    [ msg ~role:Store.Role.User ~ts:10.0 ~speaker:owner ~turn_ref "please check"
    ; msg ~role:Store.Role.Assistant ~ts:11.0 ~turn_ref "done"
    ]
  in
  check (list string) "answered owner line -> cleared" []
    (contents (pending_scope messages))
;;

(* Exact causal acknowledgement properties. Stable lane ids and typed
   [turn_ref] joins decide consumption; wall-clock timestamps do not. *)

let test_skewed_clock_cannot_unanswer () =
  (* The reply's wall clock is *behind* the mention's (NTP step, skewed
     writer). The shared typed [turn_ref] still proves that it answers the
     user row. *)
  let turn_ref = turn_ref 4 in
  let messages =
    [ msg ~role:Store.Role.User ~ts:100.0 ~turn_ref "@alice please look"
    ; msg ~role:Store.Role.Assistant ~ts:5.0 ~turn_ref "on it"
    ]
  in
  check (list string) "skewed reply ts still clears" []
    (contents (pending_mentions messages))
;;

let test_ts_fuzz_does_not_change_pending () =
  (* Same lane, two ts assignments (ordered, reversed): the pending set
     depends on lane order alone. *)
  let lane ts_of =
    let turn_ref = turn_ref 5 in
    [ msg ~role:Store.Role.User ~ts:(ts_of 0) ~turn_ref "@alice first"
    ; msg ~role:Store.Role.Assistant ~ts:(ts_of 1) ~turn_ref "done"
    ; msg ~role:Store.Role.User ~ts:(ts_of 2) "@alice again"
    ]
  in
  let expected = [ "@alice again" ] in
  List.iter
    (fun (label, ts_of) ->
      check (list string) label expected
        (contents (pending_mentions (lane ts_of))))
    [ ("ordered ts", fun i -> float_of_int (10 + i))
    ; ("reversed ts", fun i -> float_of_int (10 - i))
    ]
;;

let tool_line : Store.chat_message =
  { id = "test-tool"
  ; role = Store.Role.Tool
  ; content = "{}"
  ; ts = 10.5
  ; attachments = None
  ; tool_call_id = Some "tc-0"
  ; execution_id = None
  ; tool_call_name = Some "Read"
  ; surface = None
  ; conversation_id = None
  ; external_message_id = None
  ; workspace_id = None
  ; sender_workspace_id = None
  ; dashboard_sender = None
  ; speaker = None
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
;;

let test_tool_lines_do_not_clear () =
  (* Tool lines are the keeper *working*, not a causal acknowledgement. *)
  let messages =
    [ msg ~role:Store.Role.User ~ts:10.0 "@alice please look"; tool_line ]
  in
  check (list string) "tool line is not an answer" [ "@alice please look" ]
    (contents (pending_mentions messages))
;;

let test_transport_failure_does_not_clear () =
  (* A transport-failure marker is the server recording a failed request
     terminal ("Keeper request failed: ..."), not the keeper answering;
     the user line stays pending so the keeper revisits it on its next
     turn. A real utterance afterwards still clears. *)
  let turn_ref = turn_ref 7 in
  let failure =
    msg ~role:Store.Role.Request_failure ~ts:10.5
      ~turn_ref
      "Keeper request failed: Idle detected"
  in
  let messages =
    [ msg ~role:Store.Role.User ~ts:10.0 ~turn_ref "@alice please look"; failure ]
  in
  check (list string) "failure marker is not an answer" [ "@alice please look" ]
    (contents (pending_mentions messages));
  let answered =
    messages @ [ msg ~role:Store.Role.Assistant ~ts:11.0 ~turn_ref "done" ]
  in
  check (list string) "a real utterance still clears" []
    (contents (pending_mentions answered))
;;

let test_voice_audio_self_output_is_not_recent_context () =
  let audio =
    Some
      { Store.token = "voice-token-1"
      ; audio_url = None
      ; mime = "audio/mpeg"
      ; duration_sec = None
      ; message_text = "saying this out loud"
      ; device_id = None
      ; expired = false
      }
  in
  let messages =
    [ msg ~role:Store.Role.User ~ts:10.0 "please say it out loud"
    ; msg ~role:Store.Role.Assistant ~ts:11.0 ~audio
        "saying this out loud"
    ; msg ~role:Store.Role.Assistant ~ts:12.0 "text follow-up"
    ]
  in
  let lines = MS.recent_direct_conversation_of_messages messages in
  check (list string) "voice audio assistant row omitted from prompt context"
    [ "user"; "assistant" ]
    (List.map
       (fun (line : MS.recent_direct_line) ->
         MS.direct_line_role_to_label line.role)
       lines);
  check (list string) "spoken text is not quoted back"
    [ "please say it out loud"; "text follow-up" ]
    (List.map (fun (line : MS.recent_direct_line) -> line.content) lines)
;;

(* An operator's Discord reply is said on the Keeper's account and written by
   the operator: the model reads it as an operator line whose writer is that
   person, and it leaves no line for the Keeper to answer. *)
let test_operator_reply_is_an_operator_line () =
  let module D = Keeper_chat_delivery_identity in
  let operator = Authz_types.User_id.of_string "operator-1" |> Result.get_ok in
  let reply_id = D.Request_id.of_string "reply-1" |> Result.get_ok in
  let reply =
    { (msg ~id:"reply" ~role:Store.Role.Assistant ~ts:11.0
         ~speaker:(Some { Store.speaker_id = None; speaker_name = None
                        ; speaker_authority = Store.Owner })
         "운영자가 대신 답했어요")
      with dashboard_sender = Some operator
         ; delivery_provenance =
             Some { D.delivery_key = D.Operator_reply reply_id; transcript_slot = D.Terminal_result }
    }
  in
  let lines =
    MS.recent_direct_conversation_of_messages
      [ msg ~id:"asked" ~role:Store.Role.User ~ts:10.0 "질문이요"; reply ]
  in
  check (list (pair string (option string))) "an assistant line marked as the operator's"
    [ "user", Some "someone"; "assistant", Some "operator" ]
    (List.map
       (fun (line : MS.recent_direct_line) ->
          MS.direct_line_role_to_label line.role, line.speaker_label)
       lines);
  check bool "the operator is among the writers" true
    (List.exists
       (function
         | Outside_text_laws.Masc_person person -> Authz_types.User_id.equal person operator
         | _ -> false)
       (MS.writers lines));
  check (list string) "no line is left to answer" [] (contents (pending_scope [ reply ]))
;;

let test_recent_input_is_scoped_by_operation () =
  let module D = Keeper_chat_delivery_identity in
  let operation name = Keeper_chat_operation.Operation_id.of_string name |> Result.get_ok in
  let input_operations =
    [ "separate", "again", [ Masc.Keeper_multimodal_input.User_text "different" ]
    ; "now", "again", []
    ; "next", "last", [ Masc.Keeper_multimodal_input.User_text "last" ]
    ]
    |> List.filter_map (fun (name, message, user_blocks) ->
         if Masc.Keeper_chat_operation_batch.supplies_message ~message ~user_blocks
         then Some (operation name, message) else None)
  in
  let current_input =
    Masc.Keeper_invocation_contract.direct_message
      ~input_operations
      ~media_store:(Agent_core.History.Memory_store.create ())
      ~keeper_name:"alice" ~prompt:"again\n\nagain\n\nlast" ~direct_reply:true ~channel:""
      ~user_blocks:[ Masc.Keeper_multimodal_input.User_text "different"; User_text "again"; User_text "last" ]
      ~attachments:[] ()
    |> Result.get_ok
  in
  let id s = D.Request_id.of_string s |> Result.get_ok in
  let row delivery_key transcript_slot role text =
    { (msg ~role text) with delivery_provenance = Some { D.delivery_key; transcript_slot } }
  in
  let current = D.Operation (id "now") in
  let messages =
    [ row (D.Operation (id "before")) Accepted_user User "again"
    ; row (D.Connector_message (id "now")) Accepted_user User "other delivery"
    ; msg ~role:Store.Role.User "no provenance"
    ; row current Terminal_result Assistant "answer"
    ; row (D.Operation (id "separate")) Accepted_user User "again"
    ; row current Accepted_user User "again"
    ; row (D.Operation (id "next")) Accepted_user User "last"
    ]
  in
  let contents lines = List.map (fun (line : MS.recent_direct_line) -> line.content) lines in
  check (list string) "a changed row cannot borrow a different member's text"
    [ "last" ]
    (MS.recent_direct_conversation_of_messages ~current_input
       [ row current Accepted_user User "last" ] |> contents);
  check (list string) "only the admitted batch's accepted user rows are removed before the limit"
    [ "again"; "other delivery"; "no provenance"; "answer"; "again" ]
    (MS.recent_direct_conversation_of_messages ~current_input ~limit:5 messages |> contents);
  check (list string) "without a separately supplied input the row is retained"
    [ "last" ] (MS.recent_direct_conversation_of_messages ~limit:1 messages |> contents)
;;

(* RFC every-keeper-input-lands-in-one-inbox layer 1: the inputs of one
   turn are one tagged text, and every runtime gets those bytes. Agent Core
   sends the blocks as they are; Claude Code, Codex and ACP send the text
   their projection makes of the same blocks. *)
(* The marker of a turn under a fresh host key, and the opening it puts on
   each host line. *)
let with_marker f =
  let dir = Filename.temp_dir "mention-scope-marker-" "" in
  Fun.protect
    ~finally:(fun () -> Fs_compat.remove_tree dir)
    (fun () ->
       match Masc.Keeper_input_marker.load_or_create ~dir with
       | Error error -> fail (Masc.Keeper_input_marker.error_to_string error)
       | Ok key ->
         (match Keeper_chat_operation.Operation_id.of_string "op-render" with
          | Error detail -> fail detail
          | Ok operation_id ->
            let marker = Masc.Keeper_input_marker.of_operation key operation_id in
            f ~marker ~host:(Masc.Keeper_input_marker.to_string marker ^ " ")))
;;

let test_a_batch_reaches_every_runtime_as_one_tagged_text () =
  with_marker @@ fun ~marker ~host ->
  let module Entry = Masc.Keeper_input_entry in
  let reply_to = Keeper_continuation_channel.dashboard ~thread_id:"t1" |> Result.get_ok in
  let entry ~received_at text =
    { Entry.speaker = Masc.Keeper_input_speaker.Person Masc.Keeper_input_speaker.Owner
    ; writer =
        Entry.speaker_writer ~accounts_off:(fun () -> true) ~dashboard_sender:None
          ~surface:(Masc.Surface_ref.Dashboard { session_id = None }) ~reply_to
          Masc.Keeper_input_speaker.Owner
    ; surface = Masc.Surface_ref.Dashboard { session_id = None }
    ; received_at
    ; reply_to
    ; quoted = []
    ; blocks = [ Masc.Keeper_multimodal_input.User_text text ]
    }
  in
  let blocks =
    Entry.render ~marker
      [ entry ~received_at:1_766_000_000. "왜 지나?"; entry ~received_at:1_766_000_060. "징병은?" ]
  in
  let expected =
    host ^ "[1/2 · local_request · dashboard · 2025-12-17T19:33:20Z · reply: dashboard]\n왜 지나?\n\n"
    ^ host ^ "[2/2 · local_request · dashboard · 2025-12-17T19:34:20Z · reply: dashboard]\n징병은?"
  in
  check (list string) "one text block holds both inputs in order" [ expected ]
    (List.filter_map (function
       | Masc.Keeper_multimodal_input.User_text text -> Some text
       | User_image _ | User_document _ | User_audio _ | User_attachment _ -> None) blocks);
  let prompt, user_blocks = Entry.prompt_and_blocks blocks in
  let message =
    Masc.Keeper_invocation_contract.direct_message
      ~media_store:(Agent_core.History.Memory_store.create ())
      ~keeper_name:"alice" ~prompt ~direct_reply:true ~channel:""
      ~user_blocks ~attachments:[] ()
    |> Result.get_ok
  in
  (* With no explicit blocks every runtime sends the prompt: Agent Core as
     [Text goal], the official clients as the goal text. *)
  check bool "a text-only turn has no explicit blocks" true
    (Masc.Keeper_invocation_contract.direct_message_user_agent_core_blocks message = None);
  check string "every runtime sends the tagged text as the prompt" expected
    (Masc.Keeper_invocation_contract.direct_message_prompt message)
;;

(* A connector id is the connector's to choose. Quoted, a line break in it
   stays inside the tag. *)
let test_a_tag_value_cannot_open_a_line () =
  with_marker @@ fun ~marker ~host ->
  let module Entry = Masc.Keeper_input_entry in
  let reply_to = Keeper_continuation_channel.dashboard ~thread_id:"t1" |> Result.get_ok in
  let surface =
    Masc.Surface_ref.Slack
      { team_id = Some "T1\n[2/2"; channel_id = "C1\n[2/2"; channel_name = None
      ; thread_ts = Some "1.2\n[2/2" }
  in
  let entry =
    { Entry.speaker = Masc.Keeper_input_speaker.Person Masc.Keeper_input_speaker.Owner
    ; writer =
        Entry.speaker_writer ~accounts_off:(fun () -> true) ~dashboard_sender:None ~surface
          ~reply_to Masc.Keeper_input_speaker.Owner
    ; surface
    ; received_at = 1_766_000_000.
    ; reply_to
    ; quoted = []
    ; blocks = [ Masc.Keeper_multimodal_input.User_text "본문" ]
    }
  in
  check (list string) "the tag stays one line and the text follows"
    [ host ^ "[1/1 · local_request · slack team=\"T1\\n[2/2\" channel=\"C1\\n[2/2\" \
       thread_ts=\"1.2\\n[2/2\" · 2025-12-17T19:33:20Z · reply: dashboard]"
    ; "본문"
    ]
    (String.split_on_char '\n' (Entry.text (Entry.render ~marker [ entry ])))
;;

(* The second input opens with a picture: its tag comes before the picture,
   so the picture is not read as part of the first input. *)
let test_an_input_that_opens_with_media_is_tagged_before_it () =
  with_marker @@ fun ~marker ~host ->
  let module Entry = Masc.Keeper_input_entry in
  let module Input = Masc.Keeper_multimodal_input in
  let reply_to = Keeper_continuation_channel.dashboard ~thread_id:"t1" |> Result.get_ok in
  let image =
    Input.User_image (Input.Url_ref { value = "https://example.test/a.png"; mime_type = None })
  in
  let entry ~received_at blocks =
    { Entry.speaker = Masc.Keeper_input_speaker.Person Masc.Keeper_input_speaker.Owner
    ; writer =
        Entry.speaker_writer ~accounts_off:(fun () -> true) ~dashboard_sender:None
          ~surface:(Masc.Surface_ref.Dashboard { session_id = None }) ~reply_to
          Masc.Keeper_input_speaker.Owner
    ; surface = Masc.Surface_ref.Dashboard { session_id = None }
    ; received_at
    ; reply_to
    ; quoted = []
    ; blocks
    }
  in
  let blocks =
    Entry.render ~marker
      [ entry ~received_at:1_766_000_000. [ Input.User_text "봐줘" ]
      ; entry ~received_at:1_766_000_060. [ image; Input.User_text "이 그림" ]
      ]
  in
  check bool "the second tag sits between the first text and the picture" true
    (blocks
     = [ Input.User_text
           (host ^ "[1/2 · local_request · dashboard · 2025-12-17T19:33:20Z · reply: dashboard]\n봐줘\n\n"
            ^ host ^ "[2/2 · local_request · dashboard · 2025-12-17T19:34:20Z · reply: dashboard]")
       ; image
       ; Input.User_text "이 그림"
       ]);
  check bool "a turn with media is sent as its blocks" true
    (snd (Entry.prompt_and_blocks blocks) = blocks)
;;

let passive (message : Store.chat_message) =
  { message with disposition = Store.Passive_row }

let test_passive_rows_are_not_recent_direct_lines () =
  (* The passive rows are newer than the direct line, so a limit applied
     before the filter would keep only them. *)
  let messages =
    [ msg ~id:"direct" ~role:Store.Role.User ~ts:10.0 "direct line"
    ; passive (msg ~id:"p1" ~role:Store.Role.User ~ts:11.0 "overheard one")
    ; passive (msg ~id:"p2" ~role:Store.Role.User ~ts:12.0 "overheard two")
    ]
  in
  check (list string) "passive rows are filtered before the limit"
    [ "direct line" ]
    (List.map
       (fun (line : MS.recent_direct_line) -> line.content)
       (MS.recent_direct_conversation_of_messages ~limit:1 messages))
;;

let test_passive_row_is_in_no_pending_lane () =
  (* The writer gives a passive row no mention; the lanes leave one out even if
     a stored row carries a mention or an operator speaker. *)
  let mentioning = msg ~id:"p1" ~role:Store.Role.User "@alice overheard" in
  let from_owner =
    msg ~id:"p2" ~role:Store.Role.User ~speaker:owner "overheard from the operator"
  in
  check int "as conversation both rows are pending" 2
    (List.length
       (MS.pending_messages_of_messages ~targets [ mentioning; from_owner ]));
  check int "as passive rows neither is" 0
    (List.length
       (MS.pending_messages_of_messages ~targets
          [ passive mentioning; passive from_owner ]))
;;

let test_unrelated_assistant_does_not_clear_pending () =
  let lane =
    [ msg ~id:"m1" ~role:Store.Role.User "@alice a"
    ; msg ~id:"m2" ~role:Store.Role.User ~speaker:owner "status?"
    ; msg ~id:"a1" ~role:Store.Role.Assistant "unrelated output"
    ]
  in
  check (list string) "unrelated assistant keeps mention pending" [ "@alice a" ]
    (contents (pending_mentions lane));
  check (list string) "unrelated assistant keeps scope pending" [ "status?" ]
    (contents (pending_scope lane))
;;

let test_ack_clears_only_injected_prefix () =
  let lane =
    [ msg ~id:"m1" ~role:Store.Role.User "@alice first"
    ; msg ~id:"m2" ~role:Store.Role.User ~speaker:owner "second"
    ; msg ~id:"m3" ~role:Store.Role.User "@alice arrived during turn"
    ]
  in
  let pending = MS.pending_messages_of_messages ~ack_id:"m2" ~targets lane in
  check (list string) "only rows after exact ack remain"
    [ "@alice arrived during turn" ]
    (List.map (fun (message : MS.pending_message) -> message.content) pending)
;;

(* RFC turn-rolls-over-when-one-turn-overflows-the-window, R6. A turn that
   rolled over leaves the lane's cursor where it was, so the next observation
   shows the same rows to the turn that takes the work up: a broadcast
   mention's text lives only in its row. A turn that completed moves the
   cursor past the last row it was shown. *)
let test_a_rolled_over_turn_leaves_its_rows_pending () =
  let lane =
    [ msg ~id:"m1" ~role:Store.Role.User "@alice take this"
    ; msg ~id:"m2" ~role:Store.Role.User "@alice and this"
    ]
  in
  let meta =
    match Masc_test_deps.meta_of_json_fixture (`Assoc [ "name", `String "alice" ]) with
    | Ok meta -> meta
    | Error detail -> failf "keeper meta fixture failed: %s" detail
  in
  let shown = MS.pending_messages_of_messages ~targets lane in
  let ids (pending : MS.pending_message list) =
    List.map (fun (message : MS.pending_message) -> message.message_id) pending
  in
  check (list string) "the turn is shown both rows" [ "m1"; "m2" ] (ids shown);
  let after stop_reason =
    Masc.Keeper_unified_turn_success.For_testing.acknowledge_pending_messages ~stop_reason meta
      shown
  in
  let rolled =
    after
      (Runtime_agent.Rolled_over
         { turns_used = 3; provider_turn_ordinal = 2; peak_tokens = 401_000; input_limit = 400_000 })
  in
  check (option string) "a rolled-over turn leaves the cursor"
    meta.runtime.message_scope_ack_id rolled.runtime.message_scope_ack_id;
  check (list string) "the next observation shows the same rows" [ "m1"; "m2" ]
    (ids (MS.pending_messages_of_messages ?ack_id:rolled.runtime.message_scope_ack_id ~targets lane));
  let completed = after (Runtime_agent.Completed { provider_turn_ordinal = 4 }) in
  check (option string) "a completed turn moves the cursor past the last row it was shown"
    (Some "m2") completed.runtime.message_scope_ack_id;
  check (list string) "and the next observation shows none of them" []
    (ids
       (MS.pending_messages_of_messages ?ack_id:completed.runtime.message_scope_ack_id ~targets
          lane))
;;

let test_all_pending_rows_preserve_source_order_without_cap () =
  let lane =
    List.init 20 (fun index ->
      msg
        ~id:(Printf.sprintf "m%d" index)
        ~role:Store.Role.User
        (Printf.sprintf "@alice message-%d" index))
  in
  let pending = MS.pending_messages_of_messages ~targets lane in
  check int "no fixed pending cap" 20 (List.length pending);
  check (list string) "source order preserved"
    (List.init 20 (fun index -> Printf.sprintf "message-%d" index))
    (List.map
       (fun (message : MS.pending_message) ->
          String.sub message.content 7 (String.length message.content - 7))
       pending)
;;

(* Other people write the mentions, and the turn that reads them runs on the
   owner's Runtime. *)
let test_mentions_do_not_size_a_persons_turn () =
  let base_path = Filename.temp_dir "mention-scope-person" "" in
  Fun.protect ~finally:(fun () -> Masc_test_deps.cleanup_test_workspace base_path) @@ fun () ->
  Masc_test_rbac_fixture.with_fixture_eio ~base_path ~operator_keepers:[ "alice" ] (fun people ->
    let person = "kp-mention-scope" in
    Masc_test_rbac_fixture.create_person_keeper people ~owner:people.worker_user_id
      ~keeper_id:"mention-scope" ~engine_name:person;
    let somebody = Option.get (Masc.Keeper_identity.Keeper_id.of_string "somebody") in
    let long = String.concat "\n" (List.init 4000 (Printf.sprintf "line %d")) in
    let config = Masc.Workspace.default_config base_path in
    let shown name =
      let append ?(key = fun request -> Keeper_chat_delivery_identity.Workspace_message request)
            index ~content ~speaker =
        let request =
          Keeper_chat_delivery_identity.Request_id.of_string (Printf.sprintf "%s-%d" name index)
          |> Result.get_ok
        in
        match
          Store.append_user_message_once ~base_dir:base_path ~keeper_name:name
            ~delivery_key:(key request)
            ~content ~surface:Masc.Surface_ref.Agent ~speaker ()
        with
        | Ok _ -> ()
        | Error detail -> fail detail
      in
      let from_owner = append ~key:(fun request -> Keeper_chat_delivery_identity.Operation request) in
      from_owner 0 ~content:long ~speaker:(Store.agent_session_speaker "owner-session");
      from_owner 9 ~content:(Printf.sprintf "@%s %s" name long)
        ~speaker:(Store.agent_session_speaker "owner-session");
      List.iter
        (fun index ->
          append index ~speaker:(Store.keeper_speaker somebody)
            ~content:(Printf.sprintf "@%s message %d\n%s" name index long))
        [ 1; 2; 3 ];
      let meta =
        Masc_test_deps.meta_of_json_fixture
          (`Assoc [ "name", `String name; "trace_id", `String ("trace-" ^ name) ])
        |> Result.get_ok
      in
      fst (MS.collect_message_scope_and_fleet ~config ~meta ~fleet_limit:2)
    in
    let mine = shown person in
    check (list string) "the owner's own line is whole" [ long ]
      (contents (MS.pairs_of_kind MS.Scope mine));
    check (list int) "the row after the ones left out says how many" [ 0; 0; 1; 0 ]
      (List.map (fun (message : MS.pending_message) -> message.skipped_before) mine);
    let named, mentions =
      List.partition (fun text -> String.length text > String.length long)
        (contents (MS.pairs_of_kind MS.Mention mine))
    in
    check int "nor is the owner's line cut that names the Keeper" 1 (List.length named);
    check (list string) "the newest mentions, in order"
      [ Printf.sprintf "@%s message 2 line 0" person; Printf.sprintf "@%s message 3 line 0" person ]
      (List.map (fun text -> String.sub text 0 (String.length person + 18)) mentions);
    check bool "each is one short line" true
      (List.for_all (fun text -> String.length text < 700 && not (String.contains text '\n')) mentions);
    let operators = contents (MS.pairs_of_kind MS.Mention (shown "alice")) in
    check int "an operator's Keeper is shown them all" 4 (List.length operators);
    check bool "and whole" true
      (List.for_all (fun text -> String.length text > String.length long) operators))
;;

let test_index_preserves_historical_answers_and_first_ack () =
  let module Index = Masc.Keeper_chat_observation_index in
  let module Identity = Keeper_chat_delivery_identity in
  let request = Identity.Request_id.of_string "replayed-delivery" |> Result.get_ok in
  let provenance slot = Some { Identity.delivery_key = Identity.Operation request; transcript_slot = slot } in
  let answered =
    { (msg ~role:Store.Role.Assistant ~id:"answered" "done") with
      delivery_provenance = provenance Identity.Terminal_result }
  in
  let answered_turn = msg ~role:Store.Role.Assistant ~id:"answered-turn" ~turn_ref:(turn_ref 3) "done" in
  let ack = msg ~role:Store.Role.System ~id:"ack" "checkpoint" in
  let prefix = Index.of_messages [ answered; answered_turn; ack ] in
  let replay =
    { (msg ~role:Store.Role.User ~id:"replay" "@alice repeated delivery") with
      delivery_provenance = provenance Identity.Accepted_user }
  in
  let fresh = msg ~role:Store.Role.User ~id:"fresh" "@alice new request" in
  let suffix =
    [ replay; msg ~role:Store.Role.User ~id:"turn-replay" ~turn_ref:(turn_ref 3) "@alice repeated turn"
    ; fresh; ack; msg ~role:Store.Role.User ~id:"last" "@alice last request" ]
  in
  let index = Index.append prefix suffix in
  let ids rows = List.map (fun (m : Store.chat_message) -> m.id) rows in
  check (list string) "old answers suppress replay after the first duplicate ack"
    [ "fresh"; "last" ] (ids (Index.pending_users ~ack_id:"ack" index));
  check (list string) "appending does not mutate an older reader snapshot"
    [] (ids (Index.pending_users prefix));
  let missing = Index.of_messages [ fresh; ack ] in
  check (list string) "missing acknowledgement retains older pending input"
    [ "fresh" ] (ids (Index.pending_users ~ack_id:"absent" missing));
  let completed = Index.append index [ msg ~role:Store.Role.Assistant ~id:"future-answer" ~turn_ref:(turn_ref 5) "done" ] in
  let late = Index.append completed [ msg ~role:Store.Role.User ~id:"late-replay" ~turn_ref:(turn_ref 5) "@alice replay" ] in
  check (list string) "answers added after the first load also suppress later replay"
    [ "fresh"; "last" ] (ids (Index.pending_users ~ack_id:"ack" late))
;;

let test_fleet_before_ack_and_changed_targets () =
  let surface = Some Masc.Surface_ref.Broadcast in
  let broadcast = msg ~role:Store.Role.User ~id:"broadcast" ~surface
      ~speaker:keeper_speaker "deployment completed" in
  let directed = msg ~role:Store.Role.User ~id:"directed" ~surface
      ~speaker:keeper_speaker "@bob please check the deployment" in
  let direct = msg ~role:Store.Role.User ~id:"direct" ~surface:agent_surface
      ~speaker:owner "what is next?" in
  let ack = msg ~role:Store.Role.System ~id:"ack" "checkpoint" in
  let primary = { directed with id = "primary"; surface = agent_surface; speaker = external_ } in
  let messages = [ broadcast; direct; directed; ack ] in
  check (list string) "a primary mention remains addressed after its alias changes"
    [] (fleet_contents (fleet ~limit:1 [ primary ]));
  let fleet_ids targets =
    MS.fleet_messages_of_messages ~limit:1 ~targets messages
    |> List.map (fun (f : MS.fleet_message) -> f.fleet_message_id)
  in
  check (list string) "a stored copy for another Keeper cannot displace an announcement"
    [ broadcast.id ] (fleet_ids targets);
  check (list string) "changing aliases never turns a mention into fleet context"
    [ broadcast.id ] (fleet_ids [ "bob" ]);
  check (list string) "the named recipient still sees the pending request"
    [ directed.content ]
    (MS.pending_messages_of_messages ~targets:[ "bob" ] [ directed ]
     |> MS.pairs_of_kind MS.Mention |> contents);
  check (list string) "ack still controls the reactive lane independently" []
    (MS.pending_messages_of_messages ~ack_id:"ack" ~targets:[ "bob" ] messages
     |> MS.pairs_of_kind MS.Mention |> contents);
  check (list string) "broadcast copies cannot crowd direct-chat continuity"
    [ direct.content ]
    (MS.recent_direct_conversation_of_messages ~limit:1 messages
     |> List.map (fun (line : MS.recent_direct_line) -> line.content))
;;

let () =
  run "keeper_mention_scope"
    [ ( "boundary_mention_match"
      , [ test_case "plain" `Quick test_plain_mention
        ; test_case "alicex_not_matched" `Quick test_alicex_not_matched
        ; test_case "email_not_matched" `Quick test_email_not_matched
        ; test_case "case_insensitive" `Quick test_case_insensitive
        ; test_case "trailing_punct" `Quick test_trailing_punct
        ; test_case "no_mention" `Quick test_no_mention
        ; test_case "empty_targets" `Quick test_empty_targets
        ] )
    ; ( "pending_mention_lane"
      , [ test_case "unanswered_pending" `Quick test_unanswered_mention_is_pending
        ; test_case "answered_cleared" `Quick test_answered_mention_is_cleared
        ; test_case "rementioned_pending" `Quick test_rementioned_after_reply_is_pending
        ; test_case "assistant_self_ignored" `Quick test_assistant_self_mention_ignored
        ; test_case "empty_carrier_row_not_an_answer" `Quick
            test_empty_carrier_row_does_not_answer_the_delivery
        ] )
    ; ( "pending_scope_lane"
      , [ test_case "owner_unmentioned_is_scope" `Quick test_owner_unmentioned_line_is_scope
        ; test_case "owner_mention_not_scope" `Quick test_owner_mention_is_not_scope
        ; test_case "external_unmentioned_ignored" `Quick test_external_unmentioned_is_not_scope
        ; test_case "answered_owner_cleared" `Quick test_answered_owner_line_is_cleared
        ] )
    ; ( "causal_acknowledgement"
      , [ test_case "skewed_clock_cannot_unanswer" `Quick test_skewed_clock_cannot_unanswer
        ; test_case "ts_fuzz_invariant" `Quick test_ts_fuzz_does_not_change_pending
        ; test_case "tool_lines_do_not_clear" `Quick test_tool_lines_do_not_clear
        ; test_case "transport_failure_does_not_clear" `Quick
            test_transport_failure_does_not_clear
        ; test_case "voice_audio_self_output_not_recent_context" `Quick
            test_voice_audio_self_output_is_not_recent_context
        ; test_case "operator_reply_is_an_operator_line" `Quick
            test_operator_reply_is_an_operator_line
        ; test_case "passive_rows_are_not_recent_direct_lines" `Quick
            test_passive_rows_are_not_recent_direct_lines
        ; test_case "only the admitted operation omits its own input" `Quick
            test_recent_input_is_scoped_by_operation
        ; test_case "a batch reaches every runtime as one tagged text" `Quick
            test_a_batch_reaches_every_runtime_as_one_tagged_text
        ; test_case "an input that opens with media is tagged before it" `Quick
            test_an_input_that_opens_with_media_is_tagged_before_it
        ; test_case "a tag value cannot open a line" `Quick
            test_a_tag_value_cannot_open_a_line
        ; test_case "passive_row_is_in_no_pending_lane" `Quick
            test_passive_row_is_in_no_pending_lane
        ; test_case "unrelated_assistant_does_not_clear" `Quick
            test_unrelated_assistant_does_not_clear_pending
        ; test_case "indexed historical answers and first ack" `Quick
            test_index_preserves_historical_answers_and_first_ack
        ; test_case "fleet before ack and changed targets" `Quick
            test_fleet_before_ack_and_changed_targets
        ; test_case "ack_clears_only_injected_prefix" `Quick
            test_ack_clears_only_injected_prefix
        ; test_case "all_rows_source_order_no_cap" `Quick
            test_all_pending_rows_preserve_source_order_without_cap
        ; test_case "mentions do not size a person's turn" `Quick
            test_mentions_do_not_size_a_persons_turn
        ; test_case "a rolled-over turn leaves its rows pending" `Quick
            test_a_rolled_over_turn_leaves_its_rows_pending
        ] )
    ; ( "fleet_messages"
      , [ test_case "projected_broadcast_reaches_layer" `Quick
            test_projected_broadcast_reaches_the_layer
        ; test_case "addressed_row_not_fleet" `Quick test_addressed_row_is_not_fleet
        ; test_case "owner_row_not_fleet" `Quick test_owner_row_is_not_fleet
        ; test_case "browser operator broadcast remains in its existing delivery lane" `Quick
            test_browser_operator_broadcast_is_ambient_until_mentioned
        ; test_case "keeper_direct_row_scope_not_fleet" `Quick
            test_keeper_direct_row_is_scope_not_fleet
        ; test_case "keeper_broadcast_row_fleet_not_scope" `Quick
            test_keeper_broadcast_row_is_fleet_not_scope
        ; test_case "connector_row_not_fleet" `Quick test_connector_row_is_not_fleet
        ; test_case "own_assistant_not_fleet" `Quick test_own_assistant_line_is_not_fleet
        ; test_case "zero_limit_disables" `Quick test_zero_limit_disables_the_layer
        ; test_case "limit_keeps_newest_in_order" `Quick
            test_limit_keeps_the_newest_in_arrival_order
        ; test_case "rows_partition_across_lanes_and_fleet" `Quick
            test_rows_partition_across_lanes_and_fleet
        ] )
    ]
;;
