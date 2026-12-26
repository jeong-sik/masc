(* See [keeper_chat_slack_answer.mli]. *)

open Keeper_chat_slack_stream
module Blocks = Keeper_chat_slack_blocks
module Laws = Connector_laws
module Live = Keeper_chat_slack_live
module Media = Keeper_chat_slack_media
module Post = Keeper_chat_slack_post
module Receipt = Keeper_chat_slack_receipt
module Text = Keeper_chat_slack_text

type t =
  { live : Live.t
  ; receipt : Receipt.t
  ; media : Media.t
  ; base_url : string option
  ; reviewing : bool
  ; send_plain : content:string -> (unit, Post.error) result
  ; send_blocks : content:string -> blocks:Yojson.Safe.t list -> (unit, Post.error) result
  }

(* Only explicit media events appear in a review. A URL inside
   the prose cannot opt the recipient into fetching an extra image. *)
let expand_images t = not t.reviewing
let allow_subteam t = not t.reviewing

let title_change message phase =
  if message.has_plan && message.plan_phase <> Some phase then [ plan_chunk phase ] else []
;;

(* [instead]: the same content without the stream, once Slack took none of it. *)
let ended ~instead = function
  | Ended_as_asked -> Ok ()
  | Refused -> instead ()
  | Withdrawn error | Failed error -> Error error
;;

(* ------------------------------------------------------------------ *)
(* Without an answer text *)

let blocks t blocks =
  Live.retire_text t.live;
  let phase = Live.last_plan_phase t.live in
  let instead () = t.send_blocks ~content:"" ~blocks in
  match Live.place t.live with
  | Live.On_message (transport, message) ->
    ended ~instead
      (Live.finish t.live transport message ~chunks:(title_change message phase) ~blocks)
  | Live.On_new_message transport ->
    (match Live.fresh_cards t.live with
     | [] -> instead ()
     | _ :: _ as cards ->
       (match transport.start_stream ~chunks:(plan_chunk phase :: task_chunks cards) with
        | Ok ts ->
          let message =
            Live.opened_last t.live ~ts ~cards ~plan_phase:(Some phase) ~wire:""
          in
          ended ~instead (Live.finish t.live transport message ~chunks:[] ~blocks)
        | Error error ->
          log_failed_call "chat.startStream" error;
          instead ()))
  | Live.May_be_shown _ | Live.Off_stream -> instead ()
;;

let notice t content =
  let wire = Text.notice_wire content in
  let chunk = Slack_chat_stream.Markdown_text wire in
  Live.fail_cards t.live;
  Live.retire_text t.live;
  let instead () = t.send_plain ~content in
  match Live.place t.live with
  | Live.On_message (transport, message) ->
    ended ~instead (Live.finish t.live transport message ~chunks:[ chunk ] ~blocks:[])
  | Live.On_new_message transport ->
    (match Live.fresh_cards t.live with
     | [] -> instead ()
     | _ :: _ as cards ->
       let chunks = (plan_chunk Plan_working :: task_chunks cards) @ [ chunk ] in
       (match
          Receipt.stream t.receipt ~chunks ~blocks:[] (fun () ->
            transport.start_stream ~chunks)
        with
        | Ok ts ->
          let message =
            Live.opened_last t.live ~ts ~cards ~plan_phase:(Some Plan_working) ~wire
          in
          (* startStream already contained the notice. The empty stop is
             cleanup only, even on a 429 or a lost acknowledgement. *)
          Receipt.confirm t.receipt None;
          ignore
            (Live.finish t.live transport message ~chunks:[] ~blocks:[] : stream_end);
          Ok ()
        | Error error ->
          log_failed_call "chat.startStream" error;
          (match stream_refusal error with
           | Stop_delivery failure | Maybe_applied failure -> Error failure
           | Ended_by_slack | Method_paused | Applied_nothing -> instead ())))
  | Live.May_be_shown _ | Live.Off_stream -> instead ()
;;

(* ------------------------------------------------------------------ *)
(* The first piece of an answer. It goes on the stream when there is one. *)

type head =
  { wire : string
  ; mentionable : string list
  ; blocks : Yojson.Safe.t list
  ; fallback : string  (* the figures among [blocks], as a notification reads them *)
  ; feedback : Yojson.Safe.t list
  ; remainder : Laws.head_remainder
  ; preview_is_answer : bool  (* the text on the stream is of the chosen response *)
  ; preview : Laws.preview_plan
  ; answer : Ids.Turn_ref.t option
  }

