(** Keeper_chat_discord — Discord delivery adapter for keeper chat events.

    Streaming mode: the first stable text segment POST creates the Discord
    message. Subsequent deltas PATCH the message content at most once per
    [min_edit_interval_s] (rate limit: 5 edits / 5 s per channel).
    [Text_message_end] and [Run_finished] force a final PATCH so the user
    always sees the complete text. Tool activity stays on Discord's native
    typing surface and never creates standalone messages. *)

(* Minimum seconds between PATCH edits. Discord allows 5 edits per 5 s;
   1.0 s is 80 % of that budget, leaving headroom for the final edit. *)
let min_edit_interval_s = 1.0

type error = Discord_rest_client.error

let pp_error = Discord_rest_client.pp_error

(* ── Text chunking helpers ────────────────────────────────────────── *)

let send_message ?clock ~token ~channel_id ?reply_to_message_id ~content () =
  let content = Observability_redact.redact_text content in
  let limit = Discord_rest_client.message_content_limit in
  let len = String.length content in
  if len = 0 then Ok ()
  else if len <= limit then
    match
      Discord_rest_client.with_rate_limit_wait ?clock (fun () ->
        Discord_rest_client.send_message ?clock ~token ~channel_id
          ?reply_to_message_id ~content ())
    with
    | Ok _msg_id -> Ok ()
    | Error err ->
        let err_str = Format.asprintf "%a" Discord_rest_client.pp_error err in
        Log.Keeper.warn
          "keeper_chat_discord: send_message failed: %s" err_str;
        Error err
  else
    let rec send_chunks first_error rest =
      if String.length rest = 0 then
        match first_error with
        | None -> Ok ()
        | Some err -> Error err
      else
        (* Split on a codepoint boundary: Discord measures the limit in
           Unicode scalar values, and a mid-codepoint byte cut produces
           invalid UTF-8 that Discord rejects with a 400. *)
        let chunk, remaining =
          Discord_rest_client.split_at_codepoint rest ~limit
        in
        (match
           Discord_rest_client.with_rate_limit_wait ?clock (fun () ->
             Discord_rest_client.send_message ?clock ~token ~channel_id
               ?reply_to_message_id ~content:chunk ())
         with
         | Ok _msg_id -> send_chunks first_error remaining
         | Error err ->
             let err_str = Format.asprintf "%a" Discord_rest_client.pp_error err in
             Log.Keeper.warn
               "keeper_chat_discord: send_message chunk failed: %s" err_str;
             (* Preserve the existing best-effort overflow behavior, but return
                the first failure after all remaining chunks are attempted so
                the terminal delivery receipt cannot claim success. *)
             let first_error =
               match first_error with
               | None -> Some err
               | Some _ -> first_error
             in
             send_chunks first_error remaining)
    in
    send_chunks None content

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

let final_head_and_overflow content =
  let redacted = Observability_redact.redact_text content in
  (* Split head/overflow on a codepoint boundary so the head PATCH and
     the overflow follow-up are each valid UTF-8 (a byte cut would split
     a multi-byte char across the two). *)
  let head, overflow_str =
    Discord_rest_client.split_at_codepoint redacted
      ~limit:Discord_rest_client.message_content_limit
  in
  let overflow = if overflow_str = "" then None else Some overflow_str in
  (head, overflow)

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

