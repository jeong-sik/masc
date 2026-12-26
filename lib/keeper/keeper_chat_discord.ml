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
  | Retry_available of poster
  | Retry_spent of poster * poster option

(* Whose text a POST with the reply's nonce may have left in the channel. *)
and poster =
  | This_run of Keeper_chat_events.text_response
  | Earlier_process
    (* A process that ran this reply before and was cut. *)

type nonce_use =
  | First_use
  | Used_before_restart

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
  | Rest.Delivery_withdrawn | Rest.Delivery_unverified -> true
  | Request_refused _ | Network _ | Http_status _ | Discord_api _ | Rate_limited _ | Other _ -> false

module Review = Keeper_chat_discord_review

(* A reviewed delivery shares the exact selected payload with the sender.
   Only descriptions cross the review boundary. *)
let review_parts writes =
  let file (file : Rich.file) =
    Review.file ~media_type:(Rest.upload_media_type file.upload)
      ~bytes:(Rest.upload_byte_size file.upload) ~description:file.description
  in
  List.concat_map (function
    | Rich.Embed embed -> [ Review.embed embed ]
    | Upload (first, rest) -> List.map file (first :: rest)
    | Unread _ | Refused _ -> [ Review.unavailable ]) writes

let adapter_loop_with_transport ?(authorize = fun () -> Ok ()) ?reply_to_message_id ~events ~post_message
    ~edit_message ~delete_message ~send_message ~send_embed
    ?destination ?prepare_files ?show_activity ?clock ?base_url ?release_reply
    ?(begin_answer = fun _ -> Ok ())
    ?now
    ?sleep
    ~nonce ~nonce_use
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
  let remember_limit (error : error) =
    match error with
    | Rate_limited { retry_after_sec; _ } ->
      limited := Some error;
      Pacing.defer pacing ~seconds:retry_after_sec
    | Request_refused _ | Delivery_withdrawn | Delivery_unverified | Network _ | Http_status _ | Discord_api _ | Other _ -> ()
  in
  (* An outstanding delay and a fresh 429 follow the same policy. A skipped
     preview cleanup leaves the provider deadline for the final answer. *)
  let after_pause ~wait seconds request =
    if Rest.wait_after_limit ?clock ?sleep wait seconds then (
      limited := None;
      request ())
    else
      match !limited with
      | Some error -> Error error
      | None -> request ()
  in
  (* Drafts, embeds and audio use the same create-message route. Only a
     request that reached the transport can establish a new deadline. *)
  let after_backoff ~wait request =
    let write () =
      let result = request () in
      Result.iter_error remember_limit result;
      result
    in
    match Pacing.plan pacing Settle with
    | Wait seconds -> after_pause ~wait seconds write
    | Send | Merge -> limited := None; write ()
  in
  let finally_write ?(wait = Rest.Deliver_reply) request =
    after_backoff ~wait (fun () -> Rest.with_rate_limit_wait ?clock ?sleep ~wait request)
  in
  let post_reply = post_message ~reply_to_message_id in
  let send_text ~in_flight ~content =
    send_text_chunks ~content ~post:(fun ~content ->
      finally_write (fun () ->
        tracked_attempt in_flight (fun () -> send_message ~reply_to_message_id ~content)))
  in
  let send_reply = send_text ~in_flight:text_in_flight in
  let receipt = ref Connector_laws.No_receipt in
  (* A table can put rows in a required file. Its upload contributes to
     the answer receipt, but only text, including any fallback rows, decides
     whether the channel has seen enough to explain a missing file. *)
  let text_receipt = ref Connector_laws.No_receipt in
  let record outcome =
    text_receipt := Connector_laws.record_part !text_receipt outcome;
    receipt := Connector_laws.record_part !receipt outcome
  in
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
  (* The channel no longer takes this answer, so its first half goes too:
     left there, it would read as the whole. *)
  let retire_draft message_id =
    match finally_write ~wait:Best_effort (fun () -> delete_message ~message_id) with
    | Ok () -> true
    | Error _ ->
      Log.Keeper.warn "keeper_chat_discord: deletion of the withdrawn draft was not confirmed";
      false
  in
  let deliver ~message ~selected ~text ~trail =
    let body, activity = final_parts ~text ~trail in
    let from_selected = function
      | This_run response -> Some response = selected
      | Earlier_process -> true
    in
    let required ~may_exist request =
      match request () with
      | result -> result
      | exception (Eio.Cancel.Cancelled _ as exn) ->
        record (if !text_in_flight || may_exist then Connector_laws.Uncertain else No_evidence);
        raise exn
    in
    let send_part content =
      observe (required ~may_exist:false (fun () -> send_reply ~content))
    in
    let head content =
      let patch ~may_exist mid =
        let result, draft_gone =
          required ~may_exist (fun () ->
            let result = finally_write (fun () -> edit_message ~message_id:mid ~content) in
            let deleted =
              match result with
              | Error error when withdrawn error -> retire_draft mid
              | Ok () | Error _ -> false
            in
            result, deleted)
        in
        observe ~may_exist:(may_exist && not draft_gone) result
      in
      match message with
      | Not_requested | Preview_refused -> send_part content
      | Created { id; held_response; _ } ->
        patch
          ~may_exist:(Option.fold ~none:false ~some:(fun response -> Some response = selected) held_response)
          id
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
          observe ~may_exist (Error error)
    in
    let rec send_rest = function
      | [] ->
        (match activity with
         | Some content -> send_reply ~content
         | None -> Ok ())
      | content :: rest ->
        Result.bind (send_part content) (fun () -> send_rest rest)
    in
    match body with
    | [] -> Ok ()
    | first :: rest -> Result.bind (head first) (fun () -> send_rest rest)
  in
  (* A failure notice has its own visible receipt and no answer turn. The
     public projection never includes a draft, a diagnostic or a tool trail. *)
  let withhold ~message ~text reason =
    let notice = deliver ~message ~selected:None ~text ~trail:None in
    on_send_result (combine_delivery_results notice (Error reason));
    finish_receipt ~answer:None
  in
  let fresh_payload () = Rich.create ?destination ?base_url () in
  let payload = ref (fresh_payload ()) in
  let private_refs = ref [] in
  let reviewing = Option.is_some release_reply in
  let protect token = if reviewing then private_refs := token :: !private_refs in
  (* An error notice can reach Discord while the failed attempt's media
     must stay private. Keep visible prose and delivery diagnostics separate.
     A discarded attempt leaves no uploads on a later attempt's receipt. *)
  let abandon_payload reason =
    match Rich.pending !payload with
    | None -> Ok ()
    | Some { embeds; uploads } ->
      let cause, terminal =
        match reason with
        | `Error -> "turn failed", true
        | `Restart -> "attempt replaced", false
        | `Closed -> "event bus closed", true
      in
      let detail =
        Printf.sprintf "Discord media withheld (%s, embeds=%d, files=%d)" cause embeds uploads
      in
      Log.Keeper.warn "keeper_chat_discord: %s" detail;
      if terminal then
        for _ = 1 to uploads do
          on_upload (Connector_upload.refused Discord ~required:false)
        done;
      Error (Rest.Other
        { request_id = "keeper_chat_discord.media_withheld"; reason = detail; body_bytes = 0 })
  in
  let reset_payload () =
    ignore (abandon_payload `Restart);
    private_refs := [];
    payload := fresh_payload ()
  in
  (* A supplemental file error counts only when the channel cannot be
     told. A required file error always survives the explanation. *)
  let left_out = ref Left_out.empty in
  let notice_authority = ref (Ok ()) in
  let untold_error = ref None in
  let settle_payload ~answer ~media_only ~writes disposition =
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
      | Rich_write (Unread _) -> report (Upload.refused Discord ~required:media_only)
      | Rich_write (Refused (coverage, _)) ->
        report (Upload.refused Discord ~required:(needs_file [ coverage ]))
      | Rich_write (Upload (first, rest)) ->
        let required = needs_file (List.map coverage (first :: rest)) in
        report (Upload.interrupted Discord ~required ~files:(first, rest) ~in_flight)
    in
    let unsent = List.iter (interrupted ~in_flight:false) in
    (* Discord refused the file of a table for certain. The text it was made
       from takes its place. A file that may have arrived has no substitute. *)
    let as_text coverages outcome =
      let withdrawn = Result.fold ~ok:(fun _ -> false) ~error:withdrawn outcome in
      if not (Connector_laws.restore_table withdrawn (Rest.post_status outcome)) then []
      else
        List.filter_map (function
          | Keeper_chat_discord_visuals.Table_in_upload source -> Some (Table_text source)
          | Complete_text -> None) coverages
    in
    (* What the files of one request mean to the settlement, and the text
       that is still owed for them. *)
    let settle_files files ~group outcome =
      let instead = as_text files outcome in
      let missing =
        match instead with
        | [] -> files
        | _ :: _ -> List.filter (fun coverage -> not (holds_table coverage)) files
      in
      let required = needs_file missing in
      let group : Upload.t = group ~required in
      report group;
      match outcome with
      | Ok _ -> Ok (), []
      | Error error ->
        Log.Keeper.warn "keeper_chat_discord: file delivery failed: %s"
          (Format.asprintf "%a" Rest.pp_error error);
        left_out := Left_out.files !left_out group.status ~count:(List.length missing);
        if required then Error error, instead
        else (
          if missing <> [] && Option.is_none !untold_error then untold_error := Some error;
          Ok (), instead)
    in
    let write in_flight item =
      (* A later check cannot restore a notice for a withdrawn batch.
         An earlier embed error may already own the delivery result. *)
      let send request =
        let outcome = finally_write (fun () -> tracked_attempt in_flight request) in
        Result.iter_error (fun error ->
          if withdrawn error then notice_authority := Error error) outcome;
        outcome
      in
      match item with
      | Table_text content -> observe (send_text ~in_flight ~content), []
      | Rich_write (Embed embed) ->
        let result = send (fun () -> send_embed ~reply_to_message_id embed) in
        Result.iter_error (fun error ->
          Log.Keeper.warn "keeper_chat_discord: embed delivery failed: %s"
            (Format.asprintf "%a" Rest.pp_error error)) result;
        (if media_only then observe result else result), []
      | Rich_write (Unread error) ->
        report (Upload.refused Discord ~required:media_only);
        left_out := Left_out.unread !left_out;
        if media_only then Error error, []
        else (
          if Option.is_none !untold_error then untold_error := Some error;
          Ok (), [])
      | Rich_write (Refused (coverage, error)) ->
        settle_files [ coverage ] ~group:(Upload.refused Discord) (Error error)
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
          (List.map coverage (first :: rest))
          ~group:(fun ~required -> Upload.discord ~required ~files outcome)
          outcome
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
    let writes = List.map (fun write -> Rich_write write) writes in
    match disposition with
    | `Send -> dispatch (Ok ()) writes
    | `Withhold -> unsent writes; Ok ()
  in
  let text_complete () = Connector_laws.body_complete !text_receipt in
  let tell_left_out ~content =
    Result.bind !notice_authority (fun () ->
      send_text_chunks ~content ~post:(fun ~content ->
        finally_write (fun () -> attempt (fun () -> send_message ~reply_to_message_id ~content))))
  in
  let tool_trail = ref (Keeper_chat_tool_trail.for_channel ()) in
  let activity_error_logged = ref false in
  let show_activity = if reviewing then None else show_activity in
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
  let rec loop ~draft ~message ~ownership =
    let held_narration =
      match message with
      | Created { held_response; _ } -> Option.is_some held_response
      | Not_requested | Preview_refused | Unanswered _ -> false
    in
    let continue ?(draft = draft) ?(message = message)
        ?(ownership = ownership) () =
      loop ~draft ~message ~ownership
    in
    (* Only render a growing preview once a write is possible. A tool or
       failover retires any visible narration even with no trail to show. *)
    let show ?(wait_for_turn = false) ~ownership ~draft () =
      if reviewing then continue ~ownership ~draft ()
      else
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
            | Request_refused _ | Delivery_withdrawn | Delivery_unverified | Network _ | Http_status _ | Discord_api _ | Other _ ->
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
             post_failed err ~refused:Preview_refused ~uncertain:(Retry_available (This_run owner)))
        | Unanswered (Retry_available first), Some owner ->
          (match post_reply ~nonce ~content with
           | Error err ->
             post_failed err ~refused:(Unanswered (Retry_spent (first, None)))
               ~uncertain:(Retry_spent (first, Some (This_run owner)))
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
                if wait_for_turn then Rest.with_rate_limit_wait ?clock ?sleep ~wait:Best_effort send
                else send ()
              in
              Result.iter_error (fun error ->
                remember_limit error;
                Pacing.sent pacing) result;
              result
            in
            let result =
              if seconds > 0. then after_pause ~wait:Best_effort seconds edit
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
        ignore (abandon_payload `Closed);
        (* The turn closed the bus before any terminal event: there is no
           reply to deliver, so a draft holding its preview goes away, and the
           turn layer is waiting on this result. The settlement names the
           missing terminal whatever the cleanup returns; a failed cleanup is
           logged. *)
        (match message with
         | Created { id = mid; _ } ->
             (match finally_write ~wait:Best_effort (fun () -> delete_message ~message_id:mid) with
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
    | Run_finished { run_id = _ } ->
        let delivery = Keeper_chat_reply_draft.delivery draft in
        let trail = if reviewing then None else Keeper_chat_tool_trail.fenced !tool_trail in
        let projection = match release_reply, delivery.answer_turn with
          | Some _, None -> None
          | None, _ | Some _, Some _ -> delivery.projection
        in
        let deliver text () =
          deliver ~message ~selected:delivery.selected_response ~text ~trail
        in
        let terminal_step, reply_text, media_only =
          match projection with
          | Some (Keeper_chat_blocks.Connector_text text | Connector_waiting_text text) ->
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
                finally_write ~wait:Best_effort (fun () -> delete_message ~message_id:id)
              | Not_requested | Preview_refused | Unanswered _ -> Ok ()
            in
            cleanup, None, true
        in
        (* Resolve files, embeds and figures once before the review can
           suspend. If a table needs a text fallback the draft already holds
           every row of the original answer. *)
        let add_embeds () =
          Option.iter (fun text ->
            List.iter (Rich.embed !payload) (rich_embeds_of_text text)) reply_text
        in
        let writes = lazy (Rich.finish !payload ~reply_to_message_id) in
        let settle_payload ~media_only disposition =
          settle_payload ~answer:delivery.answer_turn ~media_only ~writes:(Lazy.force writes) disposition
        in
        let released = match release_reply with
          | None -> Ok ()
          | Some review ->
            let parts = match delivery.media with
              | Connector_laws.Omit_media -> []
              | Include_media -> add_embeds (); review_parts (Lazy.force writes)
            in
            let text = Option.value reply_text ~default:"" in
            if text = "" && parts = [] then Ok ()
            else attempt (fun () -> Review.release review ~text ~parts ~private_refs:!private_refs)
        in
        let send_released () =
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
            | Include_media when not (Connector_laws.may_follow_body media_only (text_complete ())) ->
              settle_payload ~media_only `Withhold
            | Include_media ->
              if not reviewing then add_embeds ();
              settle_payload ~media_only `Send
          in
          finish_receipt ~answer:delivery.answer_turn;
          Left_out.settle !left_out ~reviewed:reviewing ~files_only:media_only
            ~body_complete:(text_complete ()) ~untold_error:!untold_error
            ~tell:tell_left_out (combine_delivery_results text_result rich_delivery)
        in
        let sends = match projection with
          | Some (Keeper_chat_blocks.Connector_text _ | Connector_waiting_text _ | Connector_status _) -> true
          | Some Connector_no_visible_reply | None ->
            (match delivery.media with
             | Connector_laws.Omit_media -> false
             | Include_media -> Lazy.force writes <> [])
        in
        (match released with
         | Ok () ->
           on_send_result
             (match if sends then begin_answer delivery.turn else Ok () with
              | Ok () -> send_released ()
              (* The draft stays: a next process finds it by its nonce. *)
              | Error detail -> Error (Rest.Request_refused detail))
         | Error err when withdrawn err -> on_send_result (Error err)
         | Error err ->
           let stage = Keeper_chat_run_signal.reply_stage delivery.projection in
           withhold ~message ~text:(Keeper_chat_run_signal.withheld_notice stage) err);
        Keeper_chat_events.reader_gone events
    | External_effect_completed _ ->
        (* Reply_details names what the run delivers. A settled effect left
           nothing for this channel; a checkpoint that also posted still
           leaves its status here. *)
        continue ()
    | Event_error { issue; _ } when reviewing ->
        ignore (abandon_payload `Error);
        withhold ~message ~text:(Keeper_chat_notice.message issue)
          (Rest.Request_refused "Discord run failed before review");
        Keeper_chat_events.reader_gone events
    | Event_error { issue; _ } ->
        let withheld = abandon_payload `Error in
        let text = Keeper_chat_run_signal.failure_notice issue in
        let result = deliver ~message ~selected:None ~text ~trail:None in
        on_send_result (combine_delivery_results result withheld);
        finish_receipt ~answer:None;
        Keeper_chat_events.reader_gone events
    | Run_started { run_id = _; thread_id = _ } ->
        Pacing.restart pacing;
        reset_payload ();
        refresh_activity ();
        (* A new run's work is its own; the previous run's trail was delivered
           with the previous run's reply. *)
        tool_trail := Keeper_chat_tool_trail.for_channel ();
        loop ~draft:Keeper_chat_reply_draft.empty ~message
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
           protect media_ref;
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
        protect attachment_id;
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
        protect token;
        Rich.audio !payload ~token ~message_text;
        continue ()
  in
  let run () =
    loop ~draft:Keeper_chat_reply_draft.empty
      ~message:
        (match nonce_use with
         | First_use -> Not_requested
         | Used_before_restart -> Unanswered (Retry_available Earlier_process))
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
    ?reply_to_message_id ~nonce ~nonce_use ~begin_answer ~events ?base_url ?release_reply
    ?on_upload ?on_visible_reply ?(on_send_result = fun _ -> ()) () =
  let installed () =
    Rest.permission (Channel_gate_discord_state.current_installation ~base_path ~token) in
  let authorize () =
    Result.bind (Channel_gate_discord_state.check_recipient ~base_path ~keeper_name
      ~channel_id ~parent_channel_id ~guild_id) installed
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
      Rest.send_message ~clock ~token ~channel_id ?reply_to_message_id ~content ()
      |> Result.map ignore)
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
    ~clock ?base_url ?release_reply ~nonce ~nonce_use ~begin_answer ?on_upload ?on_visible_reply ~on_send_result ()

module For_testing = struct
  let streaming_patch_content = streaming_patch_content
  let live_content = live_content
  let final_parts = final_parts
  let rich_embeds_of_text = rich_embeds_of_text
  let adapter_loop = adapter_loop_with_transport
end
