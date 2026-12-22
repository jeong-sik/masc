(** Keeper_chat_discord — Discord delivery adapter for keeper chat events.

    While a run is live, one draft message shows the open provider response
    and the tool trail ({!Keeper_chat_reply_draft}). Edits are paced at
    [transport.connector_preview_interval_sec] and respect Retry-After. At
    [Run_finished] the draft becomes the turn's answer from Reply_details, or
    is deleted when the turn left no answer here. Tool activity stays on
    Discord's native typing surface and never creates standalone messages. *)

module Pacing = Keeper_chat_reply_draft.Pacing

type error = Discord_rest_client.error

let pp_error = Discord_rest_client.pp_error

(* ── Text chunking helpers ────────────────────────────────────────── *)

let send_text_chunks ~post ~content =
  let content = Observability_redact.redact_text content in
  let limit = Discord_rest_client.message_content_limit in
  let rec send chunks =
    match chunks () with
    | Seq.Nil -> Ok ()
    | Seq.Cons (chunk, remaining) ->
      match post ~content:chunk with
      | Ok () -> send remaining
      | Error err ->
          Log.Keeper.warn "keeper_chat_discord: send_message failed: %s"
            (Format.asprintf "%a" Discord_rest_client.pp_error err);
          Error err
  in
  send (Discord_rest_client.chunks content ~limit)

let redacted_http_url_opt url =
  Keeper_chat_blocks.redacted_http_url_opt
    ~on_drop:(fun reason ->
      Log.Keeper.warn
        "keeper_chat_discord: dropped non-http(s) chat block URL reason=%s"
        (Keeper_chat_blocks.dropped_http_url_reason_to_string reason))
    url

let stable_stream_prefix = Keeper_chat_reply_draft.stable_prefix

let streaming_patch_content content =
  content |> stable_stream_prefix |> Observability_redact.redact_text
  |> Discord_rest_client.truncate_to_limit

(* The tool trail block rides whole on the reply, and the text gives way to
   it: a live draft cuts its text short, and a final reply splits only its
   text. A split that ran through the trail's fence started the next message
   with half a row and an unopened fence (#57193). Every cut lands on a
   codepoint boundary, so each body is valid UTF-8 for Discord. *)

let content_limit = Discord_rest_client.message_content_limit

let prefix_within text ~limit =
  if limit <= 0 then ""
  else fst (Discord_rest_client.split_at_codepoint text ~limit)

let live_stable ~preview ~trail =
  let text = Observability_redact.redact_text preview in
  match trail with
  | None ->
      let text = prefix_within text ~limit:content_limit in
      text, not (String.equal (String.trim text) "")
  | Some block ->
      let block = Observability_redact.redact_text block in
      let room = content_limit - String_util.utf8_length block - 1 in
      (match prefix_within text ~limit:room with
       | "" -> block, false
       | text -> text ^ "\n" ^ block, not (String.equal (String.trim text) ""))

let live_content ~preview ~trail =
  let preview = Keeper_chat_discord_visuals.preview (stable_stream_prefix preview) in
  fst (live_stable ~preview ~trail)

(* A trail carried separately is supplementary. Losing it should surface
   in diagnostics without retracting a receipt for the entire answer. *)
let final_parts ~text ~trail =
  let text_chunks =
    Discord_rest_client.chunks (Observability_redact.redact_text text) ~limit:content_limit
    |> List.of_seq
  in
  match trail with
  | None -> text_chunks, None
  | Some block ->
      let block = Observability_redact.redact_text block in
      (match List.rev text_chunks with
       | [] -> [], Some block
       | last :: earlier ->
           let joined = last ^ "\n" ^ block in
           if String_util.utf8_length joined <= content_limit
           then List.rev (joined :: earlier), None
           else text_chunks, Some block)

let final_messages ~text ~trail =
  let text, activity = final_parts ~text ~trail in
  text @ Option.to_list activity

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

(* Reserve the closing fence in Discord's unit even for long non-ASCII
   sources. Neither the language nor the source bypasses redaction. *)
module Rich = Keeper_chat_discord_media
module Rest = Discord_rest_client
module Left_out = Keeper_chat_left_out

let fenced_embed ~title ~language ~color source =
  let start = "```" ^ language ^ "\n" and stop = "\n```" in
  let room = Rest.embed_description_limit - String_util.utf8_length start - String.length stop in
  let body = Rest.fit_embed_text ~limit:room (Observability_redact.redact_text source) in
  { Rest.title = Rest.fit_embed_text ~limit:Rest.embed_title_limit title
  ; description = Some (start ^ body ^ stop)
  ; url = None
  ; color
  ; image = None
  ; fields = [] }

let code_to_embed ~source ~caption =
  let language = Option.value caption ~default:"code"
    |> Observability_redact.redact_text
    |> Rest.fit_embed_text ~limit:Rest.embed_title_limit in
  fenced_embed ~title:("Code (" ^ language ^ ")") ~language ~color:Rest.color_green source

let mermaid_to_embed ~source =
  fenced_embed ~title:"Mermaid Diagram" ~language:"mermaid" ~color:Rest.color_blue source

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
  | Retry_available of Keeper_chat_events.text_response
  | Retry_spent of Keeper_chat_events.text_response * Keeper_chat_events.text_response option

type reply_message =
  | Not_requested
    (* No create-message request has been sent for this reply. *)
  | Preview_refused
    (* No preview can have landed. Only the terminal write remains. *)
  | Unanswered of create_retry
    (* Keep the owners of POSTs that may have landed. A refused retry
       leaves only the first owner eligible for nonce recovery. *)
  | Created of
      { id : string
      ; confirmed : string option
      ; held_response : Keeper_chat_events.text_response option
      }
    (* A lost PATCH makes the body unknown. Keep the owner of text that
       may still be present, separately from the trail or progress notice. *)

(* What a settled reply still has to write after its text. *)
type owed_write =
  | Rich_write of Rich.write
  | Table_text of string
    (* A table whose file Discord refused, as the text it was made from. *)

let holds_table = function
  | Keeper_chat_discord_visuals.Table_in_upload _ -> true
  | Complete_text -> false

let combine_delivery_results primary overflow =
  match primary with
  | Error _ -> primary
  | Ok () -> overflow

let withdrawn = function
  | Rest.Delivery_withdrawn -> true
  | Request_refused _ | Network _ | Http_status _ | Discord_api _ | Rate_limited _ | Other _ -> false

let adapter_loop_with_transport ?(authorize = fun () -> true) ?reply_to_message_id ~events ~post_message
    ~edit_message ~delete_message ~send_message ~send_embed
    ?destination ?prepare_files ?show_activity ?clock ?base_url
    ?now
    ?sleep
    (* NDT-OK: a nonce is an opaque Discord dedupe key; nothing branches on
       its value. Tests inject [fresh_nonce]. *)
    ?(fresh_nonce = Discord_rest_client.fresh_nonce)
    ?(on_upload = fun _ -> ()) ?(on_visible_reply = fun ~answer:_ _ -> ()) ?(on_send_result = fun _ -> ()) () =
  (* Each closure checks at invocation, including after a provider wait.
     Keep prior receipts intact if authorization changes between parts. *)
  let attempt send = Rest.if_authorized ~authorize send in
  let tracked_attempt in_flight request =
    attempt (fun () ->
      (* No request is in flight during the 429 wait or reauthorization. *)
      in_flight := true;
      let outcome = request () in
      in_flight := false;
      outcome)
  in
  let text_in_flight = ref false in
  let post_message ~reply_to_message_id ~nonce ~content =
    tracked_attempt text_in_flight (fun () -> post_message ~reply_to_message_id ~nonce ~content) in
  let edit_message ~message_id ~content =
    tracked_attempt text_in_flight (fun () -> edit_message ~message_id ~content) in
  let pacing = Pacing.create ?now () in
  let limited = ref None in
  let wait =
    match sleep, clock with
    | Some sleep, _ -> Some sleep
    | None, Some clock -> Some (Eio.Time.sleep clock)
    | None, None -> None
  in
  let remember_limit (error : error) =
    match error with
    | Rate_limited { retry_after_sec; _ } ->
      limited := Some error;
      Pacing.defer pacing ~seconds:retry_after_sec
    | Request_refused _ | Delivery_withdrawn | Network _ | Http_status _ | Discord_api _ | Other _ -> ()
  in
  (* Discord says how long to pause, and a write before that is refused. What
     the reply still owes its reader ([owed]) waits all of it: given up, the
     half-written preview would stay as the answer. Tidying a preview away
     gives up on a long pause and leaves it to the answer that follows. *)
  let after_pause ~owed seconds request =
    match !limited, wait with
    | Some error, None -> Error error
    | Some error, Some _ when (not owed) && seconds > Masc_http_client.default_request_timeout_sec ->
      Error error
    | (Some _ | None), Some sleep ->
      sleep seconds;
      limited := None;
      request ()
    | None, None -> request ()
  in
  (* Drafts, embeds and audio use the same create-message route. Only a
     request that reached the transport can establish a new deadline. *)
  let after_backoff ~owed request =
    let write () =
      let result = request () in
      Result.iter_error remember_limit result;
      result
    in
    match Pacing.plan pacing Settle with
    | Wait seconds -> after_pause ~owed seconds write
    | Send | Merge -> limited := None; write ()
  in
  (* A refusal for the rate limit wrote nothing, so one more try after the
     pause it names cannot write twice. *)
  let finally_write ?(owed = true) request =
    match after_backoff ~owed request with
    | Error (Rest.Rate_limited _) -> after_backoff ~owed request
    | Ok _
    | Error
        ( Request_refused _ | Delivery_withdrawn | Network _ | Http_status _ | Discord_api _
        | Other _ ) as result -> result
  in
  let post_reply = post_message ~reply_to_message_id in
  let send_text ?(on_sent = ignore) ~in_flight ~content () =
    send_text_chunks ~content ~post:(fun ~content ->
      finally_write (fun () ->
        tracked_attempt in_flight (fun () -> send_message ~reply_to_message_id ~content))
      |> Result.map on_sent)
  in
  let receipt = ref Connector_laws.No_receipt in
  let record outcome = receipt := Connector_laws.record_part !receipt outcome in
  let observe ?(may_exist = false) result =
    record (match result with
      | Ok () -> Connector_laws.Committed
      | Error error when not may_exist && Rest.rejected_before_effect error -> No_evidence
      | Error _ -> Uncertain);
    result
  in
  let finish_receipt ~answer =
    match !receipt with
    | No_receipt -> ()
    | Reply_complete -> on_visible_reply ~answer (Ok ())
    | Reply_failed failure -> on_visible_reply ~answer:None (Error failure)
  in
  (* Whether every one of these messages is gone. *)
  let take_back =
    List.fold_left (fun gone message_id ->
      match finally_write ~owed:false (fun () -> delete_message ~message_id) with
      | Ok () -> gone
      | Error error ->
        Log.Keeper.warn "keeper_chat_discord: could not delete a part of a withdrawn reply: %s"
          (Format.asprintf "%a" Rest.pp_error error);
        false) true
  in
  let deliver ~message ~nonce ~selected ~text ~trail =
    let body, activity = final_parts ~text ~trail in
    (* The messages that hold this text so far, and whether another may that
       has no id here: a preview whose request was never answered. *)
    let written = ref [] in
    let unnamed = ref false in
    let on_sent id = written := id :: !written in
    let from_selected response = Some response = selected in
    let required ~may_exist request =
      match request () with
      | result -> result
      | exception (Eio.Cancel.Cancelled _ as exn) ->
        record (if !text_in_flight || may_exist then Connector_laws.Uncertain else No_evidence);
        raise exn
    in
    let send_part content =
      observe
        (required ~may_exist:false (fun () ->
           send_text ~on_sent ~in_flight:text_in_flight ~content ()))
    in
    let head content =
      let patch ~may_exist mid =
        on_sent mid;
        observe ~may_exist
          (required ~may_exist (fun () ->
             finally_write (fun () -> edit_message ~message_id:mid ~content)))
      in
      match message with
      | Not_requested | Preview_refused -> send_part content
      | Created { id; held_response; _ } ->
        patch ~may_exist:(Option.fold ~none:false ~some:from_selected held_response) id
      | Unanswered retry ->
        (* The nonce can return a shorter draft or a new message containing
           the full text. Only a successful PATCH confirms the head. *)
        let may_exist = match retry with
          | Retry_available first -> from_selected first
          | Retry_spent (first, second) ->
            from_selected first || Option.fold ~none:false ~some:from_selected second
        in
        match required ~may_exist (fun () -> finally_write (fun () -> post_reply ~nonce ~content)) with
        | Ok mid -> patch ~may_exist:true mid
        | Error error ->
          Log.Keeper.warn "keeper_chat_discord: final POST failed: %s"
            (Format.asprintf "%a" Rest.pp_error error);
          unnamed := may_exist;
          observe ~may_exist (Error error)
    in
    let rec send_rest = function
      | [] -> Ok ()
      | content :: rest ->
        Result.bind (send_part content) (fun () -> send_rest rest)
    in
    match body with
    | [] -> Ok ()
    | first :: rest ->
      (match Result.bind (head first) (fun () -> send_rest rest) with
       | Ok () ->
         (match activity with
          | Some content -> send_text ~in_flight:text_in_flight ~content ()
          | None -> Ok ())
       | Error error as lost ->
         (* The channel no longer takes this answer. What it already shows
            goes too: left there, it would read as the whole. *)
         if withdrawn error && take_back !written && not !unnamed then
           receipt := Connector_laws.Reply_failed Nothing_visible;
         lost)
  in
  let fresh_payload () = Rich.create ?destination ?base_url () in
  let payload = ref (fresh_payload ()) in
  let reset_payload () = payload := fresh_payload () in
  (* Files that only supplement a text. The channel hears which are missing,
     and the first failure counts only when it cannot be told. *)
  let left_out = ref Left_out.empty in
  let untold_error = ref None in
  let settle_payload ~answer ~media_only disposition =
    let module Upload = Connector_upload in
    let coverage (file : Rich.file) = file.coverage in
    let needs_file coverages = media_only || List.exists holds_table coverages in
    let report group =
      receipt := Upload.record !receipt group;
      on_upload group
    in
    let interrupted ~in_flight = function
      | Table_text _ -> record (if in_flight then Connector_laws.Uncertain else No_evidence)
      | Rich_write (Embed _) ->
        if media_only then record (if in_flight then Connector_laws.Uncertain else No_evidence)
      | Rich_write (Refused { coverage; filename = _; error = _ }) ->
        report (Upload.refused Discord ~required:(needs_file [ coverage ]))
      | Rich_write (Upload (first, rest)) ->
        let required = needs_file (List.map coverage (first :: rest)) in
        report (Upload.interrupted Discord ~required ~files:(first, rest) ~in_flight)
    in
    let unsent = List.iter (interrupted ~in_flight:false) in
    (* Discord refused the file of a table for certain. The text it was made
       from takes its place. A file that may have arrived has no substitute. *)
    let as_text coverages outcome =
      let refused =
        match outcome with
        | Ok _ -> false
        | Error error -> Rest.rejected_before_effect error && not (withdrawn error)
      in
      if not refused then []
      else
        List.filter_map (function
          | Keeper_chat_discord_visuals.Table_in_upload source -> Some (Table_text source)
          | Complete_text -> None) coverages
    in
    (* What the files of one request mean to the settlement, and the text
       that is still owed for them. *)
    let settle_files files ~group outcome =
      let instead = as_text (List.map fst files) outcome in
      let missing =
        match instead with
        | [] -> files
        | _ :: _ -> List.filter (fun (coverage, _) -> not (holds_table coverage)) files
      in
      let required = needs_file (List.map fst missing) in
      let group : Upload.t = group ~required in
      report group;
      match outcome with
      | Ok _ -> Ok (), []
      | Error error ->
        Log.Keeper.warn "keeper_chat_discord: file delivery failed: %s"
          (Format.asprintf "%a" Rest.pp_error error);
        List.iter (fun (_, filename) ->
          left_out :=
            match filename with
            | Some name -> Left_out.files !left_out group.status [ name ]
            | None -> Left_out.unread !left_out) missing;
        if required then Error error, instead
        else (
          if missing <> [] && Option.is_none !untold_error then untold_error := Some error;
          Ok (), instead)
    in
    let write in_flight item =
      let send request = finally_write (fun () -> tracked_attempt in_flight request) in
      match item with
      | Table_text content -> observe (send_text ~in_flight ~content ()), []
      | Rich_write (Embed embed) ->
        let result = send (fun () -> send_embed ~reply_to_message_id embed) in
        Result.iter_error (fun error ->
          Log.Keeper.warn "keeper_chat_discord: embed delivery failed: %s"
            (Format.asprintf "%a" Rest.pp_error error)) result;
        (if media_only then observe result else result), []
      | Rich_write (Refused { coverage; filename; error }) ->
        settle_files [ coverage, filename ] ~group:(Upload.refused Discord) (Error error)
      | Rich_write (Upload (first, rest)) ->
        let upload (file : Rich.file) = file.upload in
        let files = upload first, List.map upload rest in
        let outcome =
          match prepare_files with
          | None -> Error (Rest.Request_refused "upload transport unavailable")
          | Some prepare ->
            match prepare ~reply_to_message_id ~files with
            | Error detail -> Error (Rest.Request_refused detail)
            | Ok post -> send post
        in
        settle_files
          (List.map (fun file -> coverage file, Some (Rest.upload_filename (upload file)))
             (first :: rest))
          ~group:(fun ~required -> Upload.discord ~required ~files outcome)
          (Result.map ignore outcome)
    in
    let rec dispatch prior = function
      | [] -> prior
      | item :: rest ->
        let in_flight = ref false in
        match write in_flight item with
        | outcome, instead -> dispatch (combine_delivery_results prior outcome) (instead @ rest)
        | exception (Eio.Cancel.Cancelled _ as exn) ->
          let backtrace = Printexc.get_raw_backtrace () in
          Eio.Cancel.protect (fun () ->
            interrupted ~in_flight:!in_flight item;
            unsent rest;
            finish_receipt ~answer);
          Printexc.raise_with_backtrace exn backtrace
    in
    let writes =
      List.map (fun write -> Rich_write write) (Rich.finish !payload ~reply_to_message_id)
    in
    match disposition with
    | `Send -> dispatch (Ok ()) writes
    | `Withhold -> unsent writes; Ok ()
  in
  (* The people in the channel see the text alone. Name what it lacks there,
     or the run must not pass for delivered. *)
  let tell_left_out delivery =
    match Left_out.notice !left_out with
    | None -> delivery
    | Some content ->
      let told =
        send_text_chunks ~content ~post:(fun ~content ->
          finally_write (fun () -> attempt (fun () -> send_message ~reply_to_message_id ~content))
          |> Result.map ignore)
      in
      match told, delivery, !untold_error with
      | Error _, Ok (), Some lost -> Error lost
      | (Ok () | Error _), (Ok () | Error _), (Some _ | None) -> delivery
  in
  let tool_trail = ref (Keeper_chat_tool_trail.for_channel ()) in
  let activity_error_logged = ref false in
  let refresh_activity () =
    match show_activity with
    | None -> ()
    | Some show ->
        (match attempt show with
         | Ok () -> ()
         | Error err when not !activity_error_logged ->
             activity_error_logged := true;
             Log.Keeper.warn
               "keeper_chat_discord: native activity refresh failed: %s"
               (Format.asprintf "%a" Discord_rest_client.pp_error err)
         | Error _ -> ())
  in
  let rec loop ~draft ~message ~nonce ~ownership =
    let held_narration =
      match message with
      | Created { held_response; _ } -> Option.is_some held_response
      | Not_requested | Preview_refused | Unanswered _ -> false
    in
    let continue ?(draft = draft) ?(message = message)
        ?(ownership = ownership) () =
      loop ~draft ~message ~nonce ~ownership
    in
    (* Only render a growing preview once a write is possible. A tool or
       failover retires any visible narration even with no trail to show. *)
    let show ?(wait_for_turn = false) ~ownership ~draft () =
      let intent = if wait_for_turn then Connector_laws.Retire else Preview in
      let delay =
        match message with
        | Preview_refused | Unanswered (Retry_spent _) -> None
        | Not_requested | Unanswered (Retry_available _) | Created _ ->
          match Pacing.plan pacing intent with
          | Merge -> None
          | Send -> limited := None; Some 0.
          | Wait seconds -> Some seconds
      in
      match delay with
      | None -> continue ~ownership ~draft ()
      | Some seconds ->
        let preview = Keeper_chat_reply_draft.stable_preview draft
          |> Keeper_chat_discord_visuals.preview in
        let trail = Keeper_chat_tool_trail.fenced !tool_trail in
        let content, visible =
          match Connector_laws.retire wait_for_turn (Option.is_some trail) with
          | Clear_text -> "응답을 준비하고 있습니다.", false
          | Replace_trail | No_change -> live_stable ~preview ~trail
        in
        let response = if visible then Keeper_chat_reply_draft.preview_response draft else None in
        let created id =
          Pacing.sent pacing;
          continue ~ownership ~draft
            ~message:(Created { id; confirmed = Some content; held_response = response }) ()
        in
        let post_failed error ~refused ~uncertain =
          remember_limit error;
          Log.Keeper.warn "keeper_chat_discord: streaming POST failed: %s"
            (Format.asprintf "%a" Discord_rest_client.pp_error error);
          (* Only a provider pause leaves this preview slot available. *)
          let message =
            match error with
            | Rest.Rate_limited _ -> Pacing.sent pacing; message
            | Request_refused _ | Delivery_withdrawn | Network _ | Http_status _ | Discord_api _ | Other _ ->
              if Rest.rejected_before_effect error then refused else Unanswered uncertain
          in
          continue ~ownership ~draft ~message ()
        in
        match message, response with
        | (Preview_refused | Unanswered (Retry_spent _)), (None | Some _)
        | (Not_requested | Unanswered (Retry_available _)), None ->
          continue ~ownership ~draft ()
        | Not_requested, Some owner ->
          (match post_reply ~nonce ~content with
           | Ok mid -> created mid
           | Error err ->
             post_failed err ~refused:Preview_refused ~uncertain:(Retry_available owner))
        | Unanswered (Retry_available first), Some owner ->
          (match post_reply ~nonce ~content with
           | Error err ->
             post_failed err ~refused:(Unanswered (Retry_spent (first, None)))
               ~uncertain:(Retry_spent (first, Some owner))
           | Ok mid ->
             (* A nonce can return the previously landed, shorter draft. *)
             (match edit_message ~message_id:mid ~content with
              | Ok () -> created mid
              | Error error ->
                remember_limit error;
                Pacing.sent pacing;
                Log.Keeper.warn "keeper_chat_discord: retried POST PATCH failed: %s"
                  (Format.asprintf "%a" Discord_rest_client.pp_error error);
                continue ~ownership ~draft
                  ~message:(Created { id = mid; confirmed = None; held_response = response }) ()))
        | Created { id = mid; confirmed; held_response }, (None | Some _) ->
          if String.length content = 0 || (confirmed = Some content && held_response = response) then
            continue ~ownership ~draft ()
          else
            let edit () =
              let send () = edit_message ~message_id:mid ~content in
              let result =
                if wait_for_turn then Discord_rest_client.with_rate_limit_wait ?clock send
                else send ()
              in
              Result.iter_error (fun error ->
                remember_limit error;
                Pacing.sent pacing) result;
              result
            in
            let result =
              if seconds > 0. then after_pause ~owed:false seconds edit
              else edit ()
            in
            match result with
            | Ok () -> created mid
            | Error error ->
              Log.Keeper.warn "keeper_chat_discord: streaming PATCH failed (msg=%s): %s"
                mid (Format.asprintf "%a" Discord_rest_client.pp_error error);
              if Discord_rest_client.rejected_before_effect error then
                continue ~ownership ~draft ()
              else
                let held_response = match response with
                  | Some _ -> response
                  | None -> held_response
                in
                continue ~ownership ~draft
                  ~message:(Created { id = mid; confirmed = None; held_response }) ()
    in
    match Keeper_chat_events.subscribe events with
    | Keeper_chat_events.Closed ->
        (* The turn closed the bus before any terminal event: there is no
           reply to deliver, so a draft holding its preview goes away, and the
           turn layer is waiting on this result. The settlement names the
           missing terminal whatever the cleanup returns; a failed cleanup is
           logged. *)
        (match message with
         | Created { id = mid; _ } ->
             (match finally_write ~owed:false (fun () -> delete_message ~message_id:mid) with
              | Ok () -> ()
              | Error err ->
                  Log.Keeper.warn
                    "keeper_chat_discord: draft cleanup after a closed bus \
                     failed (msg=%s): %s"
                    mid
                    (Format.asprintf "%a" Discord_rest_client.pp_error err))
         | Not_requested | Preview_refused | Unanswered _ -> ());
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
         | Admitted ownership | Server_written ownership ->
             show ~ownership
               ~draft:(Keeper_chat_reply_draft.append_text draft ~response text)
               ())
    | Text_message_end ->
        (* The reply is settled once, at Run_finished, from Reply_details. *)
        continue ()
    | Run_finished { run_id = _ } ->
        let delivery = Keeper_chat_reply_draft.delivery draft in
        let trail = Keeper_chat_tool_trail.fenced !tool_trail in
        let settle_payload = settle_payload ~answer:delivery.answer_turn in
        let deliver text () =
          deliver ~message ~nonce ~selected:delivery.selected_response ~text ~trail
        in
        let terminal_step, reply_text, media_only =
          match delivery.projection with
          | Some (Keeper_chat_blocks.Connector_text text) ->
            let content = match delivery.media with
              | Connector_laws.Omit_media -> text
              | Include_media -> Rich.project !payload ~reply_to_message_id text
            in
            deliver content, Some text, false
          | Some (Keeper_chat_blocks.Connector_status { kind }) ->
            deliver (Keeper_chat_blocks.status_kind_connector_text kind), None, false
          | Some Keeper_chat_blocks.Connector_no_visible_reply | None ->
            (* Cleanup is operator evidence only. Never reissue a lost
               preview just to delete it after the nonce may have expired. *)
            let cleanup () = match message with
              | Created { id; _ } ->
                finally_write ~owed:false (fun () -> delete_message ~message_id:id)
              | Not_requested | Preview_refused | Unanswered _ -> Ok ()
            in
            cleanup, None, true
        in
        let text_result =
          match terminal_step () with
          | result -> result
          | exception (Eio.Cancel.Cancelled _ as exn) ->
            let backtrace = Printexc.get_raw_backtrace () in
            Eio.Cancel.protect (fun () ->
              (match delivery.media with
               | Connector_laws.Omit_media -> ()
               | Include_media -> ignore (settle_payload ~media_only `Withhold));
              finish_receipt ~answer:delivery.answer_turn);
            Printexc.raise_with_backtrace exn backtrace
        in
        let rich_delivery =
          match delivery.media with
          | Connector_laws.Omit_media -> Ok ()
          | Include_media when not media_only && !receipt <> Reply_complete ->
            settle_payload ~media_only `Withhold
          | Include_media ->
            Option.iter (fun text ->
              List.iter (Rich.embed !payload) (rich_embeds_of_text text)) reply_text;
            settle_payload ~media_only `Send
        in
        finish_receipt ~answer:delivery.answer_turn;
        on_send_result (tell_left_out (combine_delivery_results text_result rich_delivery));
        Keeper_chat_events.reader_gone events
    | External_effect_completed _ ->
        (* Reply_details names what the run delivers. A settled effect left
           nothing for this channel; a checkpoint that also posted still
           leaves its status here. *)
        continue ()
    | Event_error { issue; _ } ->
        let text = Keeper_chat_run_signal.failure_notice issue in
        let result = deliver ~message ~nonce ~selected:None ~text ~trail:None in
        on_send_result result;
        finish_receipt ~answer:None;
        Keeper_chat_events.reader_gone events
    | Run_started { run_id = _; thread_id = _ } ->
        Pacing.restart pacing;
        reset_payload ();
        refresh_activity ();
        (* A new run's work is its own; the previous run's trail was delivered
           with the previous run's reply. *)
        tool_trail := Keeper_chat_tool_trail.for_channel ();
        loop ~draft:Keeper_chat_reply_draft.empty ~message:Not_requested
          ~nonce:(fresh_nonce ())
          ~ownership:(Keeper_chat_response_ownership.create ())
    | Agent_core_runtime_attempt_started _ ->
        reset_payload ();
        (* The interrupted attempt's text leaves the screen now, by the same
           rule as a tool call start, rather than when the next attempt
           first writes or calls a tool. *)
        let ownership = Keeper_chat_response_ownership.retire_attempt ownership in
        show ~wait_for_turn:held_narration ~ownership
          ~draft:(Keeper_chat_reply_draft.attempt_restarted draft) ()
    | Reply_details details ->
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
        (match Keeper_chat_response_ownership.admit ownership (Observed_response response) with
         | Stale -> continue ()
         | Admitted ownership | Server_written ownership ->
           Rich.generated !payload ~media_type ~media_ref;
           continue ~ownership ())
    | Agent_core_stream_protocol_error error ->
        Log.Keeper.warn
          "keeper_chat_discord: stream protocol diagnostic: %s"
          (Keeper_chat_events.stream_protocol_error_summary error);
        continue ()
    | Tool_call_start _ | Native_tool_start _ ->
        refresh_activity ();
        (* The open response turned into a tool call: its text was narration
           and leaves the draft now, subject only to Discord's Retry-After.
           Without a tool trail we use a neutral progress notice. *)
        show ~wait_for_turn:held_narration ~ownership
          ~draft:(Keeper_chat_reply_draft.tool_call_started draft) ()
    | Tool_call_admitted _ ->
        refresh_activity ();
        (* Admission can rename the trail row to the tool the Keeper sees. *)
        show ~ownership ~draft ()
    | Tool_call_args _
    | Tool_call_args_snapshot _
    | Tool_call_end _ ->
        (* Only admission changes a channel trail's name. *)
        continue ()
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
        Rich.embed !payload (Discord_rest_client.link_embed ~url ~title ~description ~image);
        continue ()
    | Attachment_emitted { role; attachment_id; caption; _ } ->
        (match role with
         | Attachment_user -> ()
         | Attachment_tool | Attachment_assistant ->
           Rich.attachment !payload ~attachment_id ~caption);
        continue ()
    | Image_block { url; caption } ->
        Rich.image !payload ~url ~caption;
        continue ()
    | Status_block { kind = _ } ->
        (* The server sends a status block only after Reply_details with the
           same outcome, and {!Keeper_chat_blocks.connector_projection} already
           turned that outcome into the status this run delivers. *)
        continue ()
    | Audio_block { token; message_text; _ } ->
        Rich.audio !payload ~token ~message_text;
        continue ()
  in
  let run () =
    loop ~draft:Keeper_chat_reply_draft.empty ~message:Not_requested
      ~nonce:(fresh_nonce ())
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

let adapter_loop ~clock ~token ~channel_id ~parent_channel_id ~guild_id ~base_path ~keeper_name
    ?reply_to_message_id ~events ?base_url
    ?on_upload ?on_visible_reply ?(on_send_result = fun _ -> ()) () =
  let installed () = Channel_gate_discord_state.current_installation ~base_path ~token in
  let authorize () =
    Channel_gate_discord_state.current_recipient ~base_path ~keeper_name
      ~channel_id ~parent_channel_id ~guild_id
    && installed ()
  in
  adapter_loop_with_transport ~authorize ?reply_to_message_id ~events
    ~post_message:(fun ~reply_to_message_id ~nonce ~content ->
      Discord_rest_client.send_message ~clock ~token ~channel_id ~content
        ?reply_to_message_id ~nonce ())
    ~edit_message:(fun ~message_id ~content ->
      edit_message ~clock ~token ~channel_id ~message_id ~content ())
    ~delete_message:(fun ~message_id ->
      (* The bot takes back its own message even from a channel that now
         belongs to another Keeper. *)
      Rest.if_authorized ~authorize:installed (fun () ->
        Discord_rest_client.delete_message ~clock ~token ~channel_id ~message_id ()))
    ~send_message:(fun ~reply_to_message_id ~content ->
      Rest.send_message ~clock ~token ~channel_id ?reply_to_message_id ~content ())
    ~send_embed:(fun ~reply_to_message_id embed ->
      Discord_rest_client.send_embed_message ~clock ~token ~channel_id ~content:""
        ?reply_to_message_id ~embeds:[embed] ()
      |> Result.map (fun _ -> ()))
    ~destination:{ Rich.base_path; keeper_name }
    ~prepare_files:(fun ~reply_to_message_id ~files ->
      let open Result.Syntax in
      let+ document = Rest.prepare_files ~channel_id ?reply_to_message_id ~files () in
      fun () -> Rest.post_prepared_files ~clock ~token document)
    ~show_activity:(fun () ->
      Discord_rest_client.trigger_typing ~clock ~token ~channel_id ())
    ~clock ?base_url ?on_upload ?on_visible_reply ~on_send_result ()

module For_testing = struct
  let streaming_patch_content = streaming_patch_content
  let live_content = live_content
  let final_messages = final_messages
  let rich_embeds_of_text = rich_embeds_of_text
  let adapter_loop = adapter_loop_with_transport
end
