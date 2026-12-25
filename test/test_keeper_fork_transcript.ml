(** Real owner identity, durable receipt and transcript. No external I/O. *)
open Masc
module S = Keeper_fork_store
module F = Keeper_fork
module D = Keeper_fork_dialogue
module C = Keeper_continuation_channel
module Chat = Keeper_chat_store

let keeper = "presenter"
let trace = "conversation"
let message = "@presenter question"
let mentions = Keeper_lane_mentions.mention_ids_of_content message
let require = function Ok v -> v | Error e -> Alcotest.fail e
let ok value = require (Result.map_error S.describe value)
let check message value = Alcotest.(check bool) message true value

let envelope ?(channel="456") ?(speaker="789") ?root ~uid ~network ~event () =
  let workspace = "123" in
  let receiver = "200" in
  let route,continuation_channel,surface,conversation_id = match network with
    | `Slack ->
      let root = Option.value ~default:event root in
      let team_id = Some workspace and thread_ts = Some root in
      D.Slack {root;sender_team=team_id},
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
    ~extra_mentions:mentions ~sender_keeper:None ~user_row_origin:Needs_append |> require in
  let make source = Keeper_fork_channel.make ~keeper ~address ~uid ~source ~message in
  let d = require (make source) in
  (match source with
   | `Assoc ((field :: _) as fields) ->
     check "JSON key order cannot invalidate an event" (make (`Assoc (List.rev fields))=Ok d);
     check "no duplicate key" (Result.is_error (make (`Assoc (field::fields))))
   | _ -> Alcotest.fail "fixture source missing");
  check "no substituted user message"
    (Result.is_error (Keeper_fork_channel.validate ~keeper ~message:"changed" d));
  let owner_mismatch =
    D.make address ~uid:d.uid ~digest:(Agent_core_sha256.digest_string "other") ~source:d.source |> require in
  check "no borrowed operation digest"
    (Result.is_error (Keeper_fork_channel.validate ~keeper ~message owner_mismatch));
  let input : F.input =
    {keeper;trace;parent=D.audience d;route="test";persona="private instructions";
     task=None;basis=None;subject="reply";context=message;source=Dialogue d} in
  input,d,surface,conversation_id
;;

(* All experiments here are against the first pair, in a disposable
   transcript. Replace the file to exercise recovery from a fresh inode. *)
let check_recovery ~base_path ~replay ~replace_during_replay =
  let file = Chat.chat_path ~base_dir:base_path ~keeper_name:keeper in
  let read () = In_channel.with_open_bin file In_channel.input_lines in
  let write rows =
    let temp = file ^ ".recovered" in
    Out_channel.with_open_bin temp (fun out ->
      List.iter (fun raw -> output_string out raw; output_char out '\n') rows);
    Unix.rename temp file in
  let edit field line =
    let fields = Yojson.Safe.from_string line |> Yojson.Safe.Util.to_assoc in
    Yojson.Safe.to_string (`Assoc ((field,`String "changed")::List.remove_assoc field fields)) in
  match read () with
  | [question;answer] ->
    List.iter (fun rows ->
      write rows;
      check "conflicting receipt cannot acknowledge or add rows"
        (Result.is_error (replay ()) && read () = rows))
      [[edit "content" question];[answer];[question;edit "content" answer];
       [edit "conversation_id" question;answer]];
    List.iter (fun (original,changed) ->
      write original;
      let before_replay () = write changed in
      check "same row id in a replacement file does not authorize a replay"
        (Result.is_error (replace_during_replay ~before_replay) && read () = changed))
      [ [question], [edit "content" question]
      ; [question;answer], [question;edit "content" answer] ];
    write [question];
    ignore (require (replay ()));
    check "append only the missing terminal" (List.length (read ())=2);
    ignore (require (replay ()))
  | _ -> Alcotest.fail "expected the first transcript pair"
;;

let check_librarian base_path =
  let module Content = Librarian_unit_content in
  let module Unread = Librarian_unread in
  let stores : Content.stores = {base_path;keeper_name=keeper;session_dir=(fun ~session:_ -> base_path)} in
  let chat_bytes = (Unix.stat (Chat.chat_path ~base_dir:base_path ~keeper_name:keeper)).st_size in
  let through : Keeper_turn_log.mark =
    { trace;session=trace;closed_messages=0;history_bytes=0;internal_bytes=0;chat_bytes;external_rows=0 } in
  let range until : Librarian_unit.range = {from=0;until} in
  let segment : Unread.segment = {record=Official_files {history=range 0;internal=range 0};
                                 chat=range chat_bytes;external_rows=range 0} in
  let span : Unread.span = {line=1;past_line=2;at=5.;from={through with chat_bytes=0};through;next=through;
                            source=Announced_reset {cause=Cleared;segment};resume=None} in
  match Content.read stores span ~take:Rest_of_unit with
  | Ok {unit={kind=Reset {items=[];_};missing=[];_};ends=Whole} -> ()
  | _ -> Alcotest.fail "channel transcript became general long-term context"
