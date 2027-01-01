(* The Slack gateway with the real zone in {!Slack_sender_gate_rig}.
   A guest's message is a turn of the Keeper's
   chat queue as the owner's is, the turn start judges the guest the gate
   admitted, no fork takes a guest's message, and a thread a guest called is
   joined only for the same invitation. *)

open Alcotest
open Masc
module Rig = Slack_sender_gate_rig
module Gw = Slack_gateway_state

let guest = "U0GUEST1"

let ok_or_fail = function
  | Ok value -> value
  | Error (_ : Authz_id.error) -> fail "not a Slack id"
;;

let guest_subject =
  Authz_slack_guest_event.Person
    { team_id = ok_or_fail (Authz_types.Slack_team_id.of_string Rig.team)
    ; slack_user_id = ok_or_fail (Authz_types.Slack_user_id.of_string guest)
    }
;;

let channel_subject ~team ~channel_id =
  Authz_slack_guest_event.Channel
    { team_id = ok_or_fail (Authz_types.Slack_team_id.of_string team)
    ; channel_id = ok_or_fail (Authz_types.Slack_channel_id.of_string channel_id)
    }
;;

let slack_route (asked : Rig.asked) =
  match asked.delivery.continuation_channel with
  | Keeper_continuation_channel.Slack { channel_id; thread_ts; user_id; _ } ->
    channel_id, thread_ts, user_id
  | Keeper_continuation_channel.Dashboard _ | Keeper_continuation_channel.Discord _
  | Keeper_continuation_channel.Telegram _ | Keeper_continuation_channel.Imessage _
  | Keeper_continuation_channel.Gate _ | Keeper_continuation_channel.Keeper _
  | Keeper_continuation_channel.Unrouted _ -> fail "not a Slack turn"
;;

(* Who wrote a queued turn, where, and what. Oldest first. *)
let turns (rig : Rig.t) =
  List.rev_map
    (fun (asked : Rig.asked) ->
      let channel_id, (_ : string option), user_id = slack_route asked in
      String.concat " | " [ channel_id; user_id; asked.content ])
    !(rig.asked)
;;

let writer_label = function
  | Slack_turn_admission_laws.Allowed (_ : Authz_types.User_id.t) -> "allowed"
  | Slack_turn_admission_laws.Guest -> "guest"
  | Slack_turn_admission_laws.Refused -> "refused"
  | Slack_turn_admission_laws.Zone_unreadable -> "zone unreadable"
  | Slack_turn_admission_laws.Links_off -> "links off"
  | Slack_turn_admission_laws.No_environment -> "no environment"
  | Slack_turn_admission_laws.Not_slack -> "not slack"
;;

(* What the turn start judges each queued turn's writer to be, from the
   continuation the gateway wrote. Oldest first. *)
let judged_at_turn_start (rig : Rig.t) =
  List.rev_map
    (fun (asked : Rig.asked) ->
      writer_label
        (Keeper_chat_writer.of_route ~keeper_name:Rig.keeper
           (Some asked.delivery.continuation_channel)))
    !(rig.asked)
;;

let offered_to_a_fork (rig : Rig.t) =
  List.rev_map
    (fun (asked : Rig.asked) -> Option.is_some asked.delivery.fork_candidate)
    !(rig.asked)
;;

(* A guest writes to the Keeper's own app in a direct message: the message
   is a turn of the Keeper's chat queue, kept in its attention record and
   marked as received, with no directory lookup or persisted display name. *)
let a_guest_s_direct_message_is_a_turn () =
  Rig.with_rig @@ fun rig ->
  let (_ : string) = Rig.grant_guest rig guest_subject in
  let dm =
    Rig.message ~channel_id:"D0GUEST" ~thread_ts:None ~conversation:(Some Gw.Direct_message)
      ~team_id:(Some Rig.team) ~mentions_bot:false ~user_id:guest ~ts:"1710000000.000201" ()
  in
  check string "acknowledged once queued" "durable" (Rig.receipt_label (rig.own_app dm));
  rig.drain ();
  check (list string) "one turn" [ "D0GUEST | U0GUEST1 | wake the keeper" ] (turns rig);
  check (list string) "a guest at the turn start" [ "guest" ] (judged_at_turn_start rig);
  check int "its attention row is kept" 1 (fst (rig.kept ()));
  check int "one receipt reaction" 1 !(rig.marked);
  check (list string) "no lookup" [] !(rig.looked_up);
  check (option string) "no name on disk" None (rig.remembered guest);
  check (list string) "no notice" [] !(rig.ephemerals)
;;

(* The app's Messages tab is a direct message at the gate and in
   the continuation. The turn start finds there the person's grant the gate
   admitted by, so the writer stays a guest, and a reply in a thread of the
   tab is a turn of the thread the first one joined. *)
let the_messages_tab_is_a_guest_s_turn () =
  Rig.with_rig @@ fun rig ->
  let (_ : string) = Rig.grant_guest rig guest_subject in
  let root = "1710000000.000701" in
  let in_tab ~thread_ts ~ts =
    let submit =
      if Option.is_some thread_ts then rig.own_app_thread ?bot_user_id:None else rig.own_app
    in
    Rig.receipt_label
      (submit
         (Rig.message ~channel_id:"D0HOME" ~thread_ts ~conversation:(Some Gw.App_home_messages)
            ~team_id:(Some Rig.team) ~mentions_bot:(Option.is_none thread_ts) ~user_id:guest ~ts ()))
  in
  check string "a message" "durable" (in_tab ~thread_ts:None ~ts:root);
  check string "a reply in its thread" "durable"
    (in_tab ~thread_ts:(Some root) ~ts:"1710000000.000702");
  rig.drain ();
  check int "two turns" 2 (List.length !(rig.asked));
  check (list string) "both guests at the turn start" [ "guest"; "guest" ] (judged_at_turn_start rig)
;;