let draw_head t piece ~is_last ~event_blocks ~feedback ~answer ~selected =
  let stream = Live.stream t.live and shown_mentions = Live.mentions t.live in
  let preview_is_answer =
    match stream_response stream with
    | Some owner -> Option.exists (Keeper_chat_events.same_text_response owner) selected
    | None -> false
  in
  let mentionable =
    if preview_is_answer then shown_mentions else Live.current_mentions t.live
  in
  let feedback = if is_last then feedback else [] in
  let media =
    Blocks.media_blocks_of_text ?base_url:t.base_url ~expand_images:(expand_images t) piece
  in
  let block_budget =
    Blocks.slack_max_blocks
    - List.length media
    - List.length event_blocks
    - List.length feedback
    - 1
  in
  let drawn = Text.draw_reply ~block_budget ~open_fence:Keeper_chat_slack_chart.Keep piece in
  (* Moving a trailing table into a separate block leaves its paragraph
     separator behind. Match the preview so the separator cannot turn
     a refused block into a retry of already delivered answer text. *)
  let prose =
    if List.is_empty drawn.visuals then drawn.text else Text.without_trailing_space drawn.text
  in
  let render mentionable =
    Text.markdown_of_text ~allow_subteam:(allow_subteam t) ~mentionable prose
  in
  let wire = render mentionable in
  (* A surviving preview may have escaped different people. Its original
     roster is evidence for comparison only. A replacement uses its own. *)
  let same_wire shown =
    same_preview_wire ~target_wire:wire shown
    || ((not (List.equal String.equal mentionable shown_mentions))
        && same_preview_wire ~target_wire:(render shown_mentions) shown)
  in
  { wire
  ; mentionable
  ; blocks = media @ drawn.visuals @ event_blocks
  ; fallback = drawn.visual_fallback
  ; feedback
  ; remainder =
      (* A chart or table replaces part of the text. Acknowledging the
         prose cannot confirm those values, even on a one-page answer. *)
      Laws.after_prose
        (not (String.equal wire ""))
        (not (List.is_empty drawn.visuals))
        (not is_last)
  ; preview_is_answer
  ; preview =
      Laws.plan_preview preview_is_answer
        (preview_observation stream ~target_wire:wire ~same_wire)
  ; answer
  }
;;

let post_blocks t head =
  match head.blocks with
  | [] -> Ok ()
  | _ :: _ as blocks -> t.send_blocks ~content:head.fallback ~blocks
;;

let confirm t head =
  match head.remainder with
  | Laws.Head_complete -> Receipt.confirm t.receipt head.answer
  | Laws.Pending_blocks | Laws.Pending_pages -> ()
;;

(* The whole prose was on the message before the call that ended so. *)
let after_text t head outcome =
  let delivered block_result =
    if not (String.equal head.wire "") then Receipt.remember t.receipt Laws.Committed;
    match head.remainder with
    | Laws.Pending_blocks -> Head_sent block_result
    | Laws.Pending_pages | Laws.Head_complete ->
      Result.iter_error (Media.note_missing t.media) block_result;
      Head_sent (Ok ())
  in
  match outcome with
  | Ended_as_asked -> delivered (Ok ())
  | Refused -> delivered (post_blocks t head)
  | Failed error -> delivered (if List.is_empty head.blocks then Ok () else Error error)
  | Withdrawn error -> Head_sent (Error error)
;;

let on_new_message t (transport : stream_transport) head =
  let cards = Live.fresh_cards t.live in
  let plan_phase =
    if List.is_empty cards then None else Some (Live.last_plan_phase t.live)
  in
  match
    Option.to_list (Option.map plan_chunk plan_phase)
    @ task_chunks cards
    @ text_chunks head.wire
  with
  | [] -> Head_not_sent No_stream
  | _ :: _ as chunks ->
    (match
       Receipt.stream t.receipt ~chunks ~blocks:[]
         ~acknowledge:(fun () -> Receipt.await t.receipt Laws.Committed)
         (fun () -> transport.start_stream ~chunks)
     with
     | Ok ts ->
       confirm t head;
       let message = Live.opened_last t.live ~ts ~cards ~plan_phase ~wire:head.wire in
       after_text t head
         (Live.finish t.live transport message ~chunks:[]
            ~blocks:(head.blocks @ head.feedback))
     | Error error ->
       (match stream_refusal error with
        | Ended_by_slack | Method_paused | Applied_nothing ->
          log_failed_call "chat.startStream" error;
          Head_not_sent No_stream
        | Stop_delivery error | Maybe_applied error -> Head_sent (Error error)))
;;

let unless_shown t head ~error send =
  if head.preview.may_repeat
  then (
    Receipt.remember t.receipt Laws.Uncertain;
    Head_unconfirmed error)
  else send ()
;;