;;

(* A fork can read a room before a clear and have its answer stored after it.
   Where the row starts says only when it was stored, so a read of it brings
   back whoever wrote in the conversation that ended. *)
let check_read_back_after_a_clear ~base_path =
  let module Record = Keeper_session_record in
  let guest = Outside_text_laws.Slack_account (Some "123", "guest") in
  let place = Record.place ~base_path ~keeper_name:keeper in
  Masc_test_deps.start_session_record place;
  require (Record.enter place [guest]);
  Masc_test_deps.clear_session_record place
    ~next_turn:(Ids.Turn_ref.make ~trace_id:trace ~absolute_turn:1) ~chat_end:0;
  match Chat.load_placed_page_result ~base_dir:base_path ~keeper_name:keeper () with
  | Error _ -> Alcotest.fail "the transcript did not read"
  | Ok (placed, (_ : Keeper_chat_history_page.cursor option)) ->
    let answers = Keeper_surface_read.own_rows ~keeper_name:keeper ~surface:"slack" placed in
    check "both Slack answers are the Keeper's own" (List.length answers = 2);
    require (Record.enter_read_back place
               ~trace_id:(require (Keeper_id.Trace_id.of_string trace)) answers);
    check "the guest is back on the record"
      (Record.record place = Outside_text_laws.Recorded [guest])
;;

