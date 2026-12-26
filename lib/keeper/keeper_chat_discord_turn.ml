(* See [keeper_chat_discord_turn.mli]. *)

module Calls = Keeper_chat_discord_calls
module Chat = Keeper_chat_blocks
module Draft = Keeper_chat_reply_draft
module Events = Keeper_chat_events
module Files = Keeper_chat_discord_files
module Laws = Connector_laws
module Message = Keeper_chat_discord_message
module Ownership = Keeper_chat_response_ownership
module Receipt = Keeper_chat_discord_receipt
module Rest = Discord_rest_client
module Review = Keeper_chat_discord_review
module Rich = Keeper_chat_discord_media
module Trail = Keeper_chat_tool_trail

type t =
  { calls : Calls.t
  ; receipt : Receipt.t
  ; writer : Message.writer
  ; files : Files.t
  ; reply_to_message_id : string option
  ; review : (draft:string -> (unit, string) result) option
  ; show_activity : (unit -> (unit, Rest.error) result) option
  ; new_payload : unit -> Rich.t
  ; on_upload : Connector_upload.t -> unit
  ; on_send_result : (unit, Rest.error) result -> unit
  ; mutable payload : Rich.t
  ; mutable private_refs : string list
  ; mutable trail : Trail.t
  ; mutable activity_failure_logged : bool
  }

(* What the events of a run have made of its reply so far. *)
type run =
  { draft : Draft.t
  ; message : Message.t
  ; ownership : Ownership.t
  }

let new_run nonce =
  { draft = Draft.empty
  ; message = Message.not_requested nonce
  ; ownership = Ownership.create ()
  }
;;

let reviewing t = Option.is_some t.review
let keep_private t reference = t.private_refs <- reference :: t.private_refs

let refresh_activity t =
  match t.show_activity with
  | None -> ()
  | Some show ->
    (match Calls.permitted t.calls show with
     | Ok () -> ()
     | Error error ->
       if not t.activity_failure_logged
       then (
         t.activity_failure_logged <- true;
         Log.Keeper.warn "keeper_chat_discord: native activity refresh failed: %s"
           (Format.asprintf "%a" Rest.pp_error error)))
;;

(* ------------------------------------------------------------------ *)
(* Media that no reply will carry *)

type discard =
  | Run_failed
  | Attempt_replaced
  | Bus_closed