(* Fold after resolving, not inside one branch. The env value is a base URL
   the same way the argument is, and it arrives unfolded: MASC_HTTP_BASE_URL
   is taken verbatim, and [Server_bootstrap_http.make_http_config] leaves an
   existing one alone. Folding only the argument made the two branches answer
   differently for one server, and made this file disagree with its Slack
   sibling (#30476). *)
let public_voice_audio_url ?base_url token =
  let base =
    match base_url with
    | Some b -> b
    | None -> Env_config_core.masc_http_base_url ()
  in
  Masc_network_defaults.normalize_loopback_base_url base
  ^ Masc_network_defaults.voice_audio_path token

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

let adapter_loop_with_transport ?reply_to_message_id ~events ~post_message
    ~edit_message ~send_message ~send_embed
    ?show_activity ?clock ?base_url
    (* NDT-OK: wall time only paces external Discord edits; tests inject
       [now]. *)
    ?(now = Unix.gettimeofday)
    (* NDT-OK: a nonce is an opaque Discord dedupe key; nothing branches on
       its value. Tests inject [fresh_nonce]. *)
    ?(fresh_nonce = Discord_rest_client.fresh_nonce)
    ?(on_send_result = fun _ -> ()) () =
  let post_reply = post_message ~reply_to_message_id in
  let send_reply = send_message ~reply_to_message_id in
  let rich_delivery = ref (Ok ()) in
  let note_rich_delivery outcome =
    rich_delivery := combine_delivery_results !rich_delivery outcome;
    match outcome with
    | Ok () -> ()
    | Error error ->
      Log.Keeper.warn "keeper_chat_discord: rich delivery failed: %s"
        (Format.asprintf "%a" Discord_rest_client.pp_error error)
  in
  let send_rich_embed embed =
    send_embed ~reply_to_message_id embed |> note_rich_delivery
  in
  let external_effect_completed = ref false in
  let tool_trail = ref (Keeper_chat_tool_trail.create ()) in
  let activity_error_logged = ref false in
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
  let rec loop ~acc_text ~message ~nonce ~last_edit_time ~last_edited_text
      ~ownership =
    let continue ?(acc_text = acc_text) ?(message = message)
        ?(last_edit_time = last_edit_time)
        ?(last_edited_text = last_edited_text)
        ?(ownership = ownership) () =
      loop ~acc_text ~message ~nonce ~last_edit_time ~last_edited_text
        ~ownership
    in
    match Keeper_chat_events.subscribe events with
    | Keeper_chat_events.Closed ->
        (* The turn closed the bus before any terminal event: there is no
           reply to deliver, and the turn layer is waiting on this result. *)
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
    (* This adapter keeps tool activity off the channel as messages; the trail
       collects the same events so the delivered reply can still name the work.
       See keeper_chat_tool_trail.mli. *)
    Keeper_chat_tool_trail.on_event !tool_trail event;
    match event with
    | Text_delta {text; response} ->
        (match Keeper_chat_response_ownership.admit ownership response with
         | Keeper_chat_response_ownership.Stale -> continue ~ownership ()
         | Admitted ownership | Preserved_unobserved ownership ->
        let acc_text = Keeper_chat_reply_text.append acc_text ~response text in
        let patch_content =
          streaming_patch_content (Keeper_chat_reply_text.to_string acc_text)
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
          continue ~ownership ~acc_text ~message:(Unanswered next) ()
        in
        (match message with
         | (Not_requested | Unanswered (Retry_available | Retry_spent))
           when String.length patch_content = 0 ->
             continue ~ownership ~acc_text ()
         | Not_requested ->
             (match post_reply ~nonce ~content:patch_content with
              | Ok created_id ->
                  continue ~ownership ~acc_text ~message:(Created created_id)
                    ~last_edit_time:(now ()) ~last_edited_text:patch_content ()
              | Error err -> post_failed err ~next:Retry_available)
         | Unanswered Retry_available ->
             (match post_reply ~nonce ~content:patch_content with
              | Ok created_id ->
                  (* Discord may answer with the message the unanswered
                     attempt created, holding that attempt's shorter text.
                     The PATCH writes this request's text over it, so
                     [last_edited_text] names what Discord holds. While the
                     PATCH fails, nothing is known to be there. *)
                  (match
                     edit_message ~message_id:created_id ~content:patch_content
                   with
                   | Ok () ->
                       continue ~ownership ~acc_text
                         ~message:(Created created_id) ~last_edit_time:(now ())
                         ~last_edited_text:patch_content ()
                   | Error err ->
                       Log.Keeper.warn
                         "keeper_chat_discord: retried POST PATCH failed \
                          (msg=%s): %s"
                         created_id
                         (Format.asprintf "%a" Discord_rest_client.pp_error err);
                       continue ~ownership ~acc_text
                         ~message:(Created created_id) ~last_edit_time:(now ())
                         ())
              | Error err -> post_failed err ~next:Retry_spent)
         | Unanswered Retry_spent -> continue ~ownership ~acc_text ()
         | Created mid ->
             let elapsed = now () -. last_edit_time in
             if patch_content = last_edited_text then continue ~ownership ~acc_text ()
             else if elapsed < min_edit_interval_s then continue ~ownership ~acc_text ()
             else
               (match edit_message ~message_id:mid ~content:patch_content with
                | Ok () ->
                    continue ~ownership ~acc_text ~last_edit_time:(now ())
                      ~last_edited_text:patch_content ()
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
                    continue ~ownership ~acc_text ~last_edit_time:(now ()) ())))
    | Text_message_end ->
        let final_content = truncate (Keeper_chat_reply_text.to_string acc_text) in
        (match message with
         | Created mid when final_content <> last_edited_text ->
             (match edit_message ~message_id:mid ~content:final_content with
              | Ok () ->
                  continue ~last_edit_time:(now ())
                    ~last_edited_text:final_content ()
              | Error err ->
                  Log.Keeper.warn
                    "keeper_chat_discord: text-end PATCH failed (msg=%s): %s"
                    mid
                    (Format.asprintf "%a" Discord_rest_client.pp_error err);
                  continue ())
         | Created _
         | Not_requested
         | Unanswered (Retry_available | Retry_spent) -> continue ())
    | Run_finished { run_id = _ } ->
        let reply_text = Keeper_chat_reply_text.to_string acc_text in
        let delivered_text = Keeper_chat_tool_trail.append_to !tool_trail ~text:reply_text in
        let send_overflow = function
          | None -> Ok ()
          | Some overflow -> send_reply ~content:overflow
        in
        let final_result =
          match message with
          | (Not_requested | Unanswered (Retry_available | Retry_spent))
            when !external_effect_completed -> Ok ()
          | (Not_requested | Unanswered (Retry_available | Retry_spent))
            when String.length delivered_text = 0 ->
              (* A turn that finished legitimately with no text or tool trail
                 has nothing to send; settle Ok () matching iMessage/Slack
                 instead of marking the operation Delivery_failed. *)
              Ok ()
          | Not_requested ->
              (* No request of this reply was sent, so Discord holds nothing
                 a nonce could return in place of this message. *)
              send_reply ~content:delivered_text
          | Unanswered (Retry_available | Retry_spent) ->
              (* An earlier POST of this reply may have landed. Asking again
                 with the reply's nonce returns that message while Discord's
                 window lasts, and the PATCH writes the complete text over the
                 partial text it may hold. Past the window Discord creates a
                 second message. *)
              let head, overflow = final_head_and_overflow delivered_text in
              let head_result =
                match post_reply ~nonce ~content:head with
                | Ok mid -> edit_message ~message_id:mid ~content:head
                | Error err ->
                    Log.Keeper.warn
                      "keeper_chat_discord: final POST failed: %s"
                      (Format.asprintf "%a" Discord_rest_client.pp_error err);
                    Error err
              in
              combine_delivery_results head_result (send_overflow overflow)
          | Created mid ->
              let head, overflow = final_head_and_overflow delivered_text in
              let patch_result = edit_message ~message_id:mid ~content:head in
              combine_delivery_results patch_result (send_overflow overflow)
        in
        let final_result =
          if Option.is_some reply_to_message_id
          then combine_delivery_results final_result !rich_delivery
          else final_result
        in
        on_send_result final_result;
        if Option.is_none reply_to_message_id || Result.is_ok final_result then
          List.iter send_rich_embed (rich_embeds_of_text reply_text);
        Keeper_chat_events.reader_gone events
    | External_effect_completed _ ->
        external_effect_completed := true;
        continue ()
    | Event_error { message } ->
        on_send_result (send_reply ~content:("Keeper error: " ^ message));
        Keeper_chat_events.reader_gone events
    | Run_started { run_id = _; thread_id = _ } ->
        external_effect_completed := false;
        rich_delivery := Ok ();
        refresh_activity ();
        (* A new run's work is its own; the previous run's trail was delivered
           with the previous run's reply. *)
        tool_trail := Keeper_chat_tool_trail.create ();
        loop ~acc_text:Keeper_chat_reply_text.empty ~message:Not_requested
          ~nonce:(fresh_nonce ()) ~last_edit_time:0.0 ~last_edited_text:""
          ~ownership:(Keeper_chat_response_ownership.create ())
    | Agent_core_runtime_attempt_started _ ->
        let ownership = Keeper_chat_response_ownership.retire_attempt ownership in
        continue ~ownership ~acc_text:Keeper_chat_reply_text.empty ()
    | Provider_retry_observed _ -> continue ()
    | Text_message_start _ -> continue ()
    | Reply_details _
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
    | Agent_core_media_delta { media_type; media_ref; _ } ->
        (match Keeper_chat_media_store.category_of_media_type media_type with
         | Keeper_chat_media_store.Image ->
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
         | Keeper_chat_media_store.Audio
         | Keeper_chat_media_store.Midi
         | Keeper_chat_media_store.Document
         | Keeper_chat_media_store.Other -> ());
        continue ()
    | Agent_core_stream_protocol_error error ->
        ignore
          (send_reply
             ~content:
               ("Keeper stream protocol: "
                ^ Keeper_chat_events.stream_protocol_error_summary error)
            : (unit, error) result);
        continue ()
    | Tool_call_start _ | Tool_call_admitted _ | Native_tool_start _ ->
        refresh_activity ();
        continue ()
    | Tool_call_args _
    | Tool_call_args_snapshot _
    | Tool_call_end _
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
    | Attachment_emitted _ ->
        continue ()
    | Image_block { url; caption } ->
        send_rich_embed (Discord_rest_client.image_embed ~url ~caption);
        continue ()
    | Status_block { kind } ->
        (match kind with
         | Keeper_chat_blocks.Awaiting_gate_approval ->
             (* The turn's partial text is deliberately replaced by the
                pending-approval status; the external-effect flow then owns
                the message. *)
             continue
               ~acc_text:
                 (Keeper_chat_reply_text.of_string
                    (Keeper_chat_blocks.status_kind_connector_text kind))
               ()
         | Keeper_chat_blocks.Continuation_checkpoint ->
             (* A mid-turn checkpoint must not shrink the posted message:
                the accumulated text is what Text_message_end and
                Run_finished deliver. *)
             continue ())
    | Audio_block { token = audio_token; mime = _; message_text; duration_sec } ->
        let content = audio_block_content ~base_url ~audio_token ~message_text ~duration_sec in
        send_reply ~content |> note_rich_delivery;
        continue ()
  in
  let run () =
    loop ~acc_text:Keeper_chat_reply_text.empty ~message:Not_requested
      ~nonce:(fresh_nonce ()) ~last_edit_time:0.0 ~last_edited_text:""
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

let adapter_loop ~clock ~token ~channel_id ?reply_to_message_id ~events ?base_url
    ?(on_send_result = fun _ -> ()) () =
  adapter_loop_with_transport ?reply_to_message_id ~events
    ~post_message:(fun ~reply_to_message_id ~nonce ~content ->
      Discord_rest_client.with_rate_limit_wait ~clock (fun () ->
        Discord_rest_client.send_message ~clock ~token ~channel_id ~content
          ?reply_to_message_id ~nonce ()))
    ~edit_message:(fun ~message_id ~content ->
      edit_message ~clock ~token ~channel_id ~message_id ~content ())
    ~send_message:(fun ~reply_to_message_id ~content ->
      send_message ~clock ~token ~channel_id ?reply_to_message_id ~content ())
    ~send_embed:(fun ~reply_to_message_id embed ->
      Discord_rest_client.send_embed_message ~clock ~token ~channel_id ~content:""
        ?reply_to_message_id ~embeds:[embed] ()
      |> Result.map (fun _ -> ()))
    ~show_activity:(fun () ->
      Discord_rest_client.trigger_typing ~clock ~token ~channel_id ())
    ~clock ?base_url ~on_send_result ()

module For_testing = struct
  let streaming_patch_content = streaming_patch_content
  let final_head_and_overflow = final_head_and_overflow
  let public_voice_audio_url = public_voice_audio_url
  let rich_embeds_of_text = rich_embeds_of_text
  let adapter_loop = adapter_loop_with_transport
end