let exercise env sw base_path work =
  Masc_test_deps.ensure_rng_initialized ();
  Masc_test_deps.init_eio_clock ~sw env;
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  Eio_context.with_test_env ~net:env#net ~clock:env#clock ~mono_clock:env#mono_clock ~sw @@ fun () ->
  let config = Workspace.default_config base_path in
  ignore (Workspace.init config ~agent_name:(Some keeper));
  let uid = Keeper_id.Uid.generate () in
  let meta = require (Masc_test_deps.meta_of_json_fixture
    (`Assoc ["name",`String keeper; "trace_id",`String trace; "instructions",`String "host";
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
  work ~uid ~base_path ~database
;;

let ordinary (d:D.t) =
  let operation_id = require (Keeper_chat_operation.Operation_id.of_string (D.operation d.address)) in
  operation_id,d.source,Keeper_fork_channel.input ~message
;;

(* Nothing reached the channel. The Keeper's queue gets the message once,
   and the transcript stays as it was. *)
let hand_back ~uid ~base_path ~database =
  let module Registry = Keeper_owner_registry in
  let owner = Registry.get ~base_path ~keeper_name:keeper
    |> Result.map_error Registry.lookup_error_to_string |> require in
  let db = database () in
  let input,d,_,_ = envelope ~uid ~network:`Slack ~event:"1.0" () in
  let operation_id,source,operation_input = ordinary d in
  let queued () = Keeper_owner.exact_operation owner operation_id
    |> Result.map_error Keeper_owner_error.error_to_string |> require in
  ignore (ok (S.submit db ~now:1. input));
  let current = ok (S.claim ~uid:(Keeper_id.Uid.to_string uid) db ~keeper ~trace ~now:2.) |> Option.get in
  let failed = ok (S.change db ~now:3. current (Refused "needs a tool")) in
  let receipt = Option.get (S.receipt failed) in
  let deliver row receipt = Keeper_fork_service.deliver ~base_path row ~receipt in
  check "a wrong receipt queues nothing" (Result.is_error (deliver failed "wrong") && queued ()=None);
  check "hand-back returns the original identity" (require (deliver failed receipt)=receipt);
  let operation = Option.get (queued ()) in
  (* The queue stores canonical JSON, so compare canonical forms. *)
  let canonical json = Keeper_chat_operation.canonical_json_string json |> require in
  check "the queue has the original message"
    (canonical operation.source = canonical source
     && Option.map canonical operation.input = Some (canonical operation_input));
  check "a repeated hand-back after a lost acknowledgement" (require (deliver failed receipt)=receipt);
  let redelivered = Registry.submit_connector_operation ~base_path ~keeper_name:keeper
      ~operation_id ~source ~input:operation_input ~offer:None
    |> Result.map_error Registry.command_error_to_string |> require in
  check "the service sends the event again: same turn"
    (match redelivered with
     | Keeper_operation_inventory.Ordinary_turn {existing=true;_} -> true
     | Ordinary_turn {existing=false;_} | Channel_fork _ -> false);
  check "one operation" ((Keeper_owner.operation_projection owner).queued_count=1);
  check "the room waits for the fork to join" (not (Keeper_owner.operation_projection owner).has_claimable_queued);
  ignore (ok (S.accept_receipt db ~now:4. failed receipt));
  ignore (Keeper_owner.wake_operation_drain owner |> Result.map_error Keeper_owner_error.error_to_string |> require);
  check "then the turn can start" (Keeper_owner.operation_projection owner).has_claimable_queued;
  check "no transcript line from the fork"
    (Chat.load_all_result ~base_dir:base_path ~keeper_name:keeper |> Result.get_ok = []);
  let fork ?root ~event () =
    let input,d,_,_ = envelope ~uid ~network:`Slack ?root ~event ~speaker:"999" () in
    match ok (S.submit db ~now:5. input) with S.Created row | S.Existing row -> row,d in
  let waits (row,(d:D.t)) = Registry.earlier_message_waits ~base_path row d.address |> require in
  check "a later message of the room goes back behind the returned one"
    (waits (fork ~root:"1.0" ~event:"1.1" ()));
  let _,taken,_,_ = envelope ~uid ~network:`Slack ~root:"2.0" ~event:"2.1" () in
  let operation_id,source,input = ordinary taken in
  ignore (Registry.submit_connector_operation ~base_path ~keeper_name:keeper
      ~operation_id ~source ~input ~offer:None
    |> Result.map_error Registry.command_error_to_string |> require);
  check "a later message the Keeper took itself sends no earlier one back"
    (not (waits (fork ~event:"2.0" ())))
;;

let transcript ~uid ~base_path ~database =
  let db = database () in
  let rows () = Chat.load_all_result ~base_dir:base_path ~keeper_name:keeper |> Result.get_ok in
  let send ~network ~event outcome =
    let confirmed = outcome = `Confirmed in
    let input,d,surface,conversation_id = envelope ~uid ~network ~event () in
    ignore (ok (S.submit db ~now:1. input));
    let current = ok (S.claim ~uid:(Keeper_id.Uid.to_string uid) db ~keeper ~trace ~now:2.) |> Option.get in
    let answer = if confirmed then "confirmed answer" else "private unsent" in
    let draft : F.draft = {text=answer;runtime="test";input_tokens=None;output_tokens=None} in
    let begin_send () = ok (S.change db ~now:3. current (Begin_effect (draft, Authorized))) in
    let finish r action = ok (S.change db ~now:4. r action) in
    let ready = match outcome with
      | `Confirmed -> finish (begin_send ()) (S.Applied (require (D.receipt d ~answer ~posted:"202")))
      | `Unknown -> finish (begin_send ()) (S.Outcome_unknown "private details")
      | `Cancelled -> finish (ok (S.request_cancel db ~now:3. current)) S.Worker_stopped in
    let receipt = Option.get (S.receipt ready) in
    let deliver = Keeper_fork_service.deliver ~base_path in
    check "a wrong receipt writes nothing" (Result.is_error (deliver ready ~receipt:"wrong"));
    check "handoff returns original identity" (require (deliver ready ~receipt)=receipt);
    let prior = rows () in
    let recovered = database () in
    let replay = Option.get (ok (S.get recovered ~keeper ~id:ready.id)) in
    ignore (require (deliver replay ~receipt));
    check "recovery between transcript commit and acknowledgement" (rows ()=prior);
    if confirmed then check_recovery ~base_path ~replay:(fun () -> deliver replay ~receipt)
        ~replace_during_replay:(fun ~before_replay ->
          Keeper_fork_transcript.For_testing.deliver ~base_path ~before_replay replay ~receipt);
    ignore (ok (S.accept_receipt recovered ~now:5. replay receipt));
    let matching = List.filter (fun (m:Chat.chat_message) -> m.surface=Some surface) prior in
    match matching with
    | [question;response] ->
      check "question identity" (question.role=User && question.content=message &&
        question.external_message_id=Some event && question.workspace_id=Some "123"
        && Option.exists (fun (s:Chat.speaker) -> s.speaker_authority=External &&
          s.speaker_id=Some "789") question.speaker);
      check "one conversation" (question.conversation_id=Some conversation_id &&
        question.conversation_id=response.conversation_id);
      check "only confirmed answers become assistant text"
        (if confirmed then response.role=Assistant && response.content=answer
         else response.role=Request_failure && response.content<>answer);
      (* The send names this row in the connector timeline before it joins. *)
      check "a confirmed answer's row is named by its send receipt"
        (not confirmed || response.id = Keeper_fork_transcript.answer_row
                            ~receipt:(require (D.receipt d ~answer ~posted:"202")));
      let module Scope = Keeper_world_observation_message_scope in
      check "no parent wake even after a prefix write"
        (question.mentions=[] && question.disposition=Fork_exchange && response.disposition=Fork_exchange &&
         Scope.pending_messages_of_messages ~targets:[keeper] [question]=[] &&
         Scope.pending_messages_of_messages ~targets:[keeper] prior=[]);
      check "does not supply general short-term context"
        (Scope.recent_direct_conversation_of_messages prior=[]);
      check "not quoted as passive Discord chatter"
        (Keeper_passive_context.select ~succeeded:(fun _ -> assert false)
          ~conversation_id ~trigger_message_id:"999" prior = Ok None);
      let control = {question with disposition=Conversation;delivery_provenance=None;mentions} in
      check "normal mentions of the same words still reach the parent"
        (Scope.pending_messages_of_messages ~targets:[keeper] [control] <> []);
      let a = Option.get question.delivery_provenance and b = Option.get response.delivery_provenance in
      check "one pair of durable slots"
        (a.delivery_key=b.delivery_key && a.transcript_slot=Accepted_user && b.transcript_slot=Terminal_result)
    | _ -> Alcotest.fail "missing or repeated transcript pair" in
  send ~network:`Slack ~event:"1.0" `Confirmed;
  send ~network:`Slack ~event:"2.0" `Cancelled;
  send ~network:`Discord ~event:"112" `Unknown;
  check_librarian base_path;
  check_read_back_after_a_clear ~base_path;
  check "no dialogue opened a parent input"
    (Keeper_event_queue_persistence.load_state_result ~base_path ~keeper_name:keeper
     |> require |> Keeper_event_queue_state.intake_ordered_selections = [])
;;

let with_fixture work () =
  let root = Filename.temp_dir "conversation-replay-" "" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree root) (fun () ->
    Eio_main.run (fun env -> Eio.Switch.run (fun sw -> exercise env sw root work)))
;;

let order ~uid ~base_path ~database =
  let result r = require (Result.map_error Keeper_owner_error.error_to_string r) in
  let owner = Keeper_owner_registry.get ~base_path ~keeper_name:keeper
    |> Result.map_error Keeper_owner_registry.lookup_error_to_string |> require in
  let db = database () in
  let fork,_,_,_ = envelope ~uid ~network:`Slack ~event:"1.0" () in
  let waiting = match ok (S.submit db ~now:1. fork) with Created row | Existing row -> row in
  let submit d =
    let operation_id,source,input = ordinary d in
    ignore (result (Keeper_owner.submit_operation owner ~operation_id ~source ~input));
    operation_id in
  let claim () = result (Keeper_owner.claim_next_operation owner) in
  let take expected =
    let active = claim () |> Option.get in
    check "claim the eligible room only"
      (Keeper_chat_operation.Operation_id.equal active.operation_id expected);
    ignore (result (Keeper_owner.succeed_running_operation owner ~operation_id:expected ~outcome_ref:"recorded")) in
  let refresh () = result (Keeper_owner.wake_operation_drain owner) in
  let _,same,_,_ = envelope ~uid ~network:`Slack ~root:"1.0" ~event:"1.1" ~speaker:"999" () in
  let after = submit same in
  check "ordinary work waits for the same fork even before service"
    (not (Keeper_owner.operation_projection owner).has_claimable_queued && claim ()=None);
  let _,other,_,_ = envelope ~uid ~network:`Slack ~event:"2.0" () in
  take (submit other);
  let settled = ok (S.request_cancel db ~now:3. waiting) in
  refresh ();
  check "a settlement without handoff still owns the room" (claim ()=None);
  ignore (ok (S.accept_receipt db ~now:4. settled (Option.get (S.receipt settled))));
  refresh ();
  check "release restores claimability" (Keeper_owner.operation_projection owner).has_claimable_queued;
  take after;
  let private_reply,_,_,_ = envelope ~uid ~network:`Discord ~event:"101" () in
  ignore (ok (S.submit db ~now:5. private_reply));
  let running = ok (S.claim ~uid:(Keeper_id.Uid.to_string uid) db ~now:6. ~keeper ~trace) |> Option.get in
  let draft : F.draft = {text="unconfirmed";runtime="local";input_tokens=None;output_tokens=None} in
  let issuing = ok (S.change db ~now:7. running (Begin_effect (draft,Authorized))) in
  let unknown = ok (S.change db ~now:8. issuing (Outcome_unknown "interrupted")) in
  let _,same,_,_ = envelope ~uid ~network:`Discord ~event:"102" () in
  let after = submit same in
  let _,other,_,_ = envelope ~uid ~network:`Discord ~event:"103" ~channel:"654" () in
  take (submit other);
  check "an unconfirmed reply holds its channel until the transcript has it" (claim ()=None);
  ignore (ok (S.accept_receipt db ~now:9. unknown (Option.get (S.receipt unknown))));
  refresh ();
  check "an unconfirmed reply does not hold its channel for good"
    (Keeper_owner.operation_projection owner).has_claimable_queued;
  take after
;;

let prior_turns ~uid ~base_path ~database:_ =
  let result r = require (Result.map_error Keeper_chat_operation_store.error_to_string r) in
  let path = Filename.concat base_path "separate-chat.db" in
  let store = result (Keeper_chat_operation_store.open_or_create ~path) in
  Fun.protect ~finally:(fun () -> result (Keeper_chat_operation_store.close store)) @@ fun () ->
  let _,first,_,_ = envelope ~uid ~network:`Slack ~event:"1.0" () in
  let _,second,_,_ = envelope ~uid ~network:`Slack ~event:"2.0" () in
  let _,same,_,_ = envelope ~uid ~network:`Slack ~event:"1.1" ~root:"1.0" ~speaker:"999" () in
  let submit d =
    let operation_id,source,input = ordinary d in
    ignore (result (Keeper_chat_operation_queue.submit store ~now:1. ~operation_id ~source ~input));
    operation_id in
  let head = submit first in
  ignore (submit second);
  let pending (d:D.t) = result (Keeper_fork_order.pending_turn store d.address) in
  check "pending ordinary work prevents crossing a prior turn" (pending same);
  let may_start op = Keeper_chat_operation.Operation_id.equal head op.Keeper_chat_operation.operation_id in
  let batch _ candidates =
    check "the batch cannot capture a blocked successor" (List.length candidates=1);
    Ok None in
  ignore (result (Keeper_chat_operation_queue.claim_next ~may_start ~batch store ~now:2.) |> Option.get);
  check "running operations are included" (pending same);
  ignore (result (Keeper_chat_operation_settlement.succeed_running store ~now:3. ~operation_id:head ~outcome_ref:"accepted"));
  check "completed operations no longer own this conversation" (not (pending same) && pending second)
;;

let replacement ~uid ~base_path ~database =
  let result r = require (Result.map_error Keeper_owner_error.error_to_string r) in
  let owner = Keeper_owner_registry.get ~base_path ~keeper_name:keeper
    |> Result.map_error Keeper_owner_registry.lookup_error_to_string |> require in
  let db = database () in
  let old_uid = Keeper_id.Uid.generate () in
  let previous event uid =
    let input,_,_,_ = envelope ~uid ~network:`Slack ~event () in
    let request = if Keeper_id.Uid.equal uid old_uid then input else {input with trace="retired"} in
    match ok (S.submit db ~now:1. request) with Created row | Existing row -> row in
  let submit root =
    let _,next,_,_ = envelope ~uid ~network:`Slack ~event:(root ^ "1") ~root () in
    let operation_id,source,input = ordinary next in
    ignore (result (Keeper_owner.submit_operation owner ~operation_id ~source ~input));
    let active = result (Keeper_owner.claim_next_operation owner) |> Option.get in
    check "no inherited claim obstruction" (Keeper_chat_operation.Operation_id.equal active.operation_id operation_id);
    ignore (result (Keeper_owner.succeed_running_operation owner ~operation_id ~outcome_ref:"ordinary")) in
  List.iter (fun (n,prior_uid) ->
    ignore (previous (n ^ ".0") prior_uid);
    submit (n ^ ".0");
    let stale = previous (n ^ ".2") prior_uid in
    ignore (ok (S.request_cancel db ~now:2. stale));
    submit (n ^ ".2")) ["1",uid;"2",old_uid];
  let fresh,_,_,_ = envelope ~uid ~network:`Slack ~event:"2.04" ~root:"2.0" () in
  ignore (ok (S.submit db ~now:3. fresh));
  check "no channel admission with missing owner UID"
    (ok (S.claim db ~now:4. ~keeper ~trace) = None);
  let chosen = ok (S.claim ~uid:(Keeper_id.Uid.to_string uid) db ~now:4. ~keeper ~trace)
    |> Option.get in
  check "a reused trace cannot let a retired ticket hide this owner" (chosen.id=F.id fresh)
;;

let transient ~uid ~base_path ~database:_ =
  let owner = Keeper_owner_registry.get ~base_path ~keeper_name:keeper
    |> Result.map_error Keeper_owner_registry.lookup_error_to_string |> require in
  let path = Filename.concat (Common.masc_dir_from_base_path ~base_path) "keeper-forks.sqlite3" in
  Unix.mkdir path 0o700;
  let _,d,_,_ = envelope ~uid ~network:`Discord ~event:"111" () in
  let native_id,source,input = ordinary d in
  check "a missing journal cannot be captured with a native id"
    (Result.is_error (Keeper_owner.submit_operation owner ~operation_id:native_id ~source ~input));
  let operation_id = require (Keeper_operation_id.of_string "ordinary-turn") in
  ignore (Keeper_owner.submit_operation owner ~operation_id ~source ~input
    |> Result.map_error Keeper_owner_error.error_to_string |> require);
  let blocked = Keeper_owner.operation_projection owner in
  check "failed room read is not a permission or an operation store fault"
    (blocked.channel_observation_due && not blocked.has_claimable_queued && not blocked.store_unavailable);
  Unix.rmdir path;
  let clock = Eio_context.get_clock_opt () |> Option.get in
  let rec observe () =
    let fresh = Keeper_owner.operation_projection owner in
    if fresh.channel_observation_due then (Eio.Time.sleep clock 0.02; observe ())
    else check "readiness recovered without another mailbox command" fresh.has_claimable_queued in
  Eio.Time.with_timeout_exn clock 12. observe
;;

module Registry = Keeper_owner_registry
module A = Keeper_fork_admission
module Id = Keeper_operation_id

let owner_for ~base_path =
  Registry.get ~base_path ~keeper_name:keeper
  |> Result.map_error Registry.lookup_error_to_string |> require
;;

let accepted result = require (Result.map_error Registry.command_error_to_string result)
let owned result = require (Result.map_error Keeper_owner_error.error_to_string result)

(* Park execution so a replay sees precisely the durable admission.
   The installed supervisor is removed again before the final replay. *)
let with_intake ?(io:Keeper_fork_runner.io={run=(fun f -> f ())}) ~uid ~base_path ~database f =
  let hooks : Keeper_fork_runner.hooks =
    { now=Unix.gettimeofday; io
    ; active_owner=(fun ~keeper:_ -> Some {trace;uid=Some (Keeper_id.Uid.to_string uid);current=(fun () -> false)})
    ; capture=(fun _ -> Alcotest.fail "unexpected radio event")
    ; panel=(fun ~owner:_ ~same_station:_ _ -> Alcotest.fail "unexpected panel")
    ; prepare=(fun ~owner:_ _ -> Alcotest.fail "paused computation")
    ; deliver=(fun _ ~receipt:_ -> Alcotest.fail "paused delivery")
    ; observe=(fun _ -> None); error=(fun ~keeper:_ detail -> Alcotest.fail detail) } in
  let owner = owner_for ~base_path in
  let meta = Option.get (Keeper_owner.projection owner).meta in
  Eio.Switch.run @@ fun sw ->
  let runner = Keeper_fork_workspace.start ~sw ~base_path ~prepare:(fun () -> Ok (database ())) hooks |> require in
  let offer ?(current=fun () -> true) (d:D.t) =
    A.offer ~runner ~current ~meta ~route:"test" ~address:d.address ~source:d.source ~message
    |> require in
  f owner offer
;;

(* A fork starts only beside other work of the Keeper. *)
let occupy ~uid owner =
  let _,d,_,_ = envelope ~uid ~network:`Slack ~channel:"999" ~event:"9.0" () in
  let _,source,input = ordinary d in
  let operation_id = require (Id.of_string "other-work") in
  ignore (owned (Keeper_owner.submit_operation owner ~operation_id ~source ~input))
;;

let native ~base_path ?offer d =
  let operation_id,source,input = ordinary d in
  Registry.submit_connector_operation ~base_path ~keeper_name:keeper ~operation_id ~source ~input ~offer
;;

let expect_fork = function
  | Keeper_operation_inventory.Channel_fork receipt -> receipt
  | Ordinary_turn _ -> Alcotest.fail "unexpected ordinary turn"
;;

let expect_turn = function
  | Keeper_operation_inventory.Ordinary_turn acceptance -> acceptance
  | Channel_fork _ -> Alcotest.fail "unexpected channel fork"
;;

let simultaneous ~uid ~base_path ~database =
  let _,d,_,_ = envelope ~uid ~network:`Discord ~event:"111" () in
  let operation_id,source,input = ordinary d in
  let expected = F.dialogue_id ~keeper ~operation:(D.operation d.address) in
  with_intake ~uid ~base_path ~database (fun owner offer ->
    let _,first,_,_ = envelope ~uid ~network:`Discord ~channel:"110" ~event:"110" () in
    let alone = native ~base_path ~offer:(offer first) first |> accepted |> expect_turn in
    check "an idle Keeper answers itself" (not alone.existing);
    let candidate = offer d in
    let responses = Eio.Fiber.List.map (fun _ ->
      native ~base_path ~offer:candidate d |> accepted |> expect_fork) (List.init 16 Fun.id) in
    check "one new acknowledgement across a concurrent burst"
      (List.length (List.filter (fun r -> not r.A.existing) responses) = 1);
    check "all retries refer to the same pending receipt"
      (List.for_all (fun (r:A.receipt) -> String.equal r.id expected && r.state=A.Queued) responses);
    check "a disabled offer reuses the original receipt"
      (native ~base_path d |> accepted |> expect_fork).existing;
    let changed = Keeper_chat_operation_payload.input_to_json ~message:"other" ~user_blocks:[]
      ~turn_instructions:None ~surface_context:None ~attachments:[] in
    check "a changed message cannot reuse or replace the fork"
      (Result.is_error (Keeper_owner.submit_connector_operation owner ~operation_id ~source ~input:changed ~offer:None));
    check "a generic caller cannot create a duplicate operation"
      (Result.is_error (Keeper_owner.submit_operation owner ~operation_id ~source ~input));
    check "no chat row" (owned (Keeper_owner.exact_operation owner operation_id)=None);
    let _,next,_,_ = envelope ~uid ~network:`Discord ~event:"112" () in
    check "authority lost while waiting for intake"
      (Result.is_error (native ~base_path ~offer:(offer ~current:(fun () -> false) next) next)));
  check "uninstalled supervisor cannot transfer a previous event to chat"
    (native ~base_path d |> accepted |> expect_fork).existing;
  check "one durable snapshot" (match ok (S.pending_for (database ()) ~keeper) with
    | [row] -> String.equal row.id expected
    | _ -> false)
;;

let race ~uid ~base_path ~database =
  with_intake ~uid ~base_path ~database @@ fun owner offer ->
  occupy ~uid owner;
  for round = 1 to 10 do
    let event = string_of_int (1000 + round) in
    let _,d,_,_ = envelope ~uid ~network:`Discord ~channel:event ~event () in
    let operation_id,source,input = ordinary d in
    let contender () = Keeper_owner.submit_operation owner ~operation_id ~source ~input in
    let connector () = native ~base_path ~offer:(offer d) d |> accepted in
    let turn,admission =
      if round mod 2 = 0 then Eio.Fiber.pair contender connector
      else let a,b = Eio.Fiber.pair connector contender in b,a in
    let chat = owned (Keeper_owner.exact_operation owner operation_id) in
    let id = F.dialogue_id ~keeper ~operation:(D.operation d.address) in
    let fork = ok (S.get (database ()) ~keeper ~id) in
    check "exactly one owner when two producers race"
      (match admission,turn,chat,fork with
       | Keeper_operation_inventory.Ordinary_turn {existing=true;_},Ok _,Some _,None
       | Channel_fork {existing=false;_},Error (Operation_rejected (Idempotency_conflict _)),None,Some _ -> true
       | _ -> false)
  done
;;

let aliases ~uid ~base_path ~database:_ =
  let owner = owner_for ~base_path in
  let generic operation_id d =
    let _,source,input = ordinary d in
    Keeper_owner.submit_operation owner ~operation_id ~source ~input in
  let submit first_new event =
    let _,d,_,_ = envelope ~uid ~network:`Slack ~event () in
    let scoped,_,_ = ordinary d in
    let old = require (Id.of_string (D.legacy_slack_operation ~message:event)) in
    let first,other = if first_new then scoped,old else old,scoped in
    ignore (owned (generic first d));
    check "generic alias cannot create a second row" (Result.is_error (generic other d));
    check "the alias rejection leaves the original receipt available"
      (Id.equal (native ~base_path d |> accepted |> expect_turn).operation.operation_id first);
    check "only the first id exists" (owned (Keeper_owner.exact_operation owner other)=None) in
  submit true "1.0"; submit false "2.0";
  check "one operation per event" ((Keeper_owner.operation_projection owner).queued_count=2)
;;

let lost_ack ~uid ~base_path ~database =
  let failures = ref 0 in
  let io : Keeper_fork_runner.io = { run=(fun f ->
    let result = f () in
    if !failures > 0 then (decr failures; failwith "lost result after I/O");
    result) } in
  with_intake ~io ~uid ~base_path ~database @@ fun owner offer ->
  occupy ~uid owner;
  let attempt failures_left event =
    let _,d,_,_ = envelope ~uid ~network:`Discord ~event () in
    let current () = failures := failures_left; true in
    let first = native ~base_path ~offer:(offer ~current d) d in
    let repeated = native ~base_path d |> accepted |> expect_fork in
    check "matching retry finds the same durable event" (repeated.existing && !failures=0);
    first,repeated in
  let confirmed,after = attempt 1 "333" in
  check "read back the original admission instead of resubmitting"
    ((accepted confirmed |> expect_fork).id=after.id);
  let unknown,_ = attempt 2 "334" in
  check "a missing commit and read acknowledgement cannot be classified as rejection"
    (match unknown with
     | Error (Registry.Command_rejected (Keeper_owner_error.Store_unavailable _)) -> true
     | _ -> false);
  let projection = Keeper_owner.operation_projection owner in
  check "the independent chat journal remains available"
    (not projection.store_unavailable && projection.queued_count=1);
  check "one journal row per interrupted receipt" (List.length (ok (S.pending_for (database ()) ~keeper))=2)
;;

let mixed ~uid ~base_path ~database =
  let slack ?channel ?root event =
    let _,d,_,_ = envelope ?channel ?root ~uid ~network:`Slack ~event () in d in
  with_intake ~uid ~base_path ~database @@ fun owner offer ->
  let first = slack "1.0" in
  let _,source,input = ordinary first in
  let legacy = require (Id.of_string (D.legacy_slack_operation ~message:first.address.message)) in
  ignore (owned (Keeper_owner.submit_operation owner ~operation_id:legacy ~source ~input));
  let submit d = native ~base_path ~offer:(offer d) d |> accepted in
  let seen = expect_turn (submit first) in
  check "an older receipt survives an upgrade" (seen.existing && Id.equal legacy seen.operation.operation_id);
  let other = slack ~channel:"111" "1.0" in
  check "same time, different channel" (not (expect_fork (submit other)).existing);
  let _,source,input = ordinary other in
  check "the alternate Slack id cannot acquire an existing channel fork"
    (Result.is_error (Keeper_owner.submit_operation owner ~operation_id:legacy ~source ~input));
  check "the old wire id reads the existing scoped fork"
    (match Keeper_owner.submit_connector_operation owner ~offer:None ~operation_id:legacy ~source ~input with
     | Ok (Channel_fork {existing=true;_}) -> true
     | _ -> false);
  let queued = slack ~root:"1.0" "1.1" in
  check "a queued ordinary turn cannot be overtaken" (not (expect_turn (submit queued)).existing);
  ignore (Option.get (owned (Keeper_owner.claim_next_operation owner)));
  check "an ordinary replay stays in the original lane" (expect_turn (submit queued)).existing;
  let busy = slack ~root:"1.0" "1.2" in
  check "a running turn retains the conversation" (not (expect_turn (submit busy)).existing);
  check "independent thread still enters the journal" (not (expect_fork (submit (slack "2.0"))).existing);
  check "exact destinations only" (List.length (ok (S.pending_for (database ()) ~keeper))=2)
;;

let () =
  let case label f = Alcotest.test_case label `Quick (with_fixture f) in
  Alcotest.run "channel handoff"
    ["delivery",[case "settlement, partial replay and parent isolation" transcript;
                 case "a fork that sent nothing hands its message back once" hand_back;
                 case "the owner orders ordinary work behind the right room" order;
                 case "earlier queued and running turns stay serial" prior_turns;
                 case "new lifetime bypasses retired wait and undeliverable handoff" replacement;
                 case "transient journal read failure rearms observation" transient;
                 case "simultaneous admissions and lost acknowledgements" simultaneous;
                 case "racing a generic operation with a native receipt" race;
                 case "Slack aliases in both arrival orders" aliases;
                 case "lost commit and read acknowledgements" lost_ack;
                 case "legacy Slack receipts and mixed-order admission" mixed]]
;;
