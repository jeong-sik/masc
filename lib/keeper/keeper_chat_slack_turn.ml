(* See [keeper_chat_slack_turn.mli]. *)

module Answer = Keeper_chat_slack_answer
module Blocks = Keeper_chat_slack_blocks
module Calls = Keeper_chat_slack_calls
module Chat = Keeper_chat_blocks
module Draft = Keeper_chat_reply_draft
module Events = Keeper_chat_events
module Laws = Connector_laws
module Live = Keeper_chat_slack_live
module Media = Keeper_chat_slack_media
module Ownership = Keeper_chat_response_ownership
module Post = Keeper_chat_slack_post
module Questions = Keeper_chat_slack_questions
module Receipt = Keeper_chat_slack_receipt
module Release = Keeper_chat_slack_release
module Stream = Keeper_chat_slack_stream

type prepare_files =
  base_path:string ->
  keeper_name:string ->
  Keeper_chat_reply_media.batch ->
  Keeper_chat_reply_media.preparation

type t =
  { keeper_name : string
  ; calls : Calls.t
  ; receipt : Receipt.t
  ; questions : Questions.t
  ; live : Live.t
  ; media : Media.t
  ; answer : Answer.t
  ; review : (Release.reply -> (unit, string) result) option
  ; share : Media.share option
  ; prepare_files : prepare_files
  ; remark : content:string -> (unit, Post.error) result
      (* A message beside the reply. It is no evidence that the reply arrived. *)
  ; on_upload : Connector_upload.t -> unit
  ; on_send_result : (unit, Post.error) result -> unit
  ; mutable draft : Draft.t
  ; mutable ownership : Ownership.t
  }

let reviewing t = Option.is_some t.review
let end_session t = Calls.end_session t.calls (Live.last_session_status t.live)

(* A replacement can deliver the full answer while the original draft
   remains on Slack. Such a failure to clean up does not fail the answer. *)
let settle ?(complete_answer = false) t result =
  match result, Calls.unfinished_cleanup t.calls with
  | Error _, _ | Ok (), None -> t.on_send_result result
  | Ok (), Some (method_name, error) ->
    if complete_answer
    then (
      t.on_send_result (Ok ());
      let disposition =
        match Slack_rest_client.send_effect error with
        | Slack_rest_client.Not_sent -> "not sent"
        | Slack_rest_client.Refused _ -> "refused"
        | Slack_rest_client.Maybe_sent -> "unconfirmed"
      in
      Log.Keeper.warn ~keeper_name:t.keeper_name
        "keeper_chat_slack: answer delivered, cleanup %s %s" method_name disposition)
    else t.on_send_result (Error error)
;;

let discard_stream t ~failure =
  Result.iter_error
    (fun error ->
       Log.Keeper.warn "keeper_chat_slack: %s: %s" failure
         (Format.asprintf "%a" Post.pp_error error))
    (Live.discard t.live)
;;

(* ------------------------------------------------------------------ *)
(* The end of a run *)

(* What the run leaves for the channel. Every field but [prepared] is read
   before the reviewer, who can suspend, sees it. *)
type outgoing =
  { projection : Chat.connector_projection option
  ; blocks : Blocks.described_block list
  ; prepared : Keeper_chat_reply_media.preparation Lazy.t
      (* Resolved and masked once: the upload reuses the exact reviewed files. *)
  }

let has_words = function
  | Some (Chat.Connector_text _ | Chat.Connector_waiting_text _ | Chat.Connector_status _) ->
    true
  | Some Chat.Connector_no_visible_reply | None -> false
;;