(* Slack sends a [message] and an [app_mention] for one mention: both name
   one operation, as the owner's do. *)
let both_events_of_a_guest_s_mention_are_one_operation () =
  Rig.with_rig @@ fun rig ->
  let (_ : string) = Rig.grant_guest rig guest_subject in
  let ts = "1710000000.000203" in
  check string "the message" "durable"
    (Rig.receipt_label (rig.submit (Rig.message ~thread_ts:None ~user_id:guest ~ts ())));
  check string "its app_mention" "durable"
    (Rig.receipt_label
       (rig.submit
          (Gw.App_mention
             { conversation = None; channel_id = Rig.channel; thread_ts = None; user_id = guest; user_name = None
             ; text = "wake the keeper"; blocks = Slack_block_text.none; ts; bot_id = None; files = []
             ; team_id = Some Rig.team
             ; sender_team_id = Some Rig.team })));
  rig.drain ();
  check int "one operation" 1
    (List.length
       (List.sort_uniq String.compare
          (List.map (fun (asked : Rig.asked) -> asked.operation_id) !(rig.asked))))
;;

let channel_membership_never_admits () =
  Rig.with_rig @@ fun rig ->
  let (_ : string) =
    Rig.grant_guest ~draw:"grant-channel" rig
      (channel_subject ~team:Rig.team ~channel_id:Rig.channel)
  in
  let (_ : string) =
    Rig.grant_guest ~draw:"grant-dm" rig (channel_subject ~team:Rig.team ~channel_id:"D0GUEST")
  in
  let stranger = "U0STRANGER" in
  check string "a mention in the channel" "sender_not_linked"
    (Rig.receipt_label (rig.submit (Rig.message ~thread_ts:None ~user_id:stranger ~ts:"1710000000.001001" ())));
  let to_app conversation ~ts =
    Rig.receipt_label
      (rig.own_app
         (Rig.message ~channel_id:"D0GUEST" ~thread_ts:None ~conversation:(Some conversation)
            ~team_id:(Some Rig.team) ~mentions_bot:false ~user_id:stranger ~ts ()))
  in
  check string "a direct message" "sender_not_linked"
    (to_app Gw.Direct_message ~ts:"1710000000.001002");
  check string "the Messages tab" "sender_not_linked"
    (to_app Gw.App_home_messages ~ts:"1710000000.001003");
  rig.drain ();
  check int "no turns" 0 !(rig.turns)
;;

(* A busy Keeper may hand a channel message to a fork. A guest's waits for
   the Keeper's turn: a fork walk carries no writer, and would answer the
   guest as the owner. *)
let no_fork_takes_a_guest_s_message () =
  Rig.with_rig @@ fun rig ->
  let (_ : string) = Rig.grant_guest rig guest_subject in
  let in_channel ~user_id ~ts =
    Rig.receipt_label
      (rig.with_bot
         (Rig.message ~thread_ts:None ~conversation:(Some Gw.Public_channel)
            ~team_id:(Some Rig.team) ~user_id ~ts ()))
  in
  check string "the owner" "durable" (in_channel ~user_id:"U0ADMIN1" ~ts:"1710000000.001201");
  check string "a guest" "durable" (in_channel ~user_id:guest ~ts:"1710000000.001202");
  rig.drain ();
  check (list bool) "only the owner's is offered to a fork" [ true; false ] (offered_to_a_fork rig)
;;

(* A reply in [root]'s thread that mentions nobody. *)
let reply (rig : Rig.t) ?(text = "and one more thing") ~root ~user_id ~ts () =
  Rig.receipt_label
    (rig.thread (Rig.message ~thread_ts:(Some root) ~mentions_bot:false ~text ~user_id ~ts ()))
;;

(* A thread joined by an invitation remains ambient to other writers,
   including the owner until the owner explicitly calls the Keeper. *)
let a_thread_a_guest_called_is_joined () =
  Rig.with_rig @@ fun rig ->
  let (_ : string) = Rig.grant_guest rig guest_subject in
  let root = "1710000000.000301" in
  check string "the call" "durable"
    (Rig.receipt_label (rig.submit (Rig.message ~thread_ts:None ~user_id:guest ~ts:root ())));
  check string "the guest's reply" "durable" (reply rig ~root ~user_id:guest ~ts:"1710000000.000302" ());
  check string "the owner's reply" "durable"
    (reply rig ~root ~user_id:"U0ADMIN1" ~ts:"1710000000.000303" ());
  check string "an unlinked bystander" "sender_not_linked"
    (reply rig ~root ~user_id:"U0STRANGER" ~ts:"1710000000.000304" ());
  check string "a reply where nobody called" "sender_not_linked"
    (reply rig ~root:"1710000000.000400" ~user_id:guest ~ts:"1710000000.000401" ());
  rig.drain ();
  check (list (option string)) "two turns in the thread"
    [ Some root; Some root ]
    (List.rev_map
       (fun (asked : Rig.asked) ->
         let (_ : string), thread_ts, (_ : string) = slack_route asked in
         thread_ts)
       !(rig.asked));
  check (list string) "the writers at the turn start" [ "guest"; "guest" ]
    (judged_at_turn_start rig);
  check (list string) "ambient bystanders receive no notice" [] !(rig.ephemerals)
;;

let a_new_grant_does_not_inherit_a_join () =
  Rig.with_rig @@ fun rig ->
  let first = Rig.grant_guest rig guest_subject in
  let root = "1710000000.000501" in
  let mention ~user_id ~ts =
    Rig.receipt_label (rig.submit (Rig.message ~thread_ts:(Some root) ~user_id ~ts ()))
  in
  check string "the original call" "durable" (mention ~user_id:guest ~ts:"1710000000.000502");
  let visitor = "U0GUEST2" in
  let subject = Authz_slack_guest_event.Person
    { team_id = ok_or_fail (Authz_types.Slack_team_id.of_string Rig.team)
    ; slack_user_id = ok_or_fail (Authz_types.Slack_user_id.of_string visitor) }
  in
  ignore (Rig.grant_guest ~draw:"grant-visitor" rig subject);
  check string "another guest joins independently" "sender_not_linked"
    (reply rig ~root ~user_id:visitor ~ts:"1710000000.000503" ());
  Authz_slack_guest.revoke rig.fixture.zone ~author:rig.fixture.admin_user_id
    (ok_or_fail (Authz_types.Slack_guest_grant_id.of_string first)) |> Result.get_ok;
  ignore (Rig.grant_guest ~draw:"grant-again" rig guest_subject);
  check string "a replay cannot transfer the original call to the new invitation"
    "sender_not_allowed" (mention ~user_id:guest ~ts:"1710000000.000502");
  check string "the same account has a different grant" "sender_not_linked"
    (reply rig ~root ~user_id:guest ~ts:"1710000000.000504" ());
  check string "the new grant calls explicitly" "durable"
    (mention ~user_id:guest ~ts:"1710000000.000505");
  check string "and can follow up" "durable"
    (reply rig ~root ~user_id:guest ~ts:"1710000000.000506" ());
  rig.drain ();
  check (list string) "only the replacement's turns are still authorized"
    [ "refused"; "guest"; "guest" ] (judged_at_turn_start rig)
;;

(* A guest calls the Keeper by a mention: a channel message that mentions
   no bot goes to the ambient lane, which takes no guest, and nothing of it
   is kept. *)
let a_guest_s_unmentioned_channel_message_is_not_kept () =
  Rig.with_rig @@ fun rig ->
  let (_ : string) = Rig.grant_guest rig guest_subject in
  check string "turned away" "sender_not_linked"
    (Rig.receipt_label
       (rig.ambient
          (Rig.message ~thread_ts:None ~mentions_bot:false ~user_id:guest ~ts:"1710000000.001301" ())));
  rig.drain ();
  check int "no turn" 0 !(rig.turns);
  check (pair int int) "nothing kept" (0, 0) (rig.kept ());
  check (list string) "nobody is told" [] !(rig.ephemerals)
;;

let mention_patch_id = "partner-requests"

let save_mention_document (rig : Rig.t) toml =
  let config = Workspace.default_config rig.fixture.base_path in
  let owner = Patchbay_toml.Owner.of_string (Authz_types.User_id.to_string rig.fixture.admin_user_id) in
  match Patchbay_patch_store.save ~config ~caller:(Patchbay_toml.Operator owner)
          ~id:mention_patch_id ~replaces:Whatever_is_stored ~toml with
  | Saved _ -> ()
  | Save_validation_failure detail | Save_authority_denied detail | Save_jack_refused detail
  | Save_already_exists detail | Save_revision_conflict detail -> fail detail
  | Save_walk_law_failure _ -> fail "invalid guest path"
  | Save_storage_failure _ -> fail "guest path could not be stored"
;;

let mention_file (rig : Rig.t) =
  let base_path = rig.fixture.base_path in
  let config_root = Config_dir_resolver.config_root_path_for_base_path ~base_path in
  Patchbay_toml.patch_file_path ~config_root ~id:mention_patch_id
;;

let read_mention_document rig =
  In_channel.with_open_bin (mention_file rig) In_channel.input_all
;;

let mention_patch rig ~enabled ~selection =
  let toml = Printf.sprintf {|[patch]
name = "Partner requests"
operator_authority = true
enabled = %b
[[cables]]
id = "receive"
from = "keeper:luna.out.connector_message"
to = "keeper:luna.in.connector_turn"
when = %S
[[cables]]
id = "reply"
from = "keeper:luna.out.connector_answer"
to = "keeper:luna.in.connector_reply"
when = "writer:guest"
review = ""
|} enabled selection in
  save_mention_document rig toml
;;

let older_reader_keeps_the_list_and_reply () =
  Rig.with_rig @@ fun rig ->
  let id = mention_patch_id in
  mention_patch rig ~enabled:true ~selection:"writer:guest;slack_mention:C123:U0ROBOT";
  let raw = read_mention_document rig in
  (* The strict TOML reader from before generations sees the exact file
     on disk. A draft also uses this reader, even if it copies the header. *)
  let older = Result.get_ok (Patchbay_toml.parse_toml ~id raw) in
  let stored = Result.get_ok (Patchbay_toml.parse_stored ~id raw) in
  let open Patchbay_connector_path in
  let carried = function
    | Carried { cable; _ } -> cable
    | Turned_off _ | Filtered _ | Not_wired -> fail "expected an open guest path"
  in
  let request patch =
    let cable = carried (message_path ~keeper_name:Rig.keeper ~writer:Guest [patch]) in
    Option.get (Patchbay_signal.slack_mentions cable.filter)
  in
  check bool "same member is allowed on the older server" true
    (Patchbay_slack_mentions.allows (request older) ~channel_id:"C123" ~user_id:Rig.robot);
  check bool "other members are still excluded" false
    (Patchbay_slack_mentions.allows (request older) ~channel_id:"C123" ~user_id:"UOTHER");
  let answer = carried (answer_path ~keeper_name:Rig.keeper ~writer:Guest [older]) in
  check string "the reply cable is still connected" "reply" answer.id;
  let generation patch = Patchbay_slack_mentions.generation (request patch) in
  check bool "only the stored reader restores the identity" true (Option.is_some (generation stored));
  check (option string) "drafts never choose the identity" None (generation older);
  let editable = Patchbay_toml.to_toml_string stored in
  let legacy = Result.get_ok (Patchbay_toml.parse_stored ~id editable) in
  check (option string) "an unversioned list remains readable" None (generation legacy);
  check bool "damaged metadata cannot turn into an unversioned grant" true
    (Result.is_error (Patchbay_toml.parse_stored ~id ("# masc.slack-mentions {}\n" ^ editable)))
;;

let bot_mention ?(channel = Rig.channel) ?(user = Rig.robot) ?(workspace = Rig.team) ?(bot = "B0PARTNER")
    ?(profile = []) ?(channel_type = Some "channel") ?thread ts =
  let payload =
    `Assoc
      ([ "type", `String "app_mention"; "user", `String user; "channel", `String channel
       ; "text", `String "<@UOWNBOT> please review"; "ts", `String ts
       ; "bot_id", `String bot; "username", `String "Same Name"
       ; "bot_profile", `Assoc [ "id", `String bot; "team_id", `String workspace ] ]
       @ profile
       @ Option.fold ~none:[] ~some:(fun kind -> [ "channel_type", `String kind ]) channel_type
       @ Option.fold ~none:[] ~some:(fun root -> [ "thread_ts", `String root ]) thread)
  in
  match Gw.decode_event ~bot_user_id:(Some Rig.own_bot) ~team_id:(Some Rig.team)
          ~event_type:"app_mention" ~payload with
  | Ok event -> event
  | Error detail -> fail detail
;;

let mention_receipts_follow_patch_reads () =
  Rig.with_rig @@ fun rig ->
  let base_path = rig.fixture.base_path in
  let config_root = Config_dir_resolver.config_root_path_for_base_path ~base_path in
  let dir = Patchbay_toml.patches_dir ~config_root in
  let selection = "writer:guest;slack_mention:C123:U0ROBOT,U0NEW" in
  mention_patch rig ~enabled:true ~selection;
  let acks = ref [] in
  let send envelope event =
    Slack_socket_client.For_testing.deliver ~admit:rig.with_bot
      ~send_ack:(fun id -> acks := id :: !acks)
      { envelope_id = Some envelope; event }
    |> Rig.receipt_label
  in
  let bot = bot_mention "1710000000.000810" in
  let human = Rig.message ~user_id:"U0NEW" ~thread_ts:None ~mentions_bot:true
      ~conversation:(Some Gw.Public_channel) ~ts:"1710000000.000811" () in
  let unreadable f =
    let away = dir ^ ".away" in
    Unix.rename dir away;
    Out_channel.with_open_bin dir ignore;
    Fun.protect ~finally:(fun () -> Unix.unlink dir; Unix.rename away dir) f
  in
  unreadable (fun () ->
    check string "bot retry" "retryable" (send "bot" bot);
    check string "human retry" "retryable" (send "human" human));
  check (list string) "no positive receipt for I/O failure" [] !acks;
  let broken = Filename.concat dir "broken.toml" in
  Out_channel.with_open_bin broken (fun out -> output_string out "[patch");
  check string "invalid wiring calls for repair" "sender_unjudged" (send "invalid" bot);
  check string "no invitation suggestion on invalid wiring" "sender_unjudged" (send "bad" human);
  Unix.unlink broken;
  rig.drain ();
  check (list string) "only static refusals acknowledged" ["bad"; "invalid"] !acks;
  check (list string) "no notice" [] !(rig.ephemerals);
  check int "no original or bot reservation" 0 (fst (rig.kept ()));
  check string "same bot event can recover" "durable" (send "retry" bot);
  check string "repeat after lost ACK" "durable" (send "duplicate" bot);
  check string "human can recover" "durable" (send "person" human);
  rig.drain ();
  check int "one original per event" 2 (fst (rig.kept ()));
  check (list string) "successful receipts" ["person"; "duplicate"; "retry"; "bad"; "invalid"] !acks;
  unreadable (fun () ->
    check bool "queued writers could not be verified" true
      (List.for_all (String.equal "zone unreadable") (judged_at_turn_start rig)));
  check bool "unchanged registration still usable after recovery" true
    (List.for_all (String.equal "guest") (judged_at_turn_start rig))
;;

let registration_after_an_unversioned_save () =
  Rig.with_rig @@ fun rig ->
  let id = mention_patch_id in
  let selection = "writer:guest;slack_mention:C123:U0ROBOT" in
  mention_patch rig ~enabled:true ~selection;
  let stored () = Result.get_ok (Patchbay_toml.parse_stored ~id (read_mention_document rig)) in
  let issued () = List.exists (fun (c : Patchbay_signal.cable) ->
    Option.is_some (Option.bind (Patchbay_signal.slack_mentions c.filter)
      Patchbay_slack_mentions.generation)) (stored ()).cables in
  let send ts = Rig.receipt_label (rig.with_bot (bot_mention ts)) in
  let environment = Runtime_account_access.keeper_access_environment () in
  let may_post = Slack_sender_access.may_post_guest_reply environment ~keeper:Rig.keeper
      ~app_workspace:(Some Rig.team) in
  check string "first registration" "durable" (send "1710000000.000830");
  rig.drain ();
  let prior = (List.hd !(rig.asked)).delivery.continuation_channel in
  (* The preceding writer saved only the editable document. Its in-flight
     reference used the same selection but did not identify a grant. *)
  let body = Patchbay_toml.to_toml_string (stored ()) in
  Result.get_ok (Fs_compat.save_file_atomic (mention_file rig) body);
  let place = Slack_sender_access.Channel { team_id = Some Rig.team; channel_id = Rig.channel } in
  let _, owner = Slack_sender_access.decide_with_registration environment ~keeper:Rig.keeper
      ~sender_team_id:(Some Rig.team) ~sender_user_id:"U0ADMIN1" ~place in
  let fields = [ "masc.slack.mention.v1"; Option.get owner; Rig.keeper; "AOWN"; Rig.team;
                 Rig.channel; Rig.robot; id; "receive"; selection ] in
  let v1 = Agent_core_sha256.hex (Yojson.Safe.to_string
    (`List (List.map (fun value -> `String value) fields))) in
  let unversioned = Keeper_continuation_channel.slack ~sender_team_id:(Some Rig.team)
      ~team_id:(Some Rig.team) ~channel_id:Rig.channel ~thread_ts:(Some "1710000000.000831")
      ~user_id:Rig.robot |> Result.get_ok in
  let unversioned = Result.get_ok (Keeper_continuation_channel.with_slack_registration unversioned v1) in
  let stale () =
    List.iter (fun route ->
      check string "no stale turn" "refused" (writer_label
        (Keeper_chat_writer.of_route ~keeper_name:Rig.keeper (Some route)));
      check bool "no stale post" false (may_post route))
      [prior; unversioned]
  in
  stale ();
  check string "unlisted writer" "bot_echo"
    (Rig.receipt_label (rig.with_bot (bot_mention ~user:"UOTHER" "1710000000.000832")));
  check bool "neither rechecks nor other writers issue a grant" false (issued ());
  let left, right = Eio.Fiber.pair
    (fun () -> send "1710000000.000833") (fun () -> send "1710000000.000834") in
  check (pair string string) "both threads admitted" ("durable", "durable") (left, right);
  rig.drain ();
  check bool "the new identity is durable" true (issued ());
  check (list string) "both threads share the new grant" ["refused"; "guest"; "guest"]
    (judged_at_turn_start rig);
  check bool "new answer" true (may_post (List.hd !(rig.asked)).delivery.continuation_channel);
  stale ()
;;

let a_mention_grant_has_one_lifetime () =
  Rig.with_rig @@ fun rig ->
  let first = "writer:guest,linked_person;slack_mention:C123,G456:U0ROBOT,U0NEW" in
  let save selection = mention_patch rig ~enabled:true ~selection in
  let send ts = Rig.receipt_label (rig.with_bot (bot_mention ts)) in
  let may_answer (asked : Rig.asked) =
    Slack_sender_access.may_post_guest_reply (Runtime_account_access.keeper_access_environment ())
      ~keeper:Rig.keeper ~app_workspace:(Some Rig.team) asked.delivery.continuation_channel
  in
  save first;
  let original_document = read_mention_document rig in
  check string "admitted" "durable" (send "1710000000.000820");
  rig.drain ();
  let original = List.hd !(rig.asked) in
  save "writer:linked_person,guest;slack_mention:G456,C123:U0NEW,U0ROBOT";
  check bool "order does not revoke an answer" true (may_answer original);
  check (list string) "order does not revoke a queued turn" ["guest"] (judged_at_turn_start rig);
  save "writer:guest,linked_person;slack_mention:C123,G456:U0NEW";
  save_mention_document rig original_document;
  check (list string) "restore before the next read cannot revive the turn"
    ["refused"] (judged_at_turn_start rig);
  check bool "restoring cannot revive an answer" false (may_answer original);
  check string "a fresh turn in another thread" "durable" (send "1710000000.000821");
  rig.drain ();
  let current = List.hd !(rig.asked) in
  check bool "new grant" true (may_answer current);
  mention_patch rig ~enabled:false ~selection:first;
  save first;
  check bool "off and on is a new lifetime" false (may_answer current)
;;

let bot_handoff () =
  Rig.with_rig @@ fun rig ->
  let selection = "writer:guest;slack_mention:C123:U0ROBOT,UOWNBOT,U0SECOND" in
  let submit event = Rig.receipt_label (rig.with_bot event) in
  let root = "1710000000.000710" in
  let first = bot_mention ~thread:root "1710000000.000711" in
  mention_patch rig ~enabled:true ~selection:"writer:guest,bot";
  check string "a bot writer filter is not an invitation" "bot_echo" (submit first);
  mention_patch rig ~enabled:true ~selection;
  List.iter (fun (what, event) -> check string what "bot_echo" (submit event))
    [ "own bot even if listed", bot_mention ~user:Rig.own_bot "1710000000.000701"
    ; "other user with same display name", bot_mention ~user:"U0THIRD" "1710000000.000702"
    ; "other channel", bot_mention ~channel:Rig.other_channel "1710000000.000703"
    ; "foreign workspace", bot_mention ~workspace:Rig.host_team "1710000000.000704"
    ; "missing user", bot_mention ~user:"" "1710000000.000706"
    ; "DM", bot_mention ~channel:"D0TEST" "1710000000.000707" ];
  check string "conflicting teams are dropped before a workspace lookup" "observational"
    (submit (bot_mention ~profile:[ "user_team", `String Rig.host_team ] "1710000000.000705"));
  rig.drain ();
  check (list string) "no bot notices" [] !(rig.ephemerals);
  check int "no refused bot stored" 0 (fst (rig.kept ()));
  check string "directly mentioned on the selected cable" "durable" (submit first);
  check string "the first event can recover" "durable" (submit first);
  check string "no ping-pong" "bot_thread_reserved" (submit (bot_mention ~thread:root "1710000000.000712"));
  check string "one handoff even between bots" "bot_thread_reserved"
    (submit (bot_mention ~user:"U0SECOND" ~thread:root "1710000000.000713"));
  rig.drain ();
  check int "one durable message" 1 (fst (rig.kept ()));
  check int "one operation" 1
    (List.length (List.sort_uniq String.compare
       (List.map (fun (asked : Rig.asked) -> asked.operation_id) !(rig.asked))));
  let route = (List.hd !(rig.asked)).delivery.continuation_channel in
  let may post =
    post (Runtime_account_access.keeper_access_environment ())
      ~keeper:Rig.keeper ~app_workspace:(Some Rig.team) route
  in
  check bool "answer cable" true (may Slack_sender_access.may_post_guest_reply);
  check bool "no ordinary post" false (may Slack_sender_access.may_post_reply);
  check bool "no approval" false (may Slack_sender_access.may_post_approval);
  check bool "no fork" false (List.exists Fun.id (offered_to_a_fork rig));
  check string "new thread" "durable" (submit (bot_mention "1710000000.000714"));
  check string "the root also reserves its thread" "bot_thread_reserved"
    (submit (bot_mention ~thread:"1710000000.000714" "1710000000.000715"));
  let competing = "1710000000.000730" in
  let left, right =
    Eio.Fiber.pair
      (fun () -> submit (bot_mention ~thread:competing "1710000000.000731"))
      (fun () -> submit (bot_mention ~thread:competing ~user:"U0SECOND" "1710000000.000732"))
  in
  check (list string) "competing handoffs have one winner" [ "bot_thread_reserved"; "durable" ]
    (List.sort String.compare [left; right]);
  rig.drain ();
  check int "only the three distinct threads were recorded" 3 (fst (rig.kept ()));
  mention_patch rig ~enabled:false ~selection;
  check bool "off before reply" false (may Slack_sender_access.may_post_guest_reply);
  check string "off before admission" "bot_echo" (submit (bot_mention "1710000000.000716"));
  mention_patch rig ~enabled:true ~selection:"writer:guest";
  check bool "removed before the turn" true
    (List.for_all (String.equal "refused") (judged_at_turn_start rig))
;;

let a_listed_bot_keeps_its_authorship () =
  Rig.with_rig @@ fun rig ->
  let module Input = Server_keeper_chat_operation_input in
  let module Payload = Keeper_chat_operation_payload in
  let module Law = Outside_text_laws in
  let base_path = rig.gateway_base_path and keeper_name = Rig.keeper in
  let ok = function Ok value -> value | Error detail -> fail detail in
  let submit event = Rig.receipt_label (rig.with_bot event) in
  let ts = "1710000000.000811" in
  mention_patch rig ~enabled:true ~selection:"writer:guest;slack_mention:C123:U0ROBOT";
  check string "malformed bot cannot be admitted as a member" "bot_echo"
    (submit (bot_mention ~bot:"not an id" ts));
  check string "the bot called the Keeper" "durable" (submit (bot_mention ts));
  rig.drain ();
  let asked : Rig.asked = match !(rig.asked) with
    | [asked] -> asked
    | _ -> fail "one accepted bot call"
  in
  let delivery = asked.delivery in
  let item = match Keeper_external_attention.load_events ~base_path ~keeper_name with
    | [Recorded item] -> item
    | _ -> fail "one admission"
  in
  let expected = [Law.Bot_app "B0PARTNER"] in
  check bool "an observation keeps the same bot" true
    (Slack_message_admission.writers item = expected);
  let source =
    Payload.source_to_json ~submitted_by:"slack-user" ~thread_id:("keeper:" ^ keeper_name)
      ~continuation_channel:delivery.continuation_channel ~surface:delivery.surface
      ~channel:"slack" ~channel_user_id:Rig.robot ~channel_user_name:"Same Name"
      ~channel_workspace_id:Rig.team ~conversation_id:delivery.conversation_id
      ~external_message_id:delivery.external_message_id ~workspace_id:delivery.workspace_id
      ~extra_mentions:[] ~sender_keeper:None ~user_row_origin:Keeper_chat_store.Needs_append
    |> ok
  in
  let chat_writer = Keeper_chat_writer.of_route ~keeper_name (Some delivery.continuation_channel) in
  check string "the cable still sees a guest" "guest" (writer_label chat_writer);
  let operation_id = ok (Keeper_chat_operation.Operation_id.of_string asked.operation_id) in
  let load () =
    Input.operation_payload_of_json ~base_path ~keeper_name ~operation_id ~chat_writer
      ~media_store:(Tool_blob_media_store.of_base_path ~base_path)
      ~input_marker:(ok (Input.input_marker_of_operation ~base_path operation_id))
      ~received_at:1_766_000_000. ~after_cut_run:None ~source
      ~input:(Payload.input_to_json ~message:asked.content ~user_blocks:[]
                ~turn_instructions:None ~surface_context:None ~attachments:[]) ()
  in
  let decoded = load () |> Result.map_error Input.operation_payload_error_to_string |> ok in
  check bool "the turn names the same bot" true
    (decoded.input_writers = expected);
  check (option string) "the transcript input carries the same identity" (Some "B0PARTNER")
    (Option.map Authz_types.Slack_bot_id.to_string decoded.slack_bot_id);
  let path = Keeper_external_attention.attention_path ~base_path ~keeper_name in
  Out_channel.with_open_gen [Open_wronly; Open_append; Open_binary] 0o600 path
    (fun file -> output_string file "{");
  match load () with
  | Error (Input.Operation_source_unavailable _) -> ()
  | Error (Input.Operation_input_invalid _) -> fail "a broken original is a store failure"
  | Ok _ -> fail "the operation lost the bot and kept going"
;;

let a_held_answer_does_not_reopen_the_bot_thread () =
  Rig.with_rig @@ fun rig ->
  let module A = External_activity in
  let module J = Yojson.Safe.Util in
  (* Attention belongs to the gateway workspace. The fixture separately
     owns the account zone and stores its patches there. *)
  let base_path = rig.gateway_base_path and keeper_name = Rig.keeper in
  let root = "1710000000.000760" in
  let ask thread ts = Rig.receipt_label (rig.with_bot (bot_mention ~thread ts)) in
  mention_patch rig ~enabled:true ~selection:"writer:guest;slack_mention:C123:U0ROBOT";
  check string "bot was received" "durable" (ask root "1710000000.000761");
  rig.drain ();
  let first : Rig.asked = List.hd !(rig.asked) in
  let item =
    match Keeper_external_attention.load_events ~base_path ~keeper_name with
    | [Recorded item] -> item
    | [] | _ :: _ :: _ -> fail "expected the one original"
  in
  check (option string) "actual operation, independent of author name" (Some first.operation_id)
    (Slack_message_admission.bot_thread_operation item);
  let other_surface = Surface_ref.Slack
      {team_id = Some Rig.team; channel_id = Rig.channel; channel_name = None; thread_ts = None} in
  check (option string) "a different thread is not evidence" None
    (Slack_message_admission.bot_thread_operation
       {item with conversation = {item.conversation with surface = other_surface}});
  let owner = A.Keeper { name = keeper_name; principal = "thread-reader" } in
  let room = External_activity_capture.room item.conversation.surface in
  let put ?(as_owner = owner) ?(team = Rig.team) ~key ~at ~source interaction =
    A.observe ~base_path ~owner:as_owner ~key ~at ~source
      (A.Chat { channel = Slack { team_id = Some team }; room; interaction })
  in
  let results () =
    let page = Result.get_ok (A.page ~base_path ~readers:[owner] ~before:None)
      |> External_activity_message.enrich_page ~base_path in
    let incoming = J.(member "entries" page |> to_list
      |> List.find (fun row -> member "kind" row = `String "message")) in
    J.(member "message" incoming |> member "bot_thread_replies" |> to_list |> List.map to_string)
  in
  put ~key:"received" ~at:1. ~source:(Attention {event_id = item.event_id}) Message;
  check (list string) "reception alone says nothing about delivery" [] (results ());
  let source operation_id = A.Operation_reply {operation_id; turn_ref = "turn"} in
  let answer = source first.operation_id in
  put ~key:"different-operation" ~at:2. ~source:(source "another") (Reply Confirmed);
  put ~team:Rig.host_team ~key:"different-workspace" ~at:3. ~source:answer (Reply Confirmed);
  put ~as_owner:(Keeper {name=keeper_name; principal="someone-else"})
    ~key:"not-visible" ~at:4. ~source:answer (Reply Confirmed);
  check (list string) "only this operation, workspace and visible page count" [] (results ());
  mention_patch rig ~enabled:true ~selection:"writer:guest;slack_mention:C123:U0ROBOT,U0NEW";
  check bool "the old answer is held" false
    (Slack_sender_access.may_post_guest_reply (Runtime_account_access.keeper_access_environment ())
       ~keeper:keeper_name ~app_workspace:(Some Rig.team) first.delivery.continuation_channel);
  put ~key:"answer" ~at:5. ~source:answer (Reply Not_sent);
  check (list string) "only recorded failure appears" ["not_sent"] (results ());
  let ack = ref None in
  let again = Slack_socket_client.For_testing.deliver ~admit:rig.with_bot
      ~send_ack:(fun id -> ack := Some id)
      { envelope_id = Some "next"; event = bot_mention ~thread:root "1710000000.000762" } in
  check string "same thread stays reserved" "bot_thread_reserved" (Rig.receipt_label again);
  check (option string) "no retry requested" (Some "next") !ack;
  check string "another delivery of the blocked mention" "bot_thread_reserved"
    (ask root "1710000000.000762");
  let receipts owner =
    let page = Result.get_ok (A.page ~base_path ~readers:[owner] ~before:None)
      |> External_activity_message.enrich_page ~base_path in
    J.(member "entries" page |> to_list |> List.filter_map (fun entry ->
      match member "bot_thread_reserved" entry with
      | `Null -> None
      | ts ->
        check bool "no message source" true (member "message" entry = `Null);
        check bool "no uploads" true (member "uploads" entry = `Null);
        Some (to_string ts)))
  in
  check (list string) "a single notice for the skipped mention" ["1710000000.000762"]
    (receipts (Option.get (A.keeper keeper_name)));
  check (list string) "the notification is private" [] (receipts owner);
  check string "a new thread is available" "durable" (ask "1710000000.000770" "1710000000.000771");
  rig.drain ();
  check (list string) "no second bot turn in the original thread" ["refused"; "guest"]
    (judged_at_turn_start rig)
;;

let learn_channels (rig : Rig.t) body =
  Keeper_slack_channel_names.learn rig.channels
    ~conversation_types:[ Slack_rest_client.Public_channel ]
    ~fetch_page:(fun ~types:_ ~cursor:_ ->
      Slack_rest_client.parse_users_conversations_response ~status:200 ~body)
;;

let listed_bot_uses_the_apps_channel_facts () =
  Rig.with_rig @@ fun rig ->
  learn_channels rig
    {|{"ok":true,"channels":[{"id":"C123","name":"team","is_im":false,"is_mpim":false}]}|};
  Keeper_slack_channel_names.remember rig.channels ~channel_id:Rig.channel ~name:"renamed";
  let send ?user ?channel_type ts =
    Rig.receipt_label (rig.with_bot
      (bot_mention ~thread:"1710000000.000850" ?user ~channel_type ts))
  in
  let selection = "writer:guest;slack_mention:C123:U0ROBOT" in
  mention_patch rig ~enabled:true ~selection;
  check string "channel knowledge grants no other bot access" "bot_echo"
    (send ~user:"UOTHER" "1710000000.000851");
  check string "the event can rule out a channel" "sender_not_allowed"
    (send ~channel_type:"mpim" "1710000000.000852");
  check string "a list-confirmed channel needs no conversations.info" "durable"
    (send "1710000000.000853");
  rig.drain ();
  check (list string) "the only admitted message is a guest turn" ["guest"]
    (judged_at_turn_start rig);
  mention_patch rig ~enabled:false ~selection;
  check string "a warm directory never revives a revoked grant" "bot_echo"
    (send "1710000000.000854");
  check (list string) "its pending turn lost authority" ["refused"]
    (judged_at_turn_start rig)
;;

let last_mention_check (rig : Rig.t) =
  Keeper_slack_channel_names.last_check ~base_path:rig.gateway_base_path ~keeper_name:Rig.keeper
;;

let observed_check rig =
  match last_mention_check rig with
  | Some check -> check
  | None -> fail "the open gateway did not report its channel check"
;;

let late_channel_lookup_serves_redelivery () =
  let pending, answer = Eio.Promise.create () and calls = ref 0 in
  let read_mention_channel ~channel_id =
    incr calls;
    Eio.Promise.await pending;
    Ok { Slack_rest_client.channel_id; channel_name = Some "private"; is_im = Some false
       ; is_mpim = Some false }
  in
  Rig.with_rig ~read_mention_channel @@ fun rig ->
  Fun.protect ~finally:(fun () -> ignore (Eio.Promise.try_resolve answer () : bool)) @@ fun () ->
  let selection = "writer:guest;slack_mention:C123:U0ROBOT" in
  mention_patch rig ~enabled:true ~selection;
  let event = bot_mention ~channel_type:None ~thread:"1710000000.000860" "1710000000.000861" in
  let acks = ref [] in
  let receive id =
    Slack_socket_client.For_testing.deliver
      ~admit:(fun ev ->
        Server_slack_names.with_sender_team ~clock:rig.clock ~keeper_name:Rig.keeper ev rig.with_bot)
      ~send_ack:(fun id -> acks := id :: !acks) { envelope_id = Some id; event }
    |> Rig.receipt_label
  in
  let first, duplicate =
    Eio.Fiber.pair (fun () -> receive "first") (fun () -> receive "overlapping")
  in
  check (pair string string) "both deliveries stop waiting before the channel answer"
    ("retryable", "retryable") (first, duplicate);
  check int "overlapping waiters share the unfinished request" 1 !calls;
  check (list string) "no premature ACK" [] !acks;
  check (pair int int) "nothing accepted" (0, 0) (rig.kept ());
  let failed = observed_check rig in
  check bool "the failure was the channel deadline" true
    (failed.reason = Keeper_slack_channel_names.Deadline && Option.is_none failed.received_at);
  Eio.Promise.resolve answer ();
  rig.drain ();
  check (pair int int) "the lookup cannot admit an expired event" (0, 0) (rig.kept ());
  check bool "the late channel fact alone is not a recovery" true (observed_check rig = failed);
  check string "a redelivery can use the late answer" "durable" (receive "retry");
  rig.drain ();
  let recovered = observed_check rig in
  check bool "the same original was durably accepted" true
    (recovered.failed_at = failed.failed_at && Option.is_some recovered.received_at);
  check int "one request across deliveries" 1 !calls;
  check (list string) "only the retry is acknowledged" ["retry"] !acks;
  check (list string) "one guest turn" ["guest"] (judged_at_turn_start rig);
  check (option string) "a guest check never publishes a private name" None
    (Keeper_slack_channel_names.lookup rig.channels ~channel_id:Rig.channel)
;;

let channel_lookup_stays_with_its_opening () =
  let module Channels = Keeper_slack_channel_names in
  let replacement = ref None and calls = ref 0 in
  Fun.protect ~finally:(fun () -> Option.iter Channels.close !replacement) @@ fun () ->
  let read_mention_channel ~channel_id =
    incr calls;
    if !calls = 1 then Error (Slack_rest_client.Http_status { code = 503; body = "" })
    else (
      replacement := Some (Channels.open_app ~keeper_name:Rig.keeper ~team_id:Rig.team);
      Ok { Slack_rest_client.channel_id; channel_name = None; is_im = Some false; is_mpim = Some false })
  in
  Rig.with_rig ~read_mention_channel @@ fun rig ->
  mention_patch rig ~enabled:true ~selection:"writer:guest;slack_mention:C123:U0ROBOT";
  let send () =
    Rig.receipt_label (rig.with_bot (bot_mention ~channel_type:None "1710000000.000865"))
  in
  check string "temporary error" "retryable" (send ());
  check bool "a lookup error differs from a deadline" true
    ((observed_check rig).reason = Channels.Lookup_unavailable);
  check string "replaced mid-read in the same workspace" "sender_not_allowed" (send ());
  check string "the old socket cannot reuse its result" "sender_not_allowed" (send ());
  check bool "the replacement has no stale observation" true (Option.is_none (last_mention_check rig));
  check int "one fresh call after the error" 2 !calls;
  check bool "no evidence transferred" false
    (Channels.confirmed_channel (Option.get !replacement) ~channel_id:Rig.channel);
  check (pair int int) "no message or wake on either opening" (0, 0) (rig.kept ())
;;

let channels_are_not_group_messages () =
  let reads = ref [] in
  let on_read = ref ignore in
  let read_mention_channel ~channel_id =
    reads := channel_id :: !reads;
    !on_read ();
    let channel = match channel_id with
      | "GPRIVATE" -> {|{"id":"GPRIVATE","is_im":false,"is_mpim":false}|}
      | "GGROUP" -> {|{"id":"GGROUP","is_im":false,"is_mpim":true}|}
      | "GUNKNOWN" -> {|{"id":"GUNKNOWN","is_im":false}|}
      | "GOTHER" -> {|{"id":"GPRIVATE","is_im":false,"is_mpim":false}|}
      | "GLATE" -> "{}"
      | _ -> fail "no channel lookup before both lists match"
    in
    if String.equal channel_id "GLATE" then Error (Slack_rest_client.Http_status { code = 503; body = "" })
    else Slack_rest_client.parse_conversations_info_response ~status:200
           ~body:({|{"ok":true,"channel":|} ^ channel ^ "}")
  in
  Rig.with_rig ~read_mention_channel @@ fun rig ->
  Keeper_slack_channel_names.remember rig.channels ~channel_id:"GGROUP" ~name:"group";
  learn_channels rig
    {|{"ok":true,"channels":[
      {"id":"GUNKNOWN","name":"partial","is_im":false},
      {"id":"GOTHER","name":"wrong","is_im":false,"is_mpim":"false"},
      {"id":"GGROUP","name":"group","is_im":false,"is_mpim":true},
      {"id":" GLATE ","name":"padded","is_im":false,"is_mpim":false}]}|};
  let enable () = mention_patch rig ~enabled:true
    ~selection:"writer:guest;slack_mention:GPRIVATE,GGROUP,GUNKNOWN,GOTHER,GLATE:U0ROBOT,U0NEW" in
  enable ();
  let ask ?user ?channel_type channel ts =
    Rig.receipt_label (rig.with_bot (bot_mention ~channel ~channel_type ?user ts))
  in
  check string "only a listed actor can trigger a channel lookup" "bot_echo"
    (ask ~user:"U0OTHER" "GPRIVATE" "1710000000.000740");
  check string "the event says group DM" "sender_not_allowed"
    (ask ~channel_type:"mpim" "GGROUP" "1710000000.000741");
  check (list string) "neither case asks Slack" [] !reads;
  check bool "no channel check for other senders or explicit DMs" true
    (Option.is_none (last_mention_check rig));
  check string "group DM" "sender_not_allowed" (ask "GGROUP" "1710000000.000742");
  check string "not enough evidence" "sender_not_allowed" (ask "GUNKNOWN" "1710000000.000743");
  check bool "incomplete facts are not a timeout" true
    ((observed_check rig).reason = Keeper_slack_channel_names.Unconfirmed);
  check string "the answer must identify the same channel" "sender_not_allowed"
    (ask "GOTHER" "1710000000.000744");
  check string "a temporary failure can recover" "retryable" (ask "GLATE" "1710000000.000745");
  let outstanding = observed_check rig in
  on_read := (fun () -> mention_patch rig ~enabled:true ~selection:"writer:guest");
  check string "revoked during the lookup" "sender_not_allowed"
    (ask "GPRIVATE" "1710000000.000746");
  check int "no stale admission or thread reservation" 0 (fst (rig.kept ()));
  on_read := ignore;
  enable ();
  check string "old private channel with the same prefix" "durable"
    (ask "GPRIVATE" "1710000000.000746");
  check bool "another accepted mention cannot resolve a different message" true
    (outstanding = observed_check rig);
  let person channel_id ts =
    Rig.receipt_label (rig.with_bot
      (Rig.message ~user_id:"U0NEW" ~channel_id ~conversation:None ~thread_ts:None
         ~mentions_bot:true ~ts ()))
  in
  check string "a person's message without channel_type also needs a channel" "sender_not_allowed"
    (person "GGROUP" "1710000000.000747");
  check string "the same check accepts a person's channel mention" "durable"
    (person "GPRIVATE" "1710000000.000748");
  rig.drain ();
  check int "only the private channel is recorded" 2 (fst (rig.kept ()))
;;

let direct_mentions_do_not_change_invitations () =
  Rig.with_rig @@ fun rig ->
  let invitation = Rig.grant_guest rig guest_subject in
  let person = "U0NEW" in
  let root = "1710000000.000720" in
  let send ?(channel_id = Rig.channel) ?(mentions_bot = true)
      ?(conversation = Gw.Public_channel) user_id ts =
    Rig.receipt_label (rig.with_bot
      (Rig.message ~channel_id ~thread_ts:None ~conversation:(Some conversation)
         ~user_id ~ts ~mentions_bot ()))
  in
  mention_patch rig ~enabled:true ~selection:"writer:guest;slack_mention:C123:U0NEW,U0ADMIN1";
  check string "direct mention by a listed person" "durable" (send person root);
  check string "no inherited join" "sender_not_linked"
    (reply rig ~root ~user_id:person ~ts:"1710000000.000721" ());
  check string "unmentioned" "sender_not_linked" (send ~mentions_bot:false person "1710000000.000722");
  check string "another channel" "sender_not_linked"
    (send ~channel_id:Rig.other_channel person "1710000000.000723");
  check string "not a DM invitation" "sender_not_linked"
    (send ~channel_id:"D0GUEST" ~conversation:Gw.Direct_message person "1710000000.000724");
  check string "owner keeps their authority" "durable" (send "U0ADMIN1" "1710000000.000725");
  check string "guest's own invitation still works elsewhere" "durable"
    (send ~channel_id:Rig.other_channel guest "1710000000.000726");
  rig.drain ();
  check (list string) "roles" [ "guest"; "allowed"; "guest" ] (judged_at_turn_start rig);
  mention_patch rig ~enabled:true ~selection:("writer:guest;slack_mention:C456:U0NEW," ^ guest);
  check (list string) "moving the channel affects only the channel grant"
    [ "refused"; "allowed"; "guest" ] (judged_at_turn_start rig);
  Authz_slack_guest.revoke rig.fixture.zone ~author:rig.fixture.admin_user_id
    (ok_or_fail (Authz_types.Slack_guest_grant_id.of_string invitation)) |> Result.get_ok;
  check (list string) "the list cannot revive an invitation's queued turn"
    [ "refused"; "allowed"; "refused" ] (judged_at_turn_start rig);
  let ask = send ~channel_id:Rig.other_channel in
  check string "the separate list permits a new direct mention" "durable"
    (ask guest "1710000000.000727");
  check string "the invitation no longer opens other channels" "sender_not_linked"
    (send guest "1710000000.000728");
  rig.drain ();
  check (list string) "only the new guest turn can still answer"
    [ "refused"; "allowed"; "refused"; "guest" ] (judged_at_turn_start rig);
  mention_patch rig ~enabled:true ~selection:"writer:guest";
  check string "both routes closed" "sender_not_linked" (ask guest "1710000000.000729")
;;

let cases =
  [ test_case "a direct message" `Quick a_guest_s_direct_message_is_a_turn
  ; test_case "the Messages tab" `Quick the_messages_tab_is_a_guest_s_turn
  ; test_case "one operation per mention" `Quick both_events_of_a_guest_s_mention_are_one_operation
  ; test_case "a channel cannot admit a guest" `Quick channel_membership_never_admits
  ; test_case "one listed bot handoff in a Slack thread" `Quick bot_handoff
  ; test_case "a listed bot is a guest on the cable and a bot in the turn" `Quick
      a_listed_bot_keeps_its_authorship
  ; test_case "ACK follows patch read and recovery" `Quick mention_receipts_follow_patch_reads
  ; test_case "older TOML reader keeps the list and reply" `Quick older_reader_keeps_the_list_and_reply
  ; test_case "fresh admission after an unversioned save" `Quick registration_after_an_unversioned_save
  ; test_case "one lifetime per effective mention selection" `Quick a_mention_grant_has_one_lifetime
  ; test_case "a held answer keeps its thread reservation" `Quick a_held_answer_does_not_reopen_the_bot_thread
  ; test_case "a G id needs Slack channel facts" `Quick channels_are_not_group_messages
  ; test_case "a listed bot uses channel facts learned at app open" `Quick
      listed_bot_uses_the_apps_channel_facts
  ; test_case "an ACK deadline leaves only the channel read for Slack's retry" `Quick
      late_channel_lookup_serves_redelivery
  ; test_case "a channel lookup cannot cross app openings" `Quick
      channel_lookup_stays_with_its_opening
  ; test_case "selected direct mentions preserve personal invitations" `Quick direct_mentions_do_not_change_invitations
  ; test_case "thread membership belongs to the current grant" `Quick a_new_grant_does_not_inherit_a_join
  ; test_case "no fork" `Quick no_fork_takes_a_guest_s_message
  ; test_case "a thread the guest called" `Quick a_thread_a_guest_called_is_joined
  ; test_case "an unmentioned channel message" `Quick a_guest_s_unmentioned_channel_message_is_not_kept
  ]
;;
