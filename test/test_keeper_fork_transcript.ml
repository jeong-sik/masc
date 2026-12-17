(** Real owner identity, durable receipt and transcript. No external I/O. *)
open Masc
module S = Keeper_fork_store
module F = Keeper_fork
module D = Keeper_fork_dialogue
module C = Keeper_continuation_channel
module Chat = Keeper_chat_store

let keeper = "presenter"
let trace = "conversation"
let require = function Ok v -> v | Error e -> Alcotest.fail e
let ok value = require (Result.map_error S.describe value)
let check message value = Alcotest.(check bool) message true value

let envelope ~uid ~network ~event =
  let workspace = "123" and channel = "456" and speaker = "789" in
  let receiver = "200" in
  let route,continuation_channel,surface,conversation_id = match network with
    | `Slack ->
      let team_id = Some workspace and thread_ts = Some "1.0" in
      D.Slack {root="1.0";sender_team=team_id;app=Shared},
      require (C.slack ~team_id ~channel_id:channel ~thread_ts ~user_id:speaker ~sender_team_id:team_id),
      Surface_ref.Slack {team_id;channel_id=channel;channel_name=None;thread_ts},
      Keeper_fork_channel.slack_conversation_id ~channel_id:channel
    | `Discord ->
      let guild_id = Some workspace and parent_channel_id = Some "457" and thread_id = Some channel in
      D.Discord {parent=parent_channel_id;binding=Parent},
      require (C.discord ~guild_id ~channel_id:channel ~user_id:speaker ~parent_channel_id ~thread_id
                 ~reply_to_message_id:event ()),
      Surface_ref.Discord {guild_id;channel_id=channel;channel_name=None;parent_channel_id;thread_id},
      Keeper_discord_conversation.id ~guild_id ~channel_id:channel in
  let address = require (D.address ~workspace ~channel ~speaker ~receiver ~message:event ~route) in
  let source = Keeper_chat_operation_payload.source_to_json
    ~submitted_by:"external" ~thread_id:(Ag_ui.keeper_thread_id keeper)
    ~continuation_channel ~surface ~channel:(D.network address) ~channel_user_id:speaker
    ~channel_user_name:"Host" ~channel_workspace_id:workspace ~conversation_id:(Some conversation_id)
    ~external_message_id:(Some event) ~workspace_id:(Some workspace)
    ~extra_mentions:[] ~sender_keeper:None ~user_row_origin:Needs_append |> require in
  let make source = Keeper_fork_channel.make ~keeper ~address ~uid ~source ~message:"question" in
  let d = require (make source) in
  (match source with
   | `Assoc ((field :: _) as fields) ->
     check "JSON key order cannot invalidate an event" (make (`Assoc (List.rev fields))=Ok d);
     check "no duplicate key" (Result.is_error (make (`Assoc (field::fields))))
   | _ -> Alcotest.fail "fixture source missing");
  check "no substituted user message"
    (Result.is_error (Keeper_fork_channel.validate ~keeper ~message:"changed" d));
  let owner_mismatch = D.make address ~uid:d.uid ~digest:"other" ~source:d.source |> require in
  check "no borrowed operation digest"
    (Result.is_error (Keeper_fork_channel.validate ~keeper ~message:"question" owner_mismatch));
  let input : F.input =
    {keeper;trace;parent=D.audience d;route="test";persona="private instructions";
     task=None;basis=None;subject="reply";context="question";source=Dialogue d} in
  input,d,surface,conversation_id
;;

let exercise env sw base_path =
  Masc_test_deps.ensure_rng_initialized ();
  Masc_test_deps.init_eio_clock ~sw env;
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let config = Workspace.default_config base_path in
  ignore (Workspace.init config ~agent_name:(Some keeper));
  let uid = Keeper_id.Uid.generate () in
  let meta = require (Masc_test_deps.meta_of_json_fixture
    (`Assoc ["name",`String keeper; "trace_id",`String trace;
              "keeper_id",`String (Keeper_id.Uid.to_string uid)])) in
  ignore (Keeper_registry.For_testing.register ~base_path keeper meta);
  Eio.Switch.on_release sw Keeper_registry.For_testing.clear;
  let module O = Keeper_owner_registry in
  ignore (O.install_from_store ~sw ~operation_runner:None config
          |> Result.map_error O.install_error_to_string |> require);
  ignore (O.create_meta ~base_path meta |> Result.map_error O.command_error_to_string
          |> require |> Option.get);
  let directory = Common.masc_dir_from_base_path ~base_path in
  let database () = ok (S.open_store ~directory) in
  let db = database () in
  let rows () = Chat.load_all_result ~base_dir:base_path ~keeper_name:keeper |> Result.get_ok in
  let send ~network ~event ~confirmed =
    let input,d,surface,conversation_id = envelope ~uid ~network ~event in
    ignore (ok (S.submit db ~now:1. input));
    let current = ok (S.claim db ~keeper ~trace ~slots:1 ~now:2.) |> Option.get in
    let answer = if confirmed then "confirmed answer" else "private unsent" in
    let draft : F.draft = {text=answer;runtime="test";input_tokens=None;output_tokens=None} in
    let intent = ok (S.change db ~now:3. current (Begin_effect (draft, Authorized))) in
    let result = if confirmed then S.Applied (require (D.receipt d ~answer ~posted:"202"))
      else S.Outcome_unknown "private details" in
    let ready = ok (S.change db ~now:4. intent result) in
    let receipt = Option.get (S.receipt ready) in
    let deliver = Keeper_fork_service.deliver ~base_path in
    check "a wrong receipt writes nothing" (Result.is_error (deliver ready ~receipt:"wrong"));
    check "handoff returns original identity" (require (deliver ready ~receipt)=receipt);
    let prior = rows () in
    let recovered = database () in
    let replay = Option.get (ok (S.get recovered ~keeper ~id:ready.id)) in
    ignore (require (deliver replay ~receipt));
    check "recovery between transcript commit and acknowledgement" (rows ()=prior);
    ignore (ok (S.accept_receipt recovered ~now:5. replay receipt));
    let matching = List.filter (fun (m:Chat.chat_message) -> m.surface=Some surface) prior in
    match matching with
    | [question;response] ->
      check "question identity" (question.role=User && question.content="question" &&
        question.external_message_id=Some event && question.workspace_id=Some "123"
        && Option.exists (fun (s:Chat.speaker) -> s.speaker_authority=External &&
          s.speaker_id=Some "789") question.speaker);
      check "one conversation" (question.conversation_id=Some conversation_id &&
        question.conversation_id=response.conversation_id);
      check "only confirmed answers become assistant text"
        (if confirmed then response.role=Assistant && response.content=answer
         else response.role=Request_failure && response.content<>answer);
      let a = Option.get question.delivery_provenance and b = Option.get response.delivery_provenance in
      check "one pair of durable slots"
        (a.delivery_key=b.delivery_key && a.transcript_slot=Accepted_user && b.transcript_slot=Terminal_result)
    | _ -> Alcotest.fail "missing or repeated transcript pair" in
  send ~network:`Slack ~event:"1.0" ~confirmed:true;
  send ~network:`Discord ~event:"112" ~confirmed:false;
  check "neither dialogue opened a parent input"
    (Keeper_event_queue_persistence.load_state_result ~base_path ~keeper_name:keeper
     |> require |> Keeper_event_queue_state.intake_ordered_selections = [])
;;

let test () =
  let root = Filename.temp_dir "conversation-replay-" "" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree root) (fun () ->
    Eio_main.run (fun env -> Eio.Switch.run (fun sw -> exercise env sw root)))
;;

let () =
  Alcotest.run "channel handoff"
    ["delivery",[Alcotest.test_case "confirmed and unknown effects" `Quick test]]
;;