(* [shown] is on the message, and the call that carried the rest ended so. *)
let after_rest t (transport : stream_transport) message ~shown outcome =
  let shown_stays () =
    if not (String.equal shown "") then Receipt.remember t.receipt Laws.Committed
  in
  match outcome with
  | Ended_as_asked -> Head_sent (Ok ())
  | Refused ->
    (match transport.delete_stream ~ts:message.ts with
     | Ok () -> Receipt.retract_preview t.receipt
     | Error error ->
       shown_stays ();
       log_failed_delete ~what:"partial stream" message.ts error);
    Head_not_sent After_refusal
  | Withdrawn error -> Head_sent (Error error)
  | Failed error ->
    shown_stays ();
    Head_sent (Error error)
;;

let on_message t transport message head =
  let finish text =
    Live.finish t.live transport message
      ~chunks:(title_change message (Live.last_plan_phase t.live) @ text_chunks text)
      ~blocks:(head.blocks @ head.feedback)
  in
  match message.text_state with
  | No_text ->
    (match finish head.wire with
     | Ended_as_asked -> Head_sent (Ok ())
     | Refused -> Head_not_sent After_refusal
     | Withdrawn error | Failed error -> Head_sent (Error error))
  | Streaming_text { wire = shown; _ }
    when head.preview_is_answer && String.starts_with ~prefix:shown head.wire ->
    let already = String.length shown in
    if
      same_preview_wire ~target_wire:head.wire shown
      || String.length head.wire = already
    then (
      confirm t head;
      after_text t head (finish ""))
    else (
      let rest = String.sub head.wire already (String.length head.wire - already) in
      after_rest t transport message ~shown (finish rest))
  | Text_uncertain _ | Streaming_text _ ->
    Receipt.await t.receipt head.preview.on_removal;
    Live.replace t.live;
    (match Live.stream t.live with
     | Unconfirmed_preview { error; _ } ->
       Receipt.remember t.receipt head.preview.on_upload;
       unless_shown t head ~error (fun () -> on_new_message t transport head)
     | Not_started | Open _ | Stopped_by_user _ | Finished | Unavailable ->
       on_new_message t transport head)
;;

let send_head t head =
  match Live.place t.live with
  | Live.On_message (transport, message) -> on_message t transport message head
  | Live.On_new_message transport -> on_new_message t transport head
  | Live.May_be_shown error ->
    unless_shown t head ~error (fun () ->
      Receipt.remember t.receipt head.preview.on_upload;
      Head_not_sent No_stream)
  | Live.Off_stream -> Head_not_sent No_stream
;;

(* ------------------------------------------------------------------ *)
(* The whole answer *)

let post_piece t ~mentionable ~event_blocks piece =
  let content = Text.accessible_reply piece in
  let blocks =
    Blocks.final_message_blocks ~base_url:t.base_url ~expand_images:(expand_images t)
      ~allow_subteam:(allow_subteam t) ~mentionable ~content:piece ~event_blocks
  in
  match t.send_blocks ~content ~blocks with
  | Error error
    when t.reviewing
         && List.is_empty event_blocks
         && (not (String.equal content ""))
         && Slack_rest_client.refused_blocks error ->
    (* The text contains every cell and point. An event block has no
       equivalent here. [send_plain] checks the live grant again. *)
    t.send_plain ~content
  | (Ok () | Error _) as result -> result
;;

let reply t text ~event_blocks ~feedback ~answer ~selected ~send_files =
  match
    Keeper_chat_slack_pieces.reply_pieces ~expand_images:(expand_images t)
      ~reserved:(List.length event_blocks + List.length feedback)
      text
  with
  | [] ->
    send_files Laws.No_evidence;
    blocks t event_blocks
  | piece :: rest ->
    let is_last = List.is_empty rest in
    let head = draw_head t piece ~is_last ~event_blocks ~feedback ~answer ~selected in
    send_files head.preview.on_upload;
    let sent = send_head t head in
    (* A refused stream call may have been refused for the feedback buttons,
       so what follows goes without them. *)
    let feedback =
      match sent with
      | Head_sent _ | Head_not_sent No_stream -> feedback
      | Head_unconfirmed _ | Head_not_sent After_refusal -> []
    in
    let post = post_piece t ~mentionable:head.mentionable in
    let rec post_rest result pieces =
      match result, pieces with
      | Error _, _ | Ok (), [] -> result
      | Ok (), [ last ] -> post ~event_blocks:feedback last
      | Ok (), piece :: more -> post_rest (post ~event_blocks:[] piece) more
    in
    (match sent with
     | Head_sent result -> post_rest result rest
     | Head_unconfirmed error ->
       (* Carry only the missing writes through the usual stop-on-error
          path. Their success cannot confirm the first piece. *)
       Result.iter_error (Media.note_missing t.media) (post_rest (post_blocks t head) rest);
       Error error
     | Head_not_sent (No_stream | After_refusal) ->
       let under_it = if is_last then feedback else [] in
       post_rest (post ~event_blocks:(event_blocks @ under_it) piece) rest)
;;
