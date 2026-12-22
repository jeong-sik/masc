(** Keeper_chat_discord — Discord delivery adapter for keeper chat events.

    While a run is live, one draft message shows the open provider response
    and the tool trail ({!Keeper_chat_reply_draft}). Edits are paced at
    [min_edit_interval_s] (rate limit: 5 edits / 5 s per channel). At
    [Run_finished] the draft becomes the turn's answer from Reply_details, or
    is deleted when the turn left no answer here. Tool activity stays on
    Discord's native typing surface and never creates standalone messages. *)

(* Minimum seconds between PATCH edits. Discord allows 5 edits per 5 s, and
   every live edit waits for this interval, so live edits alone stay within
   that budget. The terminal edit or delete also waits out a 429 once
   ({!Discord_rest_client.with_rate_limit_wait}). *)
let min_edit_interval_s = 1.0

type error = Discord_rest_client.error

let pp_error = Discord_rest_client.pp_error

(* ── Text chunking helpers ────────────────────────────────────────── *)

let send_message ?clock ~token ~channel_id ?reply_to_message_id ~content () =
  let content = Observability_redact.redact_text content in
  let limit = Discord_rest_client.message_content_limit in
  let rec send rest =
    if String.equal rest "" then Ok ()
    else
      let chunk, remaining =
        Discord_rest_client.split_at_codepoint rest ~limit
      in
      match Discord_rest_client.with_rate_limit_wait ?clock (fun () ->
        Discord_rest_client.send_message ?clock ~token ~channel_id
          ?reply_to_message_id ~content:chunk ()) with
      | Ok _ -> send remaining
      | Error err ->
          Log.Keeper.warn "keeper_chat_discord: send_message failed: %s"
            (Format.asprintf "%a" Discord_rest_client.pp_error err);
          Error err
  in
  send content

(* Truncate to Discord message limit for PATCH edits, with redaction.
   Cuts on a codepoint boundary so the PATCH body stays valid UTF-8. *)
let truncate content =
  Discord_rest_client.truncate_to_limit (Observability_redact.redact_text content)

let redacted_http_url_opt url =
  Keeper_chat_blocks.redacted_http_url_opt
    ~on_drop:(fun reason ->
      Log.Keeper.warn
        "keeper_chat_discord: dropped non-http(s) chat block URL reason=%s"
        (Keeper_chat_blocks.dropped_http_url_reason_to_string reason))
    url

let is_ascii_space = function
  | ' ' | '\n' | '\r' | '\t' -> true
  | _ -> false

let stable_stream_prefix content =
  let len = String.length content in
  let rec find i =
    if i < 0 then 0
    else if is_ascii_space content.[i] then i + 1
    else find (i - 1)
  in
  let stable_len = find (len - 1) in
  if stable_len = 0 then ""
  else String.sub content 0 stable_len

let streaming_patch_content content =
  content |> stable_stream_prefix |> truncate

(* The tool trail block rides whole on the reply, and the text gives way to
   it: a live draft cuts its text short, and a final reply splits only its
   text. A split that ran through the trail's fence started the next message
   with half a row and an unopened fence (#57193). Every cut lands on a
   codepoint boundary, so each body is valid UTF-8 for Discord. *)

let content_limit = Discord_rest_client.message_content_limit

let prefix_within text ~limit =
  if limit <= 0 then ""
  else fst (Discord_rest_client.split_at_codepoint text ~limit)

let live_content ~preview ~trail =
  let text = Observability_redact.redact_text (stable_stream_prefix preview) in
  match trail with
  | None -> prefix_within text ~limit:content_limit
  | Some block ->
      let block = Observability_redact.redact_text block in
      let room = content_limit - String_util.utf8_length block - 1 in
      (match prefix_within text ~limit:room with
       | "" -> block
       | text -> text ^ "\n" ^ block)

let final_messages ~text ~trail =
  let rec chunks acc rest =
    if String.equal rest "" then List.rev acc
    else
      let head, tail =
        Discord_rest_client.split_at_codepoint rest ~limit:content_limit
      in
      chunks (head :: acc) tail
  in
  let text_chunks = chunks [] (Observability_redact.redact_text text) in
  match trail with
  | None -> text_chunks
  | Some block ->
      let block = Observability_redact.redact_text block in
      (match List.rev text_chunks with
       | [] -> [ block ]
       | last :: earlier ->
           let joined = last ^ "\n" ^ block in
           if String_util.utf8_length joined <= content_limit
           then List.rev (joined :: earlier)
           else List.rev (block :: last :: earlier))

let edit_message ?clock ~token ~channel_id ~message_id ~content () =
  match Discord_rest_client.edit_message
          ?clock ~token ~channel_id ~message_id ~content ()
  with
  | Ok () -> Ok ()
  | Error err ->
      let err_str = Format.asprintf "%a" Discord_rest_client.pp_error err in
      Log.Keeper.warn
        "keeper_chat_discord: edit_message failed (msg=%s): %s"
        message_id err_str;
      Error err

(* Truncate a string to [max_len], appending "…" when truncated.
   Separate from [truncate] above which truncates to Discord message
   limit with redaction. The kept prefix is at most [max_len - 1] bytes and
   ends between UTF-8 characters: Discord answers 400 to a body that is not
   valid UTF-8 ([Discord_rest_client.split_at_codepoint]), so a byte cut
   inside a Hangul syllable lost the whole code or mermaid embed. *)
let truncate_to ~max_len s =
  if String.length s <= max_len then s
  else String_util.utf8_prefix ~max_bytes:(max_len - 1) s ^ "…"

(* ── Rich block delivery helpers ─────────────────────────────────── *)

(* Fold after resolving, not inside one branch. The configured value is a base
   URL the same way the argument is, and it arrives unfolded:
   transport.http_base_url is taken verbatim. Folding only the argument made
   the two branches answer
   differently for one server, and made this file disagree with its Slack
   sibling (#30476). *)
let public_voice_audio_url ?base_url token =
  let base =
    match base_url with
    | Some b -> b
    | None -> Env_config_core.masc_http_base_url ()
  in
  Host_address.normalize_loopback_base_url base
  ^ Voice_bridge_core.voice_audio_path token

let audio_block_content ~base_url ~audio_token ~message_text ~duration_sec =
  let url = public_voice_audio_url ?base_url audio_token in
  let duration_prefix =
    match duration_sec with
    | None -> ""
    | Some d -> Printf.sprintf "%.1fs " d
  in
  Printf.sprintf "🔊 %s%s\n%s" duration_prefix message_text url

let truncate_embed_desc s =
  let max_len = 3900 in
  truncate_to ~max_len s

let code_to_embed ~source ~caption =
  let source =
    Observability_redact.redact_text source |> truncate_to ~max_len:3800
  in
  let language = Option.value caption ~default:"code" in
  let title =
    Printf.sprintf "Code (%s)" (Observability_redact.redact_text language)
    |> truncate_to ~max_len:200
  in
  let body = Printf.sprintf "```%s\n%s\n```" language source in
  { Discord_rest_client.title = title
    ; description = Some (truncate_embed_desc body)
    ; url = None
    ; color = Discord_rest_client.color_green
    ; image = None
    ; fields = []
    }

let mermaid_to_embed ~source =
  let source = Observability_redact.redact_text source |> truncate_to ~max_len:3800 in
  let body = Printf.sprintf "```mermaid\n%s\n```" source in
  { Discord_rest_client.title = "Mermaid Diagram"
    ; description = Some (truncate_embed_desc body)
    ; url = None
    ; color = Discord_rest_client.color_blue
    ; image = None
    ; fields = []
    }

let rich_embed_of_chat_block = function
  | Keeper_chat_blocks.Image { src; cap; mime_type = _ } ->
      let caption = Option.map Observability_redact.redact_text cap in
      Option.map
        (fun url -> Discord_rest_client.image_embed ~url ~caption)
        (redacted_http_url_opt src)
  | Keeper_chat_blocks.Link { url; title; meta = _ } ->
      let title = Observability_redact.redact_text title in
      Option.map
        (fun url ->
          Discord_rest_client.link_embed ~url ~title ~description:None
            ~image:None)
        (redacted_http_url_opt url)
  | Keeper_chat_blocks.Code { cap; html = _; source = Some source } ->
      Some (code_to_embed ~source ~caption:cap)
  | Keeper_chat_blocks.Code { cap; html; source = None } ->
      Some (code_to_embed ~source:html ~caption:cap)
  | Keeper_chat_blocks.Mermaid { source; caption = _ } ->
      Some (mermaid_to_embed ~source)
  | Keeper_chat_blocks.Text _
  | Keeper_chat_blocks.Heading _
  | Keeper_chat_blocks.Unordered_list _
  | Keeper_chat_blocks.Callout _
  | Keeper_chat_blocks.Table _
  | Keeper_chat_blocks.Chart _
  | Keeper_chat_blocks.Svg _
  | Keeper_chat_blocks.Voice _
  | Keeper_chat_blocks.Attach _
  | Keeper_chat_blocks.Fusion _
  | Keeper_chat_blocks.Status _
  | Keeper_chat_blocks.Trace _
  | Keeper_chat_blocks.Thinking _ -> None

let rich_embeds_of_text text =
  text
  |> Keeper_chat_blocks.parse_text_to_blocks
  |> List.filter_map rich_embed_of_chat_block

(* ── Adapter loop ────────────────────────────────────────────────── *)

(* What one reply knows about its Discord message. The streaming POST, its
   retry, and the final POST after an unanswered one carry the reply's nonce
   with enforce_nonce. Discord checks a nonce only "in the past few minutes":
   a repeat inside that window gets back the message an earlier request
   created, and a repeat after it creates a second message. A long tool call
   between a failed POST and the next request can outlast the window. *)
type create_retry =
  | Retry_available
  | Retry_spent

type reply_message =
  | Not_requested
    (* No create-message request has been sent for this reply. *)
  | Unanswered of create_retry
    (* A create-message request failed without an id. It may still have
       landed, holding the text that request carried. *)
  | Created of string
    (* Discord answered with this message id. *)

let combine_delivery_results primary overflow =
  match primary with
  | Error _ -> primary
  | Ok () -> overflow

module Review = Keeper_chat_discord_review

let adapter_loop_with_transport ?reply_to_message_id ~events ~post_message
    ~edit_message ~delete_message ~send_message ~send_embed
    ?show_activity ?clock ?base_url ?release_reply
    (* NDT-OK: wall time only paces external Discord edits; tests inject
       [now]. *)
    ?(now = Unix.gettimeofday)
    ?sleep
    (* NDT-OK: a nonce is an opaque Discord dedupe key; nothing branches on
       its value. Tests inject [fresh_nonce]. *)
    ?(fresh_nonce = Discord_rest_client.fresh_nonce)
    ?(on_visible_reply = fun ~answer:_ _ -> ()) ?(on_send_result = fun _ -> ()) () =
  let post_reply = post_message ~reply_to_message_id in
  let send_reply = send_message ~reply_to_message_id in
  (* Waiting out the edit interval needs a clock. Without one (and without an
     injected [sleep]) an edit that must happen goes out at once. *)
  let sleep =
    match sleep, clock with
    | Some sleep, _ -> sleep
    | None, Some clock -> Eio.Time.sleep clock
    | None, None -> fun _ -> ()
  in
  (* A terminal write is the last one this reply gets, so it waits out one
     429 instead of leaving a live preview in the channel. *)
  let finally_write request = Discord_rest_client.with_rate_limit_wait ?clock request in
  let sent_rich = ref false in
  let rich_delivery = ref (Ok ()) in
  let note_rich_delivery outcome =
    sent_rich := true;
    rich_delivery := combine_delivery_results !rich_delivery outcome;
    match outcome with
    | Ok () -> ()
    | Error error ->
      Log.Keeper.warn "keeper_chat_discord: rich delivery failed: %s"
        (Format.asprintf "%a" Discord_rest_client.pp_error error)
  in
  (* A live delivery can post rich events immediately. A reviewed one
     holds the same values until this attempt has a terminal outcome. *)
  let pending = ref [] in
  let private_refs = ref [] in
  let include_media = ref false in
  let reset_pending () =
    pending := [];
    private_refs := [];
    include_media := false
  in
  let reviewing = Option.is_some release_reply in
  let protect token = if reviewing then private_refs := token :: !private_refs in
  let emit describe send =
    if reviewing then pending := (describe (), send) :: !pending
    else note_rich_delivery (send ())
  in
  let send_rich_embed embed =
    emit (fun () -> Review.embed embed) (fun () -> send_embed ~reply_to_message_id embed)
  in
  (* The notice has no answer turn. Its delivery cannot turn the failed
     review or run into a successful operation. *)
  let withhold reason =
    let notice = send_reply ~content:Keeper_chat_run_signal.answer_not_sent_notice in
    on_send_result (combine_delivery_results notice (Error reason));
    on_visible_reply ~answer:None notice
  in
  let reviewed_reply review draft =
    let answer = Keeper_chat_reply_draft.answer_turn draft in
    let text = match Keeper_chat_reply_draft.final draft, answer with
      | Some (Keeper_chat_blocks.Connector_text text), Some _ -> if !include_media then text else ""
      | Some (Connector_status _ | Connector_no_visible_reply), _
      | Some (Connector_text _), None | None, _ -> ""
    in
    List.iter send_rich_embed (rich_embeds_of_text text);
    let parts = if !include_media then List.rev !pending else [] in
    match Review.release review ~text ~parts:(List.map fst parts) ~private_refs:!private_refs with
    | Error error -> withhold error
    | Ok () ->
      let messages = final_messages ~text ~trail:None in
      let delivered = List.fold_left (fun result content ->
        Result.bind result (fun () -> send_reply ~content)) (Ok ()) messages in
      let result = List.fold_left (fun result (_, send) -> Result.bind result send) delivered parts in
      on_send_result result;
      if text <> "" || parts <> [] then
        on_visible_reply ~answer:(if Result.is_ok result then answer else None) result
  in
  let tool_trail = ref (Keeper_chat_tool_trail.create ()) in
  let activity_error_logged = ref false in
  let show_activity = if reviewing then None else show_activity in
  let refresh_activity () =
    match show_activity with
    | None -> ()
    | Some show ->
        (match show () with
         | Ok () -> ()
         | Error err when not !activity_error_logged ->
             activity_error_logged := true;
             Log.Keeper.warn
               "keeper_chat_discord: native activity refresh failed: %s"
               (Format.asprintf "%a" Discord_rest_client.pp_error err)
         | Error _ -> ())
  in
  (* [held_narration]: what Discord holds for the draft includes preview
     text, so a tool call start has narration to take out. *)
  let rec loop ~draft ~message ~nonce ~last_edit_time ~last_edited_text
      ~held_narration ~ownership =
    let continue ?(draft = draft) ?(message = message)
        ?(last_edit_time = last_edit_time)
        ?(last_edited_text = last_edited_text)
        ?(held_narration = held_narration)
        ?(ownership = ownership) () =
      loop ~draft ~message ~nonce ~last_edit_time ~last_edited_text
        ~held_narration ~ownership
    in
    (* Bring the Discord draft in line with [draft]'s preview and the trail.
       The draft message is created only once the preview holds text a reader
       can see, so a turn that only calls tools posts nothing (#54933). Edits
       are paced by [min_edit_interval_s]. A paced edit inside the interval is
       skipped; one made with [~wait_for_turn:true] waits out the rest of the
       interval instead. That is the edit taking narration out when its tool
       call starts, which a skip could leave up for a whole tool run. *)
    let show ?(wait_for_turn = false) ~ownership ~draft () =
      if reviewing then continue ~ownership ~draft ()
      else
      let preview_text = stable_stream_prefix (Keeper_chat_reply_draft.preview draft) in
      let content =
        live_content ~preview:(Keeper_chat_reply_draft.preview draft)
          ~trail:(Keeper_chat_tool_trail.fenced !tool_trail)
      in
      let post_failed err ~next =
        (* A failed POST may still have landed server-side (network error
           after send, or a 2xx whose body we could not read an id from).
           The retry and the final delivery ask again with this reply's
           nonce, which Discord answers with the landed message while its
           window lasts. One retry keeps a failing channel from receiving a
           POST per token; live edits then wait for Run_finished. *)
        Log.Keeper.warn
          "keeper_chat_discord: streaming POST failed: %s"
          (Format.asprintf "%a" Discord_rest_client.pp_error err);
        continue ~ownership ~draft ~message:(Unanswered next) ()
      in
      match message with
      | (Not_requested | Unanswered (Retry_available | Retry_spent))
        when String.length preview_text = 0 ->
          continue ~ownership ~draft ()
      | Not_requested ->
          (match post_reply ~nonce ~content with
           | Ok created_id ->
               continue ~ownership ~draft ~message:(Created created_id)
                 ~last_edit_time:(now ()) ~last_edited_text:content
                 ~held_narration:true ()
           | Error err -> post_failed err ~next:Retry_available)
      | Unanswered Retry_available ->
          (match post_reply ~nonce ~content with
           | Ok created_id ->
               (* Discord may answer with the message the unanswered
                  attempt created, holding that attempt's shorter text.
                  The PATCH writes this request's text over it, so
                  [last_edited_text] names what Discord holds. While the
                  PATCH fails, nothing is known to be there. *)
               (match edit_message ~message_id:created_id ~content with
                | Ok () ->
                    continue ~ownership ~draft ~message:(Created created_id)
                      ~last_edit_time:(now ()) ~last_edited_text:content
                      ~held_narration:true ()
                | Error err ->
                    Log.Keeper.warn
                      "keeper_chat_discord: retried POST PATCH failed \
                       (msg=%s): %s"
                      created_id
                      (Format.asprintf "%a" Discord_rest_client.pp_error err);
                    (* The landed attempt carried preview text too. *)
                    continue ~ownership ~draft ~message:(Created created_id)
                      ~last_edit_time:(now ()) ~held_narration:true ())
           | Error err -> post_failed err ~next:Retry_spent)
      | Unanswered Retry_spent -> continue ~ownership ~draft ()
      | Created mid ->
          let elapsed = now () -. last_edit_time in
          if String.length content = 0 || String.equal content last_edited_text
          then continue ~ownership ~draft ()
          else if (not wait_for_turn) && elapsed < min_edit_interval_s
          then continue ~ownership ~draft ()
          else (
            if elapsed < min_edit_interval_s
            then sleep (min_edit_interval_s -. elapsed);
            match edit_message ~message_id:mid ~content with
             | Ok () ->
                 continue ~ownership ~draft ~last_edit_time:(now ())
                   ~last_edited_text:content
                   ~held_narration:(String.length preview_text > 0) ()
             | Error err ->
                 Log.Keeper.warn
                   "keeper_chat_discord: streaming PATCH failed (msg=%s): %s"
                   mid
                   (Format.asprintf "%a" Discord_rest_client.pp_error err);
                 (* A failed edit consumed the rate budget just like a
                    successful one; leaving last_edit_time stale let every
                    incoming token retry immediately, deepening a 429
                    window. Retry-After is unavailable here (the HTTP
                    client discards response headers), so re-arming the
                    plain interval is the honest bound. *)
                 continue ~ownership ~draft ~last_edit_time:(now ()) ())
    in
    match Keeper_chat_events.subscribe events with
    | Keeper_chat_events.Closed ->
        (* The turn closed the bus before any terminal event: there is no
           reply to deliver, so a draft holding its preview goes away, and the
           turn layer is waiting on this result. The settlement names the
           missing terminal whatever the cleanup returns; a failed cleanup is
           logged. *)
        (match message with
         | Created mid ->
             (match finally_write (fun () -> delete_message ~message_id:mid) with
              | Ok () -> ()
              | Error err ->
                  Log.Keeper.warn
                    "keeper_chat_discord: draft cleanup after a closed bus \
                     failed (msg=%s): %s"
                    mid
                    (Format.asprintf "%a" Discord_rest_client.pp_error err))
         | Not_requested | Unanswered (Retry_available | Retry_spent) -> ());
        on_send_result
          (Error
             (Discord_rest_client.Other
                { request_id = "keeper_chat_discord.bus_closed"
                ; reason = "Keeper turn closed its event bus without a terminal event"
                ; body_bytes = 0
                }))
    | Keeper_chat_events.Next event ->
    (* The bus retains operator diagnostics; channel readers receive the same
       fixed error projection as public journal/SSE consumers. Ordinary text
       has already passed the Keeper's captured-secret redactor upstream. *)
    let event = Keeper_chat_events.public_content ~redact_text:Fun.id event in
    (* A reviewed answer includes no tool trail, even after its release. *)
    if not reviewing then Keeper_chat_tool_trail.on_event !tool_trail event;
    match event with
    | Text_delta {text; response} ->
        (match Keeper_chat_response_ownership.admit ownership response with
         | Keeper_chat_response_ownership.Stale -> continue ~ownership ()
         | Admitted ownership | Server_written ownership ->
             show ~ownership
               ~draft:(Keeper_chat_reply_draft.append_text draft ~response text)
               ())
    | Text_message_end ->
        (* The reply is settled once, at Run_finished, from Reply_details. *)
        continue ()
    | Run_finished _ when reviewing ->
        Option.iter (fun review -> reviewed_reply review draft) release_reply;
        Keeper_chat_events.reader_gone events
    | Run_finished { run_id = _ } ->
        let trail = Keeper_chat_tool_trail.fenced !tool_trail in
        let delivered_messages text = final_messages ~text ~trail in
        let deliver messages =
          let rec send_rest = function
            | [] -> Ok ()
            | content :: rest ->
                Result.bind (send_reply ~content) (fun () -> send_rest rest)
          in
          match message, messages with
          | _, [] -> Ok ()
          | Not_requested, all ->
              (* No request of this reply was sent, so Discord holds nothing
                 a nonce could return in place of this message. *)
              send_rest all
          | Unanswered (Retry_available | Retry_spent), head :: rest ->
              (* An earlier POST of this reply may have landed. Asking again
                 with the reply's nonce returns that message while Discord's
                 window lasts, and the PATCH writes the complete text over the
                 partial text it may hold. Past the window Discord creates a
                 second message. *)
              let head_result =
                match post_reply ~nonce ~content:head with
                | Ok mid ->
                    finally_write (fun () -> edit_message ~message_id:mid ~content:head)
                | Error err ->
                    Log.Keeper.warn
                      "keeper_chat_discord: final POST failed: %s"
                      (Format.asprintf "%a" Discord_rest_client.pp_error err);
                    Error err
              in
              Result.bind head_result (fun () -> send_rest rest)
          | Created mid, head :: rest ->
              (* Bound first: OCaml evaluates arguments right to left, and
                 the rest must not reach the channel before its head. *)
              let head_result =
                finally_write (fun () -> edit_message ~message_id:mid ~content:head)
              in
              Result.bind head_result (fun () -> send_rest rest)
        in
        let text_result, reply_text, visible =
          match Keeper_chat_reply_draft.final draft with
          | Some (Keeper_chat_blocks.Connector_text text) ->
              deliver (delivered_messages text), Some text, true
          | Some (Keeper_chat_blocks.Connector_status { kind }) ->
              deliver
                (delivered_messages
                   (Keeper_chat_blocks.status_kind_connector_text kind)),
              None, true
          | Some Keeper_chat_blocks.Connector_no_visible_reply | None ->
              (* The turn left no answer in this channel: an external effect
                 delivered it elsewhere, the Keeper chose silence, or the run
                 ended without one. A draft holding narration goes away. A
                 POST that failed without an id may still have landed; it is
                 left as it is rather than asked for again, since a nonce
                 past Discord's window would create a message only to delete
                 it. *)
              let cleanup =
                match message with
                | Created mid -> finally_write (fun () -> delete_message ~message_id:mid)
                | Not_requested | Unanswered (Retry_available | Retry_spent) ->
                    Ok ()
              in
              cleanup, None, false
        in
        let final_result =
          if Option.is_some reply_to_message_id
          then combine_delivery_results text_result !rich_delivery
          else text_result
        in
        on_send_result final_result;
        (* Only text the channel received in full names the answer; a failed
           or partial send reports its result without it. *)
        let answer =
          match text_result with
          | Ok () -> Keeper_chat_reply_draft.answer_turn draft
          | Error _ -> None
        in
        if visible then on_visible_reply ~answer final_result
        else if !sent_rich then on_visible_reply ~answer:None !rich_delivery;
        (match reply_text with
         | Some text when Result.is_ok final_result ->
             List.iter send_rich_embed (rich_embeds_of_text text)
         | Some _ | None -> ());
        Keeper_chat_events.reader_gone events
    | External_effect_completed _ ->
        (* Reply_details names what the run delivers. A settled effect left
           nothing for this channel; a checkpoint that also posted still
           leaves its status here. *)
        continue ()
    | Event_error _ when reviewing ->
        withhold (Discord_rest_client.Other
          { request_id = "keeper_chat_discord.not_released"
          ; reason = "Discord run failed before review"; body_bytes = 0 });
        Keeper_chat_events.reader_gone events
    | Event_error { message = error_message } ->
        let content = Keeper_chat_run_signal.failure_notice error_message in
        let result =
          match message with
          | Created mid ->
              (* The draft becomes the error notice, so narration does not
                 stay above it. *)
              finally_write (fun () ->
                edit_message ~message_id:mid ~content:(truncate content))
          | Not_requested | Unanswered (Retry_available | Retry_spent) ->
              send_reply ~content
        in
        on_send_result result;
        on_visible_reply ~answer:None result;
        Keeper_chat_events.reader_gone events
    | Run_started { run_id = _; thread_id = _ } ->
        reset_pending ();
        rich_delivery := Ok ();
        sent_rich := false;
        refresh_activity ();
        (* A new run's work is its own; the previous run's trail was delivered
           with the previous run's reply. *)
        tool_trail := Keeper_chat_tool_trail.create ();
        loop ~draft:Keeper_chat_reply_draft.empty ~message:Not_requested
          ~nonce:(fresh_nonce ()) ~last_edit_time:0.0 ~last_edited_text:""
          ~held_narration:false
          ~ownership:(Keeper_chat_response_ownership.create ())
    | Agent_core_runtime_attempt_started _ ->
        reset_pending ();
        (* The interrupted attempt's text leaves the screen now, by the same
           rule as a tool call start, rather than when the next attempt
           first writes or calls a tool. *)
        let ownership = Keeper_chat_response_ownership.retire_attempt ownership in
        show ~wait_for_turn:held_narration ~ownership
          ~draft:(Keeper_chat_reply_draft.attempt_restarted draft) ()
    | Reply_details details ->
        include_media := (match details.turn_outcome with
          | Keeper_turn_outcome.Terminal_effect_settled | Input_restart -> false
          | Visible_reply | No_visible_reply | Continuation_checkpoint | Awaiting_gate_approval -> true);
        continue ~draft:(Keeper_chat_reply_draft.settle draft details) ()
    | Provider_retry_observed _ -> continue ()
    | Text_message_start _ -> continue ()
    | Batch_bound _
    | Continuation_checkpoint _
    | Agent_core_stream_connected
    | Agent_core_stream_message_start _
    | Agent_core_stream_message_delta _
    | Agent_core_stream_message_stop _
    | Agent_core_stream_ping
    | Agent_core_content_block_start _
    | Model_content_activity _
    | Agent_core_content_block_stop _
    | (Agent_core_thinking_delta _ | Agent_core_thinking_snapshot _)
    | Agent_core_thinking_signature_delta _ -> continue ()
    | Agent_core_media_delta { media_type; media_ref; response; _ } ->
        let admitted =
          if reviewing then Keeper_chat_response_ownership.admit ownership (Observed_response response)
          else Keeper_chat_response_ownership.Admitted ownership
        in
        (match admitted with
         | Stale -> continue ()
         | Admitted ownership | Server_written ownership ->
        protect media_ref;
        (match
           Option.map Attachment_store.media_kind_of_mime
             (Attachment_store.mime_of_string media_type)
         with
         | Some Attachment_store.Image ->
           let url =
             if String.starts_with ~prefix:"/" media_ref
             then
               match base_url with
               | Some base when String.trim base <> "" ->
                 String.trim base ^ media_ref
               | Some _ | None -> media_ref
             else media_ref
           in
           send_rich_embed (Discord_rest_client.image_embed ~url ~caption:None)
         | Some (Attachment_store.Audio | Attachment_store.Video | Attachment_store.Document)
         | None -> ());
        continue ~ownership ())
    | Agent_core_stream_protocol_error error ->
        Log.Keeper.warn
          "keeper_chat_discord: stream protocol diagnostic: %s"
          (Keeper_chat_events.stream_protocol_error_summary error);
        continue ()
    | Tool_call_start _ | Native_tool_start _ ->
        refresh_activity ();
        (* The open response turned into a tool call: its text was narration
           and leaves the draft now, not after the tool has run. When Discord
           holds narration, that edit waits out the interval instead of being
           skipped; otherwise the call is paced like any other edit. A native
           tool adds no trail row, and Discord refuses an empty body, so after
           a native tool start with no trail the narration stays until the
           next response or Run_finished replaces it. *)
        show ~wait_for_turn:held_narration ~ownership
          ~draft:(Keeper_chat_reply_draft.tool_call_started draft) ()
    | Tool_call_admitted _ ->
        refresh_activity ();
        (* Admission can rename the trail row to the tool the Keeper sees. *)
        show ~ownership ~draft ()
    | Tool_call_args _
    | Tool_call_args_snapshot _
    | Tool_call_end _ ->
        (* The trail row gains its subject as arguments stream in. *)
        show ~ownership ~draft ()
    | Native_tool_progress _
    | Native_tool_end _
    (* An approval prompt has no operator on a connector channel: nobody is
       sitting there to answer y/n, and posting the question would ask a room
       to decide something it cannot. Approval is offered on the operator's
       own surface, so this never arrives here -- it is spelled out rather
       than left to a catch-all so a future surface has to make the same
       decision deliberately. *)
    | Tool_approval_requested _
    | Tool_approval_settled _
    | Tool_result_ready _
    | Tool_transcript_committed _
    | Tool_context_block _ -> continue ()
    | Link_block { url; title; description; image } ->
        send_rich_embed (Discord_rest_client.link_embed ~url ~title ~description ~image);
        continue ()
    | Attachment_emitted { attachment_id; _ } ->
        protect attachment_id;
        continue ()
    | Image_block { url; caption } ->
        send_rich_embed (Discord_rest_client.image_embed ~url ~caption);
        continue ()
    | Status_block { kind = _ } ->
        (* The server sends a status block only after Reply_details with the
           same outcome, and {!Keeper_chat_blocks.connector_projection} already
           turned that outcome into the status this run delivers. *)
        continue ()
    | Audio_block { token = audio_token; mime = _; message_text; duration_sec } ->
        protect audio_token;
        emit (fun () -> Review.audio ~message_text) (fun () ->
          let content = audio_block_content ~base_url ~audio_token ~message_text ~duration_sec in
          send_reply ~content);
        continue ()
  in
  let run () =
    loop ~draft:Keeper_chat_reply_draft.empty ~message:Not_requested
      ~nonce:(fresh_nonce ()) ~last_edit_time:0.0 ~last_edited_text:""
      ~held_narration:false
      ~ownership:(Keeper_chat_response_ownership.create ())
  in
  match clock, show_activity with
  | Some clock, Some _ ->
      Eio.Fiber.first
        run
        (fun () ->
           let rec refresh_loop () =
             Eio.Time.sleep clock 8.0;
             refresh_activity ();
             refresh_loop ()
           in
           refresh_loop ())
  | _ -> run ()

let adapter_loop ~clock ~token ~channel_id ?reply_to_message_id ~events ?base_url ?release_reply
    ?on_visible_reply ?(on_send_result = fun _ -> ()) () =
  adapter_loop_with_transport ?reply_to_message_id ~events
    ~post_message:(fun ~reply_to_message_id ~nonce ~content ->
      Discord_rest_client.with_rate_limit_wait ~clock (fun () ->
        Discord_rest_client.send_message ~clock ~token ~channel_id ~content
          ?reply_to_message_id ~nonce ()))
    ~edit_message:(fun ~message_id ~content ->
      edit_message ~clock ~token ~channel_id ~message_id ~content ())
    ~delete_message:(fun ~message_id ->
      Discord_rest_client.delete_message ~clock ~token ~channel_id ~message_id ())
    ~send_message:(fun ~reply_to_message_id ~content ->
      send_message ~clock ~token ~channel_id ?reply_to_message_id ~content ())
    ~send_embed:(fun ~reply_to_message_id embed ->
      Discord_rest_client.send_embed_message ~clock ~token ~channel_id ~content:""
        ?reply_to_message_id ~embeds:[embed] ()
      |> Result.map (fun _ -> ()))
    ~show_activity:(fun () ->
      Discord_rest_client.trigger_typing ~clock ~token ~channel_id ())
    ~clock ?base_url ?release_reply ?on_visible_reply ~on_send_result ()

module For_testing = struct
  let streaming_patch_content = streaming_patch_content
  let live_content = live_content
  let final_messages = final_messages
  let public_voice_audio_url = public_voice_audio_url
  let rich_embeds_of_text = rich_embeds_of_text
  let adapter_loop = adapter_loop_with_transport
end