(* An error notice can reach Discord while the failed attempt's media
   must stay private. Keep visible prose and delivery diagnostics separate.
   A discarded attempt leaves no uploads on a later attempt's receipt. *)
let discard_payload t reason =
  match Rich.pending t.payload with
  | None -> Ok ()
  | Some { embeds; uploads } ->
    let cause, terminal =
      match reason with
      | Run_failed -> "turn failed", true
      | Attempt_replaced -> "attempt replaced", false
      | Bus_closed -> "event bus closed", true
    in
    let detail =
      Printf.sprintf "Discord media withheld (%s, embeds=%d, files=%d)" cause embeds uploads
    in
    Log.Keeper.warn "keeper_chat_discord: %s" detail;
    if terminal
    then
      for _ = 1 to uploads do
        t.on_upload (Connector_upload.refused Connector_upload.Discord ~required:false)
      done;
    Error
      (Rest.Other
         { request_id = "keeper_chat_discord.media_withheld"; reason = detail; body_bytes = 0 })
;;

let replace_payload t =
  ignore (discard_payload t Attempt_replaced : (unit, Rest.error) result);
  t.private_refs <- [];
  t.payload <- t.new_payload ()
;;

(* ------------------------------------------------------------------ *)
(* The end of a run *)

(* A failure notice has its own visible receipt and no answer turn. The
   public projection never includes a draft, a diagnostic or a tool trail. *)
let send_notice t run text =
  Message.write t.writer run.message ~selected:None ~text ~trail:None
;;

(* The notice stands in for an answer that did not go out for this reason. *)
let withhold t run ~text reason =
  let notice = send_notice t run text in
  t.on_send_result (Result.bind notice (fun () -> Error reason));
  Receipt.finish t.receipt ~answer:None
;;

type body =
  | Reply of string * string  (* the Keeper's text, and as the message shows it *)
  | Status of string
  | No_text

let body t (final : Draft.delivery) =
  let projection =
    match t.review, final.answer_turn with
    | Some _, None -> None
    | None, _ | Some _, Some _ -> final.projection
  in
  match projection with
  | Some (Chat.Connector_text text | Chat.Connector_waiting_text text) ->
    let shown =
      match final.media with
      | Laws.Omit_media -> text
      | Laws.Include_media ->
        Rich.project t.payload ~reply_to_message_id:t.reply_to_message_id text
    in
    Reply (text, shown)
  | Some (Chat.Connector_status { kind }) -> Status (Chat.status_kind_connector_text kind)
  | Some Chat.Connector_no_visible_reply | None -> No_text
;;

let send_body t run (final : Draft.delivery) ~trail = function
  | Reply (_, text) | Status text ->
    Message.write t.writer run.message ~selected:final.selected_response ~text ~trail
  | No_text ->
    (* Cleanup is operator evidence only. Never reissue a lost
       preview just to delete it after the nonce may have expired. *)
    (match Message.created_id run.message with
     | Some message_id -> Calls.delete t.calls ~message_id
     | None -> Ok ())
;;

let add_embeds t = function
  | Reply (text, _) ->
    List.iter (Rich.embed t.payload) (Keeper_chat_discord_embeds.of_text text)
  | Status _ | No_text -> ()
;;

(* A reviewed delivery shares the exact selected payload with the sender.
   Only descriptions cross the review boundary. *)
let review_parts writes =
  let file (file : Rich.file) =
    Review.file ~media_type:(Rest.upload_media_type file.upload)
      ~bytes:(Rest.upload_byte_size file.upload) ~description:file.description
  in
  List.concat_map
    (function
      | Rich.Embed embed -> [ Review.embed embed ]
      | Rich.Upload (first, rest) -> List.map file (first :: rest)
      | Rich.Unread _ | Rich.Refused _ -> [ Review.unavailable ])
    writes
;;

(* [writes] is resolved once, before the review can suspend. If a table needs
   a text fallback the draft already holds every row of the original answer. *)
let ask_release t (final : Draft.delivery) body ~writes =
  match t.review with
  | None -> Ok ()
  | Some review ->
    let parts =
      match final.media with
      | Laws.Omit_media -> []
      | Laws.Include_media ->
        add_embeds t body;
        review_parts (Lazy.force writes)
    in
    let text =
      match body with
      | Reply (text, _) -> text
      | Status _ | No_text -> ""
    in
    if String.equal text "" && List.is_empty parts
    then Ok ()
    else
      Calls.permitted t.calls (fun () ->
        Review.release review ~text ~parts ~private_refs:t.private_refs)
;;

let send_reply t run (final : Draft.delivery) body ~trail ~writes =
  let media_only =
    match body with
    | No_text -> true
    | Reply _ | Status _ -> false
  in
  let answer = final.answer_turn in
  let withhold_files () =
    match final.media with
    | Laws.Omit_media -> ()
    | Laws.Include_media -> Files.withhold t.files ~media_only (Lazy.force writes)
  in
  let text_result =
    match send_body t run final ~trail body with
    | result -> result
    | exception (Eio.Cancel.Cancelled _ as exn) ->
      let backtrace = Printexc.get_raw_backtrace () in
      Eio.Cancel.protect (fun () ->
        withhold_files ();
        Receipt.finish t.receipt ~answer);
      Printexc.raise_with_backtrace exn backtrace
  in
  let files_result =
    match final.media with
    | Laws.Include_media
      when Laws.may_follow_body media_only (Receipt.text_complete t.receipt) ->
      if not (reviewing t) then add_embeds t body;
      Files.send t.files ~answer ~media_only (Lazy.force writes)
    | Laws.Include_media | Laws.Omit_media ->
      withhold_files ();
      Ok ()
  in
  Receipt.finish t.receipt ~answer;
  Files.settle t.files ~reviewed:(reviewing t) ~media_only
    (Result.bind text_result (fun () -> files_result))
;;

let run_finished t run =
  let final = Draft.delivery run.draft in
  (* A reviewed answer includes no tool trail, even after its release. *)
  let trail = if reviewing t then None else Trail.fenced t.trail in
  let body = body t final in
  let writes =
    lazy (Rich.finish t.payload ~reply_to_message_id:t.reply_to_message_id)
  in
  match ask_release t final body ~writes with
  | Ok () -> t.on_send_result (send_reply t run final body ~trail ~writes)
  | Error error when Calls.withdrawn error -> t.on_send_result (Error error)
  | Error error ->
    let stage = Keeper_chat_run_signal.reply_stage final.projection in
    withhold t run ~text:(Keeper_chat_run_signal.withheld_notice stage) error
;;

let run_failed t run issue =
  let withheld = discard_payload t Run_failed in
  if reviewing t
  then
    withhold t run ~text:(Keeper_chat_notice.message issue)
      (Rest.Request_refused "Discord run failed before review")
  else (
    let result = send_notice t run (Keeper_chat_run_signal.failure_notice issue) in
    t.on_send_result (Result.bind result (fun () -> withheld));
    Receipt.finish t.receipt ~answer:None)
;;

(* The turn closed the bus before any terminal event: there is no
   reply to deliver, so a draft holding its preview goes away, and the
   turn layer is waiting on this result. The settlement names the
   missing terminal whatever the cleanup returns; a failed cleanup is
   logged. *)
let closed t run =
  ignore (discard_payload t Bus_closed : (unit, Rest.error) result);
  Option.iter
    (fun message_id ->
       Result.iter_error
         (fun error ->
            Log.Keeper.warn
              "keeper_chat_discord: draft cleanup after a closed bus failed (msg=%s): %s"
              message_id
              (Format.asprintf "%a" Rest.pp_error error))
         (Calls.delete t.calls ~message_id))
    (Message.created_id run.message);
  t.on_send_result
    (Error
       (Rest.Other
          { request_id = "keeper_chat_discord.bus_closed"
          ; reason = "Keeper turn closed its event bus without a terminal event"
          ; body_bytes = 0
          }))
;;

(* ------------------------------------------------------------------ *)
(* While the run works *)

let show ?(retire = false) t run =
  if reviewing t
  then run
  else
    { run with message = Message.show t.writer run.message ~retire ~trail:t.trail run.draft }
;;

(* Text that is no answer any more leaves the draft now, subject only to
   Discord's Retry-After. Without a tool trail we use a neutral progress
   notice. *)
let retire t run draft = show t { run with draft } ~retire:(Message.holds_text run.message)

(* A delayed delta of a superseded response is dropped. *)
let when_owned run response use =
  match Ownership.admit run.ownership response with
  | Ownership.Stale -> run
  | Ownership.Admitted ownership | Ownership.Server_written ownership ->
    use { run with ownership }
;;

type step =
  | Reading of run
  | Settled

let on_event t ~fresh_nonce run (event : Events.keeper_chat_event) =
  match event with
  | Run_finished { run_id = _ } ->
    run_finished t run;
    Settled
  | Event_error { issue; _ } ->
    run_failed t run issue;
    Settled
  | Run_started { run_id = _; thread_id = _ } ->
    Calls.restart_preview t.calls;
    replace_payload t;
    refresh_activity t;
    (* A new run's work is its own; the previous run's trail was delivered
       with the previous run's reply. *)
    t.trail <- Trail.for_channel ();
    Reading (new_run (fresh_nonce ()))
  | Agent_core_runtime_attempt_started _ ->
    replace_payload t;
    (* The interrupted attempt's text leaves the screen now, by the same
       rule as a tool call start, rather than when the next attempt
       first writes or calls a tool. *)
    let run = { run with ownership = Ownership.retire_attempt run.ownership } in
    Reading (retire t run (Draft.attempt_restarted run.draft))
  | Text_delta { text; response } ->
    Reading
      (when_owned run response (fun run ->
         show t { run with draft = Draft.append_text run.draft ~response text }))
  | Reply_details details -> Reading { run with draft = Draft.settle run.draft details }
  | Tool_call_start _ | Native_tool_start _ ->
    refresh_activity t;
    (* The open response turned into a tool call: its text was narration. *)
    Reading (retire t run (Draft.tool_call_started run.draft))
  | Tool_call_admitted _ ->
    refresh_activity t;
    (* Admission can rename the trail row to the tool the Keeper sees. *)
    Reading (show t run)
  | Agent_core_media_delta { media_type; media_ref; response; _ } ->
    Reading
      (when_owned run (Events.Observed_response response) (fun run ->
         keep_private t media_ref;
         Rich.generated t.payload ~media_type ~media_ref;
         run))
  | Agent_core_stream_protocol_error error ->
    Log.Keeper.warn "keeper_chat_discord: stream protocol diagnostic: %s"
      (Events.stream_protocol_error_summary error);
    Reading run
  | Link_block { url; title; description; image } ->
    Rich.embed t.payload (Rest.link_embed ~url ~title ~description ~image);
    Reading run
  | Attachment_emitted { role; attachment_id; caption; _ } ->
    keep_private t attachment_id;
    (match role with
     | Events.Attachment_user -> ()
     | Events.Attachment_tool | Events.Attachment_assistant ->
       Rich.attachment t.payload ~attachment_id ~caption);
    Reading run
  | Image_block { url; caption } ->
    Rich.image t.payload ~url ~caption;
    Reading run
  | Audio_block { token; message_text; _ } ->
    keep_private t token;
    Rich.audio t.payload ~token ~message_text;
    Reading run
  (* An approval prompt has no operator on a connector channel: nobody is
     sitting there to answer y/n, and posting the question would ask a room
     to decide something it cannot. Approval is offered on the operator's
     own surface, so this never arrives here -- it is spelled out rather
     than left to a catch-all so a future surface has to make the same
     decision deliberately. *)
  | Tool_approval_requested _
  | Tool_approval_settled _
  (* The reply is settled once, at Run_finished, from Reply_details, which names
     what the run delivers: a status block or a settled external effect adds
     nothing here. *)
  | Text_message_start _
  | Text_message_end
  | External_effect_completed _
  | Status_block _
  (* Only admission changes a channel trail's name. *)
  | Tool_call_args _
  | Tool_call_args_snapshot _
  | Tool_call_end _
  | Tool_result_ready _
  | Native_tool_progress _
  | Native_tool_end _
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
  | Tool_context_block _ -> Reading run
;;

let rec read t ~fresh_nonce events run =
  match Events.subscribe events with
  | Events.Closed -> closed t run
  | Events.Next event ->
    (* The bus retains operator diagnostics; channel readers receive the same
       fixed error projection as public journal/SSE consumers. Ordinary text
       has already passed the Keeper's captured-secret redactor upstream. *)
    let event = Events.public_content ~redact_text:Fun.id event in
    if not (reviewing t) then Trail.on_event t.trail event;
    (match on_event t ~fresh_nonce run event with
     | Reading run -> read t ~fresh_nonce events run
     | Settled -> Events.reader_gone events)
;;

(* Discord takes the typing indicator away by itself after about 10 seconds. *)
let activity_refresh_sec = 8.0

let run ?(authorize = fun () -> Ok ()) ?reply_to_message_id ~events ~post_message
    ~edit_message ~delete_message ~send_message ~send_embed ?destination ?prepare_files
    ?show_activity ?clock ?base_url ?release_reply ?now
    ?sleep
    (* NDT-OK: a nonce is an opaque Discord dedupe key; nothing branches on
       its value. Tests inject [fresh_nonce]. *)
    ?(fresh_nonce = Rest.fresh_nonce)
    ?(on_upload = fun _ -> ()) ?(on_visible_reply = fun ~answer:_ _ -> ())
    ?(on_send_result = fun _ -> ()) () =
  let calls =
    Calls.create ?now ?sleep ?clock ~authorize
      { Calls.post = post_message ~reply_to_message_id
      ; edit = edit_message
      ; delete = delete_message
      ; send = send_message ~reply_to_message_id
      ; send_embed = send_embed ~reply_to_message_id
      ; prepare_files = Option.map (fun prepare -> prepare ~reply_to_message_id) prepare_files
      }
  in
  let receipt = Receipt.create on_visible_reply in
  let new_payload () = Rich.create ?destination ?base_url () in
  let t =
    { calls
    ; receipt
    ; writer = { Message.calls; receipt }
    ; files = Files.create ~calls ~receipt ~on_upload
    ; reply_to_message_id
    ; review = release_reply
    ; show_activity = (if Option.is_some release_reply then None else show_activity)
    ; new_payload
    ; on_upload
    ; on_send_result
    ; payload = new_payload ()
    ; private_refs = []
    ; trail = Trail.for_channel ()
    ; activity_failure_logged = false
    }
  in
  let read () = read t ~fresh_nonce events (new_run (fresh_nonce ())) in
  match clock, t.show_activity with
  | Some clock, Some _ ->
    let rec keep_activity () =
      Eio.Time.sleep clock activity_refresh_sec;
      refresh_activity t;
      keep_activity ()
    in
    Eio.Fiber.first read keep_activity
  | None, _ | Some _, None -> read ()
;;