let outgoing t (final : Draft.delivery) =
  let projection =
    match final.projection with
    | Some (Chat.Connector_status _ | Chat.Connector_text _ | Chat.Connector_waiting_text _)
      when reviewing t && Option.is_none final.answer_turn ->
      (* A server reconciliation without settled reply details, or a
         status for a waiting turn, belongs to the operator. A checkpoint
         can still carry files that only this attempt knows about. *)
      None
    | Some (Chat.Connector_text text) ->
      Some (Chat.Connector_text (Keeper_chat_slack_text.redact text))
    | Some (Chat.Connector_waiting_text text) ->
      Some (Chat.Connector_waiting_text (Keeper_chat_slack_text.redact text))
    | Some (Chat.Connector_status _ | Chat.Connector_no_visible_reply) | None ->
      final.projection
  in
  match final.media with
  | Laws.Omit_media ->
    Media.drop_files t.media ~because:"this outcome carries no reply media";
    { projection; blocks = []; prepared = lazy (Ok []) }
  | Laws.Include_media ->
    { projection
    ; blocks = Media.blocks t.media
    ; prepared = lazy (Media.prepare t.media ~prepare_files:t.prepare_files)
    }
;;

let ask_release t (final : Draft.delivery) out =
  match t.review with
  | None -> Ok ()
  | Some review ->
    let text =
      match out.projection with
      | Some (Chat.Connector_text text | Chat.Connector_waiting_text text) -> text
      | Some (Chat.Connector_status _ | Chat.Connector_no_visible_reply) | None -> ""
    in
    let items, unprepared =
      match Lazy.force out.prepared with
      | Ok items -> items, 0
      | Error failure -> [], failure.count
    in
    Release.ask review
      ~private_refs:(Media.private_refs t.media)
      ~stage:(Keeper_chat_run_signal.reply_stage final.projection)
      ~text
      ~blocks:(List.map (fun (block : Blocks.described_block) -> block.shown) out.blocks)
      ~items
      ~unavailable_files:(Media.unread_files t.media + unprepared)
;;

(* The answer, and only the answer, can be rated. *)
let feedback_buttons t (final : Draft.delivery) =
  match final.answer_turn with
  | None -> []
  | Some _ when reviewing t -> []
  | Some turn ->
    (match Slack_feedback.buttons_block ~keeper_name:t.keeper_name ~turn with
     | Some block -> [ block ]
     | None ->
       Log.Keeper.warn
         "keeper_chat_slack: no feedback buttons for %s: the value passes Slack's limit"
         (Ids.Turn_ref.to_string turn);
       [])
;;

(* What now stands in the channel as the reply of the run. *)
type left =
  | Words of { is_answer : bool }
  | Media_alone
  | Files_already_reported
  | Nothing

(* A run without words: links and media alone, files alone, or nothing. *)
let send_media_alone t ~event_blocks ~send_files =
  let any_file_sent = send_files Laws.No_evidence in
  match event_blocks, any_file_sent, Media.missing t.media with
  | _ :: _, _, _ ->
    (* Media-only turns carry their own visible receipt. *)
    Answer.blocks t.answer event_blocks, Media_alone
  | [], true, None ->
    (* Every requested file is visible. An interruption while
       removing the card stream cannot retract this receipt. A message that
       stays is reported as unfinished cleanup ([settle]). *)
    Receipt.settle t.receipt ~answer:None (Ok ());
    ignore (Live.discard t.live : (unit, Post.error) result);
    Ok (), Files_already_reported
  | [], (true | false), Some error ->
    (* Keep the media failure even if cleanup also fails. *)
    discard_stream t ~failure:"stream cleanup failed after media upload error";
    Error error, Media_alone
  | [], false, None ->
    (* The turn left no answer here: an external effect
       delivered it, the Keeper chose silence, or the run ended
       without one. The stream messages and their cards go away. *)
    Live.discard t.live, Nothing
;;

let send t (final : Draft.delivery) out ~send_files =
  let event_blocks = List.map (fun (block : Blocks.described_block) -> block.wire) out.blocks in
  let send_files preview =
    if has_words out.projection || not (List.is_empty event_blocks)
    then Receipt.await t.receipt preview;
    send_files preview
  in
  let words text ~feedback ~answer =
    Answer.reply t.answer text ~event_blocks ~feedback ~answer
      ~selected:final.prefix_response
      ~send_files:(fun preview -> ignore (send_files preview : bool))
  in
  match out.projection with
  | Some (Chat.Connector_text text) ->
    ( words text ~feedback:(feedback_buttons t final) ~answer:final.answer_turn
    , Words { is_answer = Option.is_some final.answer_turn } )
  | Some (Chat.Connector_waiting_text text) ->
    (* The request is still open, so there is nothing to rate yet. *)
    ( words text ~feedback:[] ~answer:None
    , Words { is_answer = Option.is_some final.answer_turn } )
  | Some (Chat.Connector_status status) ->
    (* The status stands in for the turn's text as a block of its own. *)
    ignore (send_files Laws.No_evidence : bool);
    ( Answer.blocks t.answer (event_blocks @ [ Blocks.status_block_json status ])
    , Words { is_answer = false } )
  | Some Chat.Connector_no_visible_reply | None ->
    send_media_alone t ~event_blocks ~send_files
;;

let tell_left_out t ~content =
  let result = t.remark ~content in
  Result.iter_error
    (fun error ->
       Log.Keeper.warn "keeper_chat_slack: could not tell the channel of missing files: %s"
         (Format.asprintf "%a" Post.pp_error error))
    result;
  result
;;

let settle_run t (final : Draft.delivery) out (sent, left) =
  let with_media =
    match sent, Media.missing t.media with
    | Ok (), Some error -> Error error
    | Error _, _ | Ok (), None -> sent
  in
  (* A media-only answer needs all its files. For a text answer keep
     the text receipt independent of any missing supplementary file.
     A text that did not arrive says more than its missing files. *)
  let files_only = not (has_words out.projection) in
  let body = if files_only then with_media else sent in
  let needs_receipt, carries_answer =
    match left with
    | Words { is_answer } -> true, is_answer
    | Media_alone -> true, true
    | Files_already_reported -> false, true
    | Nothing -> false, false
  in
  (* Only text the channel received in full names the answer; a failed
     or partial send reports its result without it. *)
  if needs_receipt
  then
    Receipt.settle t.receipt body
      ~answer:(if Result.is_ok body then final.answer_turn else None);
  (* An unreviewed missing-file notice cannot follow a reviewed reply.
     Preserve the failure for the operator, including supplementary files.
     Even a successful missing-file notice leaves the answer incomplete. *)
  let result =
    Media.settle t.media ~reviewed:(reviewing t) ~files_only
      ~body_complete:(Result.is_ok body) ~tell:(tell_left_out t) with_media
  in
  settle t result
    ~complete_answer:(carries_answer && Option.is_none (Media.untold t.media))
;;

let run_finished t =
  let edit_cards = Questions.withdraw t.questions ~outcome_label:"실행 종료로 취소됨" in
  let final = Draft.delivery t.draft in
  let out = outgoing t final in
  let send_files preview =
    match final.media with
    | Laws.Omit_media ->
      edit_cards ();
      false
    | Laws.Include_media ->
      Media.send_files t.media ~share:t.share ~receipt:t.receipt ~on_upload:t.on_upload
        ~required:(not (has_words out.projection))
        ~preview ~before_send:edit_cards out.prepared
  in
  settle_run t final out
    (match ask_release t final out with
     | Ok () -> send t final out ~send_files
     | Error detail ->
       Media.drop_files t.media ~because:"the answer was not released";
       Error (Post.Other detail), Nothing);
  end_session t
;;

let run_failed t issue =
  if reviewing t
  then (
    Media.drop_files t.media ~because:"the reviewed turn failed";
    settle t (Error (Post.Other "Slack turn ended before releasing an answer")))
  else (
    Receipt.await t.receipt Laws.No_evidence;
    Questions.withdraw_all t.questions ~outcome_label:"오류로 취소됨";
    let result = Answer.notice t.answer (Keeper_chat_run_signal.failure_notice issue) in
    settle t result;
    Receipt.settle t.receipt ~answer:None result;
    end_session t)
;;

(* The turn closed the bus before any terminal event: there is no
   reply to deliver, so the stream goes away, and the turn layer is
   waiting on this result. The settlement names the missing terminal
   whatever the cleanup returns; a failed cleanup is logged. *)
let closed t =
  Questions.withdraw_all t.questions ~outcome_label:"연결 종료로 취소됨";
  discard_stream t ~failure:"stream cleanup after a closed bus failed";
  t.on_send_result
    (Error (Post.Other "Keeper turn closed its event bus without a terminal event"));
  end_session t
;;

(* An interrupted turn -- the session's stop button, a dashboard stop, a
   Steer -- fails the switch this fiber runs on, so it leaves mid-wait
   without a terminal event. Slack does not move a session out of
   [processing] by itself, so its status is set either way. *)
let interrupted t =
  Questions.withdraw_all t.questions ~outcome_label:"중단됨";
  Live.stop_interrupted t.live;
  end_session t
;;

(* ------------------------------------------------------------------ *)
(* While the run works *)

let run_started t =
  Questions.withdraw_all t.questions ~outcome_label:"새 실행으로 취소됨";
  Live.start_run t.live;
  Calls.set_status t.calls Post.Session_processing;
  t.draft <- Draft.empty;
  Media.restart t.media ~because:"a new run started before this one finished";
  t.ownership <- Ownership.create ()
;;

(* The interrupted attempt's text and blocks are dropped, and its open cards
   end as errors. *)
let attempt_restarted t event =
  Live.retire_text t.live;
  Live.show_cards t.live event;
  Questions.withdraw_all t.questions ~outcome_label:"재시도로 취소됨";
  Calls.resume t.calls;
  Calls.restart_preview t.calls;
  t.ownership <- Ownership.retire_attempt t.ownership;
  t.draft <- Draft.attempt_restarted t.draft;
  Media.restart t.media ~because:"the runtime attempt restarted"
;;

(* A delayed delta of a superseded response is dropped. *)
let when_owned t response use =
  match Ownership.admit t.ownership response with
  | Ownership.Stale -> ()
  | Ownership.Admitted ownership | Ownership.Server_written ownership ->
    t.ownership <- ownership;
    use ()
;;

let add_text t ~response text =
  when_owned t response (fun () ->
    (match Stream.stream_response (Live.stream t.live) with
     | Some shown when not (Events.same_text_response shown response) -> Live.replace t.live
     | Some _ | None -> ());
    t.draft <- Draft.append_text t.draft ~response text;
    Live.show_text t.live ~response t.draft)
;;

(* The open response turned into a tool call: its text was narration. Remove
   it before the card shows, so the two never share a message. *)
let tool_started t event =
  Live.retire_text t.live;
  Live.show_cards t.live event;
  t.draft <- Draft.tool_call_started t.draft
;;

let reply_decided t (details : Events.reply_details) =
  t.draft <- Draft.settle t.draft details;
  let final = Draft.delivery t.draft in
  (* The final response can be selected without a delta of its own. *)
  (match Live.stream t.live, details.terminal_stream_scope with
   | Stream.Unconfirmed_preview { response = Some response; _ }, Some _ ->
     if
       not (Option.exists (Events.same_text_response response) final.selected_response)
     then Live.replace t.live
   | Stream.Unconfirmed_preview { response = None; _ }, _
   | Stream.Unconfirmed_preview _, None
   | ( ( Stream.Not_started
       | Stream.Open _
       | Stream.Stopped_by_user _
       | Stream.Finished
       | Stream.Unavailable )
     , _ ) -> ());
  (* Approval waits can also end on cancellation or a closed bus. *)
  Questions.set_reply_waits t.questions
    (match final.projection with
     | Some
         ( Chat.Connector_waiting_text _
         | Chat.Connector_status { kind = Chat.Awaiting_gate_approval } ) -> true
     | Some
         ( Chat.Connector_text _
         | Chat.Connector_no_visible_reply
         | Chat.Connector_status { kind = Chat.Continuation_checkpoint } )
     | None -> false)
;;

(* The session is [suspended] while a question waits, and [processing] again
   once every one is settled. *)
let approval_settled t ~approval_id outcome =
  Questions.settle t.questions ~approval_id outcome;
  match Questions.plan_phase t.questions with
  | Some phase -> Live.show_phase t.live phase
  | None ->
    Live.show_phase t.live Stream.Plan_working;
    Calls.resume t.calls
;;

type step =
  | Reading
  | Settled

let on_event t (event : Events.keeper_chat_event) =
  match event with
  | Run_finished { run_id = _ } ->
    run_finished t;
    Settled
  | Event_error { issue; _ } ->
    run_failed t issue;
    Settled
  | Run_started { run_id = _; thread_id = _ } ->
    run_started t;
    Reading
  | Agent_core_runtime_attempt_started _ ->
    attempt_restarted t event;
    Reading
  | Text_delta { text; response } ->
    add_text t ~response text;
    Reading
  | Reply_details details ->
    reply_decided t details;
    Reading
  | Tool_call_start _ | Native_tool_start _ ->
    tool_started t event;
    Reading
  | Tool_call_admitted _
  | Tool_call_args _
  | Tool_call_args_snapshot _
  | Tool_call_end _
  | Tool_result_ready _
  | Native_tool_end _
  | Native_tool_progress _ ->
    Live.show_cards t.live event;
    Reading
  | Agent_core_stream_protocol_error error ->
    (* Interim stream diagnostics belong in the operator event journal /
       Dashboard / TUI and live task-card status, not as permanent plain
       messages in the user's Slack thread. *)
    Live.show_cards t.live event;
    Log.Keeper.warn ~keeper_name:t.keeper_name
      "keeper_chat_slack: stream protocol diagnostic: %s"
      (Events.stream_protocol_error_summary error);
    Reading
  | Tool_approval_requested
      { tool_call_id; approval_id; tool_call_name; args; question; because } ->
    (* The journal also records attempts answered from memory. The adapter
       may read a request after cancellation, settlement or displacement. *)
    let waits () = Questions.waits t.questions ~tool_call_id ~approval_id in
    if waits ()
    then (
      Questions.ask t.questions ~tool_call_id ~approval_id ~tool_call_name ~args ~question
        ~because;
      Option.iter (Live.show_phase t.live) (Questions.plan_phase t.questions);
      if waits () then Calls.set_status t.calls Post.Session_suspended);
    Reading
  | Tool_approval_settled { tool_call_id = _; approval_id; outcome } ->
    if Questions.is_open t.questions approval_id then approval_settled t ~approval_id outcome;
    Reading
  | Agent_core_media_delta { media_type; media_ref; response; _ } ->
    when_owned t (Events.Observed_response response) (fun () ->
      Media.generated t.media ~media_type media_ref);
    Reading
  | Link_block { url; title; description; image = _ } ->
    Media.link t.media ~url ~title ~description;
    Reading
  | Image_block { url; caption } ->
    Media.image t.media ~caption url;
    Reading
  | Audio_block { token; message_text; _ } ->
    Media.voice t.media ~message_text token;
    Reading
  | Attachment_emitted { attachment_id; role; tool_call_id = _; caption } ->
    (* A tool's files come from the call's own record of what it stored,
       so the reply carries the images, voice and music this turn made.
       The asker's upload is never sent back. *)
    (match role with
     | Events.Attachment_user -> Media.keep_private t.media attachment_id
     | Events.Attachment_tool | Events.Attachment_assistant ->
       Media.attachment t.media ~title:caption attachment_id);
    Reading
  (* The reply is settled once, at Run_finished, from Reply_details, which names
     what the run delivers: a status block or a settled external effect adds
     nothing here. *)
  | Text_message_start _
  | Text_message_end
  | External_effect_completed _
  | Status_block _
  | Provider_retry_observed _
  | Batch_bound _
  | Continuation_checkpoint _
  | Agent_core_stream_connected
  | Agent_core_stream_ping
  | Agent_core_stream_message_start _
  | Agent_core_stream_message_delta _
  | Agent_core_stream_message_stop _
  | Agent_core_content_block_start _
  | Agent_core_content_block_stop _
  | Model_content_activity _
  | Agent_core_thinking_delta _
  | Agent_core_thinking_snapshot _
  | Agent_core_thinking_signature_delta _
  | Tool_transcript_committed _
  | Tool_context_block _ -> Reading
;;

let rec read t events =
  match Events.subscribe events with
  | Events.Closed -> closed t
  | Events.Next event ->
    (* The internal bus retains private diagnostics. Project errors before
       formatting anything that can reach a channel or an accepted reply. *)
    (match on_event t (Events.public_content ~redact_text:Fun.id event) with
     | Reading -> read t events
     | Settled -> Events.reader_gone events)
;;

let run ~keeper_name ~mentionable ?(extra_mentionable = fun () -> []) ~events
    ?stream_transport ~send_plain ~send_blocks ~approval_pending ~post_approval
    ?update_approval ?approval_context ?set_activity_status ?session_turn ?now ?base_path
    ?upload_files ?(prepare_media = Keeper_chat_reply_media.prepare) ?base_url
    ?release_reply ?(on_upload = fun _ -> ()) ?(on_visible_reply = fun ~answer:_ _ -> ())
    ?(on_send_result = fun _ -> ()) () =
  let reviewing = Option.is_some release_reply in
  (* A reviewer sees the complete public answer once. No draft, session
     metadata, tool prompt or progress can precede that decision. *)
  let unless_reviewing given = if reviewing then None else given in
  let receipt = Receipt.create on_visible_reply in
  let on_post = Receipt.on_post receipt in
  let calls =
    Calls.create ?now
      ?session_turn:(unless_reviewing session_turn)
      ?send_status:(unless_reviewing set_activity_status)
      ()
  in
  let questions =
    Questions.create ~keeper_name
      (* NDT-OK: durable approval timestamps use wall time. Tests can inject
         both the pacing clock and this one. *)
      ~now:(Option.value now ~default:Unix.gettimeofday)
      ~waits:approval_pending
      ~post:(fun ~pending -> if reviewing then None else post_approval ~pending)
      ?edit:(unless_reviewing update_approval)
      ?context:(unless_reviewing approval_context)
      ()
  in
  let live =
    Live.create
      ?transport:
        (Option.map (Calls.transport calls ~on_post) (unless_reviewing stream_transport))
      ~calls ~receipt ~questions
      ~mentionable:(if reviewing then [] else mentionable)
      ~extra_mentionable:(if reviewing then fun () -> [] else extra_mentionable)
      ()
  in
  let media = Media.create ~keeper_name ?base_path ?base_url () in
  let answer : Answer.t =
    { live
    ; receipt
    ; media
    ; base_url
    ; reviewing
    ; send_plain =
        (fun ~content -> Receipt.post receipt (fun () -> send_plain ~on_post ~content))
    ; send_blocks =
        (fun ~content ~blocks ->
          Receipt.post receipt (fun () -> send_blocks ~on_post ~content ~blocks))
    }
  in
  let t =
    { keeper_name
    ; calls
    ; receipt
    ; questions
    ; live
    ; media
    ; answer
    ; review = release_reply
    ; share = upload_files
    ; prepare_files = prepare_media
    ; remark = (fun ~content -> send_plain ~on_post:ignore ~content)
    ; on_upload
    ; on_send_result
    ; draft = Draft.empty
    ; ownership = Ownership.create ()
    }
  in
  match read t events with
  | () -> ()
  | exception exn ->
    let backtrace = Printexc.get_raw_backtrace () in
    Eio.Cancel.protect (fun () ->
      Fun.protect
        ~finally:(fun () -> interrupted t)
        (fun () -> Receipt.settle_interrupted receipt));
    Printexc.raise_with_backtrace exn backtrace
;;
