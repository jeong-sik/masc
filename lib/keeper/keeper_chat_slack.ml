module Pacing = Keeper_chat_reply_draft.Pacing
module Reply_media = Keeper_chat_reply_media
module Left_out = Keeper_chat_left_out

(* ── Adapter loop ────────────────────────────────────────────────── *)

let add_block acc block = block :: acc

module String_map = Map.Make (String)

type outgoing_file =
  { filename : string
  ; title : string option
  ; content_type : string
  ; size_bytes : int
  ; stand_in : Keeper_chat_review.block option
  }

type outgoing_reply =
  { stage : Keeper_chat_run_signal.reply_stage
  ; text : string
  ; blocks : Keeper_chat_review.block list
  ; files : outgoing_file list
  ; unavailable_files : int
  }

let outgoing_file hide (item : Reply_media.item) : outgoing_file =
  { filename = hide item.filename; title = Option.map hide item.title; content_type = item.content_type
  ; size_bytes = String.length item.bytes; stand_in = None }

(* Catch only the review callback. The ordinary refusal path settles the
   delivery once, even when the review fails after yielding. *)
let request_release release (reply : outgoing_reply) =
  match release reply with
  | result -> result
  | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
  | exception _ -> Error "Slack reply review failed"

let adapter_loop_with_transport
    ~keeper_name
    ~mentionable
    ?(extra_mentionable = fun () -> [])
    ~(events : Keeper_chat_events.t)
    ?stream_transport
    ~send_plain ~send_blocks
    ~approval_pending ~post_approval
    ?update_approval
    ?approval_context
    ?set_activity_status
    ?session_turn
    ?now
    ?base_path
    ?upload_files
    ?(prepare_media = Reply_media.prepare)
    ?base_url
    ?release_reply
    ?(begin_answer = fun _ -> Ok ())
    ?(on_upload = fun _ -> ()) ?(on_visible_reply = fun ~answer:_ _ -> ()) ?(on_send_result = fun _ -> ()) () =
  (* Patchbay sees the complete public answer once. No draft, session
     metadata, tool prompt or progress can precede that decision. *)
  let reviewing = Option.is_some release_reply in
  let stream_transport, set_activity_status, session_turn,
      post_approval, update_approval, approval_context, mentionable, extra_mentionable =
    if reviewing then
      None, None, None, (fun ~pending:_ -> None), None, None, [], (fun () -> [])
    else
      stream_transport, set_activity_status, session_turn,
      post_approval, update_approval, approval_context, mentionable, extra_mentionable
  in
  (* Only explicit media events appear in a review. A URL inside
     the prose cannot opt the recipient into fetching an extra image. *)
  let expand_images = not reviewing and allow_subteam = not reviewing in
  (* Evidence is for the complete conversation write, not just the final
     request. Session status, approval controls and cleanup have their own
     results. A rejected second page cannot retract a first page. *)
  let evidence = ref Connector_laws.No_evidence in
  let remember current = evidence := Connector_laws.combine_effect !evidence current in
  let observe ?(acknowledge = fun () -> remember Connector_laws.Committed) classify result =
    (match result with
     | Ok _ -> acknowledge ()
     | Error failure -> remember (classify failure));
    result
  in
  let set_flight flag = function
    | Slack_rest_client.In_flight -> flag := true
    | Rejected_429 -> flag := false
  in
  (* Authorization, pacing, and a rejected 429 do not publish an answer.
     A lost response to a request already issued might. Track only the
     final payload. A card or empty stop is not a reply. *)
  let in_flight = ref false in
  let on_post = set_flight in_flight in
  let writing request =
    in_flight := false;
    match request () with
    | result -> result
    | exception exn ->
      let backtrace = Printexc.get_raw_backtrace () in
      if !in_flight then remember Connector_laws.Uncertain;
      Printexc.raise_with_backtrace exn backtrace
  in
  let observe_post request =
    observe (fun error ->
      match Slack_rest_client.send_effect error with
      | Not_sent | Refused _ -> Connector_laws.No_evidence
      | Maybe_sent -> Uncertain) (writing request)
  in
  (* Only final text, media and status writes are evidence for the reply.
     A preview, a card and an empty cleanup do not deliver a later notice. *)
  let observe_stream ?acknowledge ~chunks ~blocks request =
    let carries_text = List.exists (function
      | Slack_chat_stream.Markdown_text text -> text <> ""
      | Task_update _ | Plan_update _ -> false) chunks in
    if not carries_text && blocks = [] then request ()
    else observe ?acknowledge (fun error ->
      match Keeper_chat_slack_stream.stream_refusal error with
      | Keeper_chat_slack_stream.Ended_by_slack | Keeper_chat_slack_stream.Method_paused | Keeper_chat_slack_stream.Applied_nothing | Keeper_chat_slack_stream.Stop_delivery _ ->
        Connector_laws.No_evidence
      | Keeper_chat_slack_stream.Maybe_applied _ -> Uncertain) (writing request)
  in
  (* A remark beside the reply. It is no evidence that the reply arrived. *)
  let remark ~content = send_plain ~on_post:ignore ~content in
  let send_plain ~content = observe_post (fun () -> send_plain ~on_post ~content) in
  let send_blocks ~content ~blocks =
    observe_post (fun () -> send_blocks ~on_post ~content ~blocks) in
  (* Arm the visible receipt only for a terminal answer or an actual file
     result. A matching draft can still be retracted by a confirmed delete. *)
  let pending_reply = ref Connector_laws.No_pending_reply in
  let arm_reply preview = pending_reply := Connector_laws.await_reply preview !pending_reply in
  let confirm_reply answer = pending_reply := Connector_laws.confirm_reply answer !pending_reply in
  let retract_preview () = pending_reply := Connector_laws.retract_preview !pending_reply in
  let report_interrupted_reply () =
    let result = Connector_laws.interrupt_reply !evidence !pending_reply in
    pending_reply := Connector_laws.No_pending_reply;
    match result with
    | Silent -> ()
    | Completed answer -> on_visible_reply ~answer (Ok ())
    | Incomplete reason -> on_visible_reply ~answer:None (Error reason)
  in
  let on_visible_reply ~answer result =
    pending_reply := Connector_laws.No_pending_reply;
    on_visible_reply ~answer
      (Result.map_error (fun _ -> Connector_laws.failure_after !evidence) result)
  in
  let pacing = Pacing.create ?now () in
  let start_pacing = Pacing.create ?now () in
  let stop_pacing = Pacing.create ?now () in
  (* NDT-OK: durable approval timestamps use wall time. Tests can inject
     both the pacing clock and this one. *)
  let now = Option.value now ~default:Unix.gettimeofday in
  (* Slack limits each method independently across messages. Wait_once
     already consumed the REST client's retry, so remember any 429 it
     returned without renewing the deadline on a local refusal. *)
  let with_pause pacing request =
    let remaining = Pacing.remaining pacing in
    if remaining > 0. then
      Error (Slack_chat_stream.Rate_limited { retry_after_sec = Some remaining })
    else
      let result = request () in
      (match result with
       | Error (Slack_chat_stream.Rate_limited { retry_after_sec = Some seconds }) ->
         Pacing.defer pacing ~seconds
       | Ok _ | Error (Rate_limited { retry_after_sec = None }
                       | Not_in_streaming_state | Stopped_by_user
                       | Streaming_mode_mismatch | Rejected _
                       | Server_error _ | Transport _) -> ());
      result
  in
  (* A replacement can deliver the full answer while the original draft
     remains on Slack. Keep its deletion failure separate from primary
     delivery until the adapter knows whether the answer is complete. *)
  let cleanup = ref (Ok ()) in
  let remember_cleanup result = if Result.is_ok !cleanup then cleanup := result in
  (* Each open message needs its own confirmation. A later successful
     close or deletion of the same message resolves the earlier failure. *)
  let unclosed = ref String_map.empty in
  let closed ts = unclosed := String_map.remove ts !unclosed in
  let settle_delivery ?(complete_answer = false) result =
    let cleanup_failed method_name error =
      if complete_answer then (
        on_send_result (Ok ());
        let disposition = match Slack_rest_client.send_effect error with
          | Not_sent -> "not sent"
          | Refused _ -> "refused"
          | Maybe_sent -> "unconfirmed"
        in
        Log.Keeper.warn ~keeper_name
          "keeper_chat_slack: answer delivered, cleanup %s %s" method_name disposition)
      else on_send_result (Error error)
    in
    match result with
    | Error _ as failure -> on_send_result failure
    | Ok () ->
      (match !cleanup, String_map.choose_opt !unclosed with
       | Error error, _ -> cleanup_failed "chat.delete" error
       | Ok (), Some (_, error) -> cleanup_failed "chat.stopStream" error
       | Ok (), None -> on_send_result (Ok ()))
  in
  (* Before the POST the stream can still be stopped by protected cleanup.
     During a request or a 429 wait, cancellation can bypass the result.
     Keep the POST state until the call returns. *)
  let pending_stop_post = ref None in
  let last_activity_status = ref None in
  let stream_transport =
    Option.map (fun make ->
        let on_stop_post state =
          pending_stop_post := Some state;
          on_post state
        in
        let transport = make ~on_post ~on_stop_post in
        let start_stream ~chunks =
          with_pause start_pacing (fun () -> transport.Keeper_chat_slack_stream.start_stream ~chunks)
        and append_stream ~ts ~chunks =
          with_pause pacing (fun () -> transport.Keeper_chat_slack_stream.append_stream ~ts ~chunks)
        and stop_stream ~wait ~ts ~chunks ~blocks ~session_status =
          let result =
            with_pause stop_pacing (fun () ->
              Slack_session_turn.stop session_turn ~requested:session_status (fun ~status ->
                let result =
                  transport.Keeper_chat_slack_stream.stop_stream ~wait ~ts ~chunks ~blocks ~session_status:status
                in
                Result.iter (fun () -> last_activity_status := Some status) result;
                result))
          in
          pending_stop_post := None;
          (match result with
           | Ok () -> closed ts
           | Error error ->
             match Keeper_chat_slack_stream.stream_refusal error with
             | Keeper_chat_slack_stream.Ended_by_slack -> closed ts
             | Keeper_chat_slack_stream.Method_paused | Keeper_chat_slack_stream.Applied_nothing | Keeper_chat_slack_stream.Stop_delivery _ | Keeper_chat_slack_stream.Maybe_applied _ ->
               unclosed := String_map.add ts (Keeper_chat_slack_post.error_of_stream error) !unclosed);
          result
        and delete_stream ~ts =
          let result = transport.Keeper_chat_slack_stream.delete_stream ~ts in
          Result.iter (fun () -> closed ts) result;
          remember_cleanup result;
          result
        in
        { Keeper_chat_slack_stream.start_stream; append_stream; stop_stream; delete_stream })
      stream_transport
  in
  let tool_trail = ref (Keeper_chat_tool_trail.for_channel ()) in
  let cards = ref (Keeper_chat_slack_cards.create ()) in
  let initial_stream =
    match stream_transport with
    | Some _ -> Keeper_chat_slack_stream.Not_started
    | None -> Keeper_chat_slack_stream.Unavailable
  in
  let stream = ref initial_stream in
  let stream_mentionable = ref mentionable in
  let current_mentions () = Keeper_chat_slack_post.merge_mentionable mentionable (extra_mentionable ()) in
  (* The stream messages this run ended before the one it writes to now: past
     50 cards, or when Slack ended one. Newest first. *)
  let earlier_streams = ref [] in
  (* Card ids from a stream deleted to remove pre-tool narration or diverged
     text; carried onto the replacement stream so no card is lost. *)
  let recarry_card_ids = ref [] in
  (* The cards whose latest state Slack has not taken, because the append
     that carried it failed. The next call on their message carries them. *)
  let unsent = ref [] in
  let draft = ref Keeper_chat_reply_draft.empty in
  let acc_blocks = ref [] in
  let private_refs = ref [] in
  let protect token = if reviewing then private_refs := token :: !private_refs in
  let acc_media = ref Reply_media.empty in
  let media_error = ref None in
  let remember_media_error error =
    if Option.is_none !media_error then media_error := Some error
  in
  (* Files that only supplement a text. The channel hears which are missing,
     and the first failure counts only when it cannot be told. *)
  let left_out = ref Left_out.empty in
  let untold_error = ref None in
  let remember_file_error ~required error =
    if required then remember_media_error error
    else if Option.is_none !untold_error then untold_error := Some error
  in
  let drop_pending_media ~because =
    let count = Reply_media.count !acc_media in
    if count > 0 then
      Log.Keeper.info "keeper_chat_slack: %s drops %d reply files: %s" keeper_name count because;
    acc_media := Reply_media.empty;
    media_error := None
  in
  let resolve_file ~token load =
    protect token;
    let resolution = match base_path with
      | None -> Reply_media.Unavailable "reply attachment store unavailable"
      | Some base_path -> load ~base_path in
    acc_media := Reply_media.collect !acc_media ~token resolution
  in
  let attachment ~title token =
    resolve_file ~token (fun ~base_path ->
      Reply_media.reply_attachment ~batch:!acc_media ~base_path ~keeper_name ~title token)
  in
  let queue_media_url ~url ~title ~external_block =
    match Reply_media.extract_local_media_token_from_url ?base_url url with
    | Some token -> attachment ~title token
    | None ->
      Option.iter (fun block -> acc_blocks := add_block !acc_blocks block)
        (external_block ())
  in
  let flush_pending_media ~(prepared : Reply_media.preparation Lazy.t) ~refusals
      ~required ~preview ~before_send =
    let module Upload = Connector_upload in
    let record report =
      arm_reply preview;
      evidence := Upload.record_visibility !evidence report;
      on_upload report
    in
    List.iter (fun reason ->
      remember_file_error ~required (Keeper_chat_slack_post.Other reason);
      left_out := Left_out.unread !left_out;
      record (Upload.refused Slack ~required)) refusals;
    let items =
      match Lazy.force prepared with
      | Ok ready -> ready
      | Error failure ->
        remember_file_error ~required (Keeper_chat_slack_post.Other failure.detail);
        Upload.unprepared_slack ~required ~count:failure.count
        |> List.iter (fun (report : Upload.t) ->
          record report;
          left_out := Left_out.files !left_out report.status ~count:report.count);
        []
      | exception exn ->
        let backtrace = Printexc.get_raw_backtrace () in
        Eio.Cancel.protect (fun () ->
          Upload.unprepared_slack ~required ~count:(Reply_media.count !acc_media)
          |> List.iter record);
        Printexc.raise_with_backtrace exn backtrace
    in
    acc_media := Reply_media.empty;
    let spec (item : Reply_media.item) : Slack_rest_client.upload_file_spec =
      { filename = item.filename; title = item.title
      ; content_type = item.content_type; bytes = item.bytes }
    in
    let interrupted ~in_flight = function
      | Connector_laws.Upload_refused _ -> record (Upload.refused Slack ~required)
      | Upload_batch (first, rest) ->
        record (Upload.interrupted Slack ~required ~files:(first, rest) ~in_flight)
    in
    let send in_flight = function
      | Connector_laws.Upload_refused (file, error) ->
        (file, []), Error (Slack_rest_client.Staging_failed error)
      | Upload_batch (first, rest) ->
        let outcome =
          match upload_files with
          | None -> Error (Slack_rest_client.Staging_failed (Keeper_chat_slack_post.Other "upload transport unavailable"))
          | Some share ->
            share ~on_sharing:(set_flight in_flight) (first :: rest)
        in
        (first, rest), outcome
    in
    let rec dispatch uploaded = function
      | [] -> uploaded
      | group :: rest ->
        let in_flight = ref false in
        match send in_flight group with
        | files, outcome ->
          let report = Upload.slack ~required ~files outcome in
          record report;
          left_out := Left_out.files !left_out report.status ~count:report.count;
          (match outcome with
           | Ok _ -> dispatch true rest
           | Error (Slack_rest_client.Staging_failed error | Sharing_failed error) ->
             Log.Keeper.warn "keeper_chat_slack: file delivery failed (%s)"
               (Format.asprintf "%a" Keeper_chat_slack_post.pp_error error);
             remember_file_error ~required error;
             dispatch uploaded rest)
        | exception exn ->
          let backtrace = Printexc.get_raw_backtrace () in
          Eio.Cancel.protect (fun () ->
            interrupted ~in_flight:!in_flight group;
            List.iter (interrupted ~in_flight:false) rest);
          Printexc.raise_with_backtrace exn backtrace
    in
    let groups = List.map spec items |> Slack_rest_client.upload_groups in
    match before_send () with
    | () -> dispatch false groups
    | exception exn ->
      let backtrace = Printexc.get_raw_backtrace () in
      Eio.Cancel.protect (fun () -> List.iter (interrupted ~in_flight:false) groups);
      Printexc.raise_with_backtrace exn backtrace
  in
  let ownership = ref (Keeper_chat_response_ownership.create ()) in
  let awaiting_approval = ref false in
  let open_approvals = ref [] in
  let approval_messages : Keeper_chat_slack_approval.posted_approval String_map.t ref =
    ref String_map.empty
  in
  let registered_approval_ids : string list ref = ref [] in
  (* A button answers only its own question. Posting it or editing a
     previous card can suspend while another question is answered. Keep
     the card until its settlement event, but title only live questions. *)
  let approval_phase () =
    let receipt (approval_id, tool_call_id) =
      if approval_pending ~tool_call_id ~approval_id then
        Some (String_map.mem approval_id !approval_messages)
      else None
    in
    match Connector_laws.approval_hint_for (List.filter_map receipt !open_approvals) with
    | None -> None
    | Some On_dashboard -> Some Keeper_chat_slack_stream.Plan_awaiting_dashboard_approval
    | Some On_cards -> Some Keeper_chat_slack_stream.Plan_awaiting_approval
  in
  let owns_card_update = function
    | Some { Slack_tool_approval.settlement = Settled_via_slack _; _ } -> false
    | Some { Slack_tool_approval.settlement = Open | Timed_out_pending_late _; _ } -> true
    (* A gateway that claimed a stale question may already have consumed
       the prompt. Only transports without a registry still own such a card. *)
    | None -> Option.is_none approval_context
  in
  let update_posted_approval ~ts ~tool_call_name ~outcome_label ~actor =
    match update_approval with
    | None -> ()
    | Some update ->
      let blocks =
        Slack_tool_approval.settled_blocks ~tool_call_name ~outcome_label ~actor
      in
      let content =
        Slack_tool_approval.settled_fallback_text ~tool_call_name ~outcome_label
          ~actor
      in
      (match update ~ts ~content ~blocks with
       | Ok () -> ()
       | Error error ->
         Log.Keeper.warn
           "keeper_chat_slack: approval message chat.update failed ts=%s: %s" ts
           (Format.asprintf "%a" Keeper_chat_slack_post.pp_error error))
  in
  (* Retire every local control before the first chat.update can suspend.
     Only the optional visual updates are left to perform on the wire. *)
  let retire_approval_messages ~outcome_label =
    let pending = String_map.bindings !approval_messages in
    approval_messages := String_map.empty;
    open_approvals := [];
    let to_update = List.filter_map (fun (approval_id, message) ->
        let prompt = match approval_context with
          | None -> None
          | Some _ -> Slack_tool_approval.take_prompt ~approval_id
        in
        if owns_card_update prompt then Some message else None) pending
    in
    (match approval_context with
     | Some _ -> List.iter (fun approval_id ->
         Slack_tool_approval.remove_prompt ~approval_id) !registered_approval_ids
     | None -> ());
    registered_approval_ids := [];
    fun () ->
      List.iter (fun { Keeper_chat_slack_approval.ts; tool_call_name } ->
        update_posted_approval ~ts ~tool_call_name ~outcome_label ~actor:None) to_update
  in
  let clear_approval_waits ~outcome_label () =
    awaiting_approval := false;
    retire_approval_messages ~outcome_label ()
  in
  (* The close decision is made at each write, including stream
     replacements, after pacing and under the thread's status lock. *)
  let terminal_session_status () =
    if !awaiting_approval then Keeper_chat_slack_post.Session_suspended else Keeper_chat_slack_post.Session_active
  in
  let activity_error_logged = ref false in
  let update_activity requested =
    let result =
      Slack_session_turn.update session_turn ~previous:!last_activity_status ~requested
        (fun ~status ->
          last_activity_status := Some status;
          match set_activity_status with
          | None -> Ok ()
          | Some set_status -> set_status ~status)
    in
    match result with
    | Ok () -> ()
    | Error error when not !activity_error_logged ->
      activity_error_logged := true;
      Log.Keeper.warn
        "keeper_chat_slack: agent session status update failed: %s"
        (Format.asprintf "%a" Keeper_chat_slack_post.pp_error error)
    | Error _ -> ()
  in
  (* The session stays [processing], and its stop button shown, until the
     turn ends: Slack does not end it when a reply arrives. While a mid-turn
     tool approval is open the session moves to [suspended] and resumes
     [processing] once settled. [setStatus] creates a session it does not
     find, so only a turn that entered [processing] (or [suspended]) moves to
     the terminal status on exit. *)
  let end_activity () =
    match !last_activity_status with
    | Some (Keeper_chat_slack_post.Session_processing | Keeper_chat_slack_post.Session_suspended) ->
      update_activity (terminal_session_status ())
    | Some (Keeper_chat_slack_post.Session_active | Keeper_chat_slack_post.Session_closed) | None -> ()
  in
  let stream_failed ~call error =
    Log.Keeper.warn "keeper_chat_slack: %s failed: %s" call
      (Format.asprintf "%a" Slack_chat_stream.pp_error error)
  in
  let mark_unsent tasks =
    List.iter
      (fun task ->
        if not (List.mem (Keeper_chat_slack_stream.card_id task) !unsent) then unsent := Keeper_chat_slack_stream.card_id task :: !unsent)
      tasks
  in
  let mark_sent tasks =
    unsent :=
      List.filter
        (fun id -> not (List.exists (fun task -> String.equal (Keeper_chat_slack_stream.card_id task) id) tasks))
        !unsent
  in
  (* The cards on a message whose latest state Slack has not taken, oldest
     first. *)
  let unsent_cards card_ids =
    List.filter
      (fun task -> List.mem (Keeper_chat_slack_stream.card_id task) card_ids && List.mem (Keeper_chat_slack_stream.card_id task) !unsent)
      (Keeper_chat_slack_cards.cards !cards)
  in
  let remember_recarry ids =
    List.iter
      (fun id ->
         if not (List.mem id !recarry_card_ids) then
           recarry_card_ids := id :: !recarry_card_ids)
      ids
  in
  let rec drop_n n xs =
    if n <= 0 then xs
    else
      match xs with
      | [] -> []
      | _ :: rest -> drop_n (n - 1) rest
  in
  (* Cards to carry onto a fresh replacement stream after deleting a stream
     that held pre-tool narration or diverged text. Preserves chronological
     order from {!Keeper_chat_slack_cards.cards} and stays within Slack's
     50-card limit by keeping all open cards plus the newest closed cards. *)
  let cards_for_fresh_stream ~also =
    let open_now = Keeper_chat_slack_cards.open_cards !cards in
    let open_ids = List.map Keeper_chat_slack_stream.card_id open_now in
    let want_closed_id id =
      (List.mem id !recarry_card_ids
       || List.exists (fun task -> String.equal (Keeper_chat_slack_stream.card_id task) id) also)
      && not (List.mem id open_ids)
    in
    let all_cards = Keeper_chat_slack_cards.cards !cards in
    let closed_recarried =
      List.filter
        (fun task -> not (Keeper_chat_slack_stream.card_is_open task) && want_closed_id (Keeper_chat_slack_stream.card_id task))
        all_cards
    in
    let max_closed = max 0 (Keeper_chat_slack_stream.max_cards_per_message - List.length open_now) in
    let kept_closed_ids =
      let drop = max 0 (List.length closed_recarried - max_closed) in
      drop_n drop closed_recarried |> List.map Keeper_chat_slack_stream.card_id
    in
    List.filter
      (fun task ->
         let id = Keeper_chat_slack_stream.card_id task in
         List.mem id open_ids || List.mem id kept_closed_ids)
      all_cards
  in
  (* Keep the stream available to [close_interrupted] while its stop is
     waiting for a session write or authorization. Once the POST starts,
     an interrupted discard must not repeat a possibly applied stop or
     bypass Retry-After. A returned refusal still proceeds to deletion. *)
  let stop_before_delete transport ~ts ~session_status ~next =
    match
      transport.Keeper_chat_slack_stream.stop_stream ~wait:Slack_chat_stream.Wait_once ~ts ~chunks:[]
        ~blocks:[] ~session_status
    with
    | result ->
      stream := next;
      Result.iter_error (stream_failed ~call:"chat.stopStream") result
    | exception exn when Option.is_some !pending_stop_post ->
      stream := next;
      raise exn
  in
  (* Retire the current stream before showing the next response or tool
     cards. Only an acknowledged deletion rules out a surviving copy.
     Keep the session [processing] and carry cards to the replacement. *)
  let discard_stream_for_replacement () =
    Pacing.restart pacing;
    let not_deleted text_state failure =
      let retain wire before_append error =
        stream := Keeper_chat_slack_stream.Unconfirmed_preview { response = None; wire; before_append; error }
      in
      match text_state with
      | Keeper_chat_slack_stream.No_text -> ()
      | Keeper_chat_slack_stream.Streaming_text { wire; _ } -> retain wire None failure
      | Keeper_chat_slack_stream.Text_uncertain { wire; confirmed; error; _ } -> retain wire confirmed error
    in
    let discard transport ts text_state =
      stop_before_delete transport ~ts ~session_status:Keeper_chat_slack_post.Session_processing ~next:Keeper_chat_slack_stream.Not_started;
      match transport.Keeper_chat_slack_stream.delete_stream ~ts with
      | Ok () -> retract_preview ()
      | Error error ->
        not_deleted text_state error;
        Log.Keeper.warn
          "keeper_chat_slack: chat.delete of replaced stream %s failed: %s" ts
          (Format.asprintf "%a" Keeper_chat_slack_post.pp_error error)
    in
    match stream_transport, !stream with
    | Some transport, Keeper_chat_slack_stream.Open { Keeper_chat_slack_stream.ts; card_ids; text_state; _ } ->
      remember_recarry card_ids;
      discard transport ts text_state
    | Some transport, Keeper_chat_slack_stream.Stopped_by_user { ts; text_state; _ } -> discard transport ts text_state
    | Some _, Keeper_chat_slack_stream.Unconfirmed_preview preview ->
      stream := Keeper_chat_slack_stream.Unconfirmed_preview { preview with response = None }
    | None, _
    | Some _, (Keeper_chat_slack_stream.Not_started | Keeper_chat_slack_stream.Finished | Keeper_chat_slack_stream.Unavailable) -> ()
  in
  (* Emit a live [Plan_update] chunk on an open [Task_display_plan] stream
     when its phase changes (e.g. entering or leaving tool approval wait). *)
  let emit_plan_update phase =
    match stream_transport, !stream with
    | Some transport, Keeper_chat_slack_stream.Open st ->
      if st.Keeper_chat_slack_stream.has_plan && st.Keeper_chat_slack_stream.plan_phase <> Some phase then
        (match
           transport.Keeper_chat_slack_stream.append_stream ~ts:st.Keeper_chat_slack_stream.ts
             ~chunks:[ Slack_chat_stream.Plan_update { title = Keeper_chat_slack_stream.plan_title phase } ]
         with
         | Ok () -> stream := Keeper_chat_slack_stream.Open { st with Keeper_chat_slack_stream.plan_phase = Some phase }
         | Error Slack_chat_stream.Stopped_by_user ->
           stream :=
             Keeper_chat_slack_stream.Stopped_by_user
               { ts = st.Keeper_chat_slack_stream.ts
               ; has_plan = st.Keeper_chat_slack_stream.has_plan
               ; plan_phase = st.Keeper_chat_slack_stream.plan_phase
               ; text_state = st.Keeper_chat_slack_stream.text_state
               }
         | Error
             (( Slack_chat_stream.Not_in_streaming_state
              | Slack_chat_stream.Streaming_mode_mismatch
              | Slack_chat_stream.Rate_limited _
              | Slack_chat_stream.Rejected _
              | Slack_chat_stream.Server_error _
              | Slack_chat_stream.Transport _ ) as error) ->
           stream_failed ~call:"chat.appendStream" error)
    | None, _
    | Some _, (Keeper_chat_slack_stream.Not_started | Keeper_chat_slack_stream.Finished | Keeper_chat_slack_stream.Unavailable | Keeper_chat_slack_stream.Unconfirmed_preview _ | Keeper_chat_slack_stream.Stopped_by_user _) -> ()
  in
  (* A new stream carries every card still open, then [also] (or chronologically
     ordered recarried + open cards after a narration replacement). With none
     there is nothing to start. *)
  let start_with_cards transport ~also =
    let carried =
      match !recarry_card_ids with
      | [] -> Keeper_chat_slack_cards.open_cards !cards @ also
      | _ :: _ -> cards_for_fresh_stream ~also
    in
    match carried with
    | [] -> stream := Keeper_chat_slack_stream.Not_started
    | carried ->
      let phase = Option.value (approval_phase ())
          ~default:(if !awaiting_approval then Keeper_chat_slack_stream.Plan_awaiting_approval else Keeper_chat_slack_stream.Plan_working) in
      let chunks =
        Slack_chat_stream.Plan_update { title = Keeper_chat_slack_stream.plan_title phase }
        :: Keeper_chat_slack_stream.task_chunks carried
      in
      (match transport.Keeper_chat_slack_stream.start_stream ~chunks with
       | Ok ts ->
         recarry_card_ids := [];
         mark_sent carried;
         stream :=
           Keeper_chat_slack_stream.Open
             { ts
             ; Keeper_chat_slack_stream.card_ids = List.map Keeper_chat_slack_stream.card_id carried
             ; Keeper_chat_slack_stream.has_plan = true
             ; Keeper_chat_slack_stream.plan_phase = Some phase
             ; Keeper_chat_slack_stream.text_state = Keeper_chat_slack_stream.No_text
             }
       | Error error ->
         (* A start Slack may have applied is not sent again: a second
            stream message would repeat the first. *)
         stream_failed ~call:"chat.startStream" error;
         stream := Keeper_chat_slack_stream.Unavailable)
  in
  (* Bring the cards [changed] onto Slack. A card closed on an earlier
     message stays there; a card still open was written again on this one. *)
  let show_cards changed =
    match stream_transport, changed with
    | None, _ | Some _, [] -> ()
    | Some transport, _ :: _ ->
      (match !stream with
       | Keeper_chat_slack_stream.Unavailable | Keeper_chat_slack_stream.Unconfirmed_preview _ | Keeper_chat_slack_stream.Finished | Keeper_chat_slack_stream.Stopped_by_user _ ->
         (* The person stopped the stream: masc writes no more cards on it
            (RFC §3.3). *)
         ()
       | Keeper_chat_slack_stream.Not_started ->
         if List.exists Keeper_chat_slack_stream.card_is_open changed then start_with_cards transport ~also:[]
       | Keeper_chat_slack_stream.Open st ->
         let ts = st.Keeper_chat_slack_stream.ts and card_ids = st.Keeper_chat_slack_stream.card_ids in
         let on_message task = List.mem (Keeper_chat_slack_stream.card_id task) card_ids in
         let shown =
           List.filter (fun task -> on_message task || Keeper_chat_slack_stream.card_is_open task) changed
         in
         let added =
           List.filter (fun task -> not (on_message task)) shown
           |> List.map Keeper_chat_slack_stream.card_id
         in
         if shown = [] then ()
         else if List.length card_ids + List.length added > Keeper_chat_slack_stream.max_cards_per_message
         then begin
           (* Slack would drop the card past its limit: this message ends,
              with its cards as they now are, and a new one carries the open
              cards on. Keep the session [suspended] while an approval is
              pending, otherwise [processing]. *)
           mark_unsent (List.filter on_message shown);
           let held = unsent_cards card_ids in
           let rollover_status =
             if !open_approvals <> [] || !awaiting_approval then
               Keeper_chat_slack_post.Session_suspended
             else Keeper_chat_slack_post.Session_processing
           in
           let roll_over ~also =
             earlier_streams := ts :: !earlier_streams;
             start_with_cards transport ~also
           in
           match
             transport.Keeper_chat_slack_stream.stop_stream ~wait:Slack_chat_stream.Wait_once ~ts
               ~chunks:(Keeper_chat_slack_stream.task_chunks held) ~blocks:[]
               ~session_status:rollover_status
           with
           | Ok () ->
             mark_sent held;
             roll_over ~also:[]
           | Error Slack_chat_stream.Stopped_by_user ->
             stream :=
               Keeper_chat_slack_stream.Stopped_by_user
                 { ts
                 ; has_plan = st.Keeper_chat_slack_stream.has_plan
                 ; plan_phase = st.Keeper_chat_slack_stream.plan_phase
                 ; text_state = st.Keeper_chat_slack_stream.text_state
                 }
           | Error ((Slack_chat_stream.Not_in_streaming_state
                    | Slack_chat_stream.Rate_limited _) as error) ->
             stream_failed ~call:"chat.stopStream" error;
             roll_over ~also:(Keeper_chat_slack_stream.closed_cards held)
           | Error
               (( Slack_chat_stream.Streaming_mode_mismatch
                | Slack_chat_stream.Rejected _ ) as error) ->
             (* Slack took none of it: a stop with no card still ends the
                message, which would show streaming until Slack ends it. *)
             stream_failed ~call:"chat.stopStream" error;
             (match
                transport.Keeper_chat_slack_stream.stop_stream ~wait:Slack_chat_stream.Return_at_once ~ts
                  ~chunks:[] ~blocks:[] ~session_status:rollover_status
              with
              | Ok () -> ()
              | Error error -> stream_failed ~call:"chat.stopStream" error);
             roll_over ~also:(Keeper_chat_slack_stream.closed_cards held)
           | Error
               ((Slack_chat_stream.Server_error _ | Slack_chat_stream.Transport _) as
                error) ->
             (* The closed cards may or may not be on the ended message; a
                card shown complete twice is better than one left running. *)
             stream_failed ~call:"chat.stopStream" error;
             roll_over ~also:(Keeper_chat_slack_stream.closed_cards held)
         end
         else
           let plan_chunks, next_plan_phase =
             if st.Keeper_chat_slack_stream.has_plan
                && List.exists Keeper_chat_slack_stream.card_is_open shown
                && st.Keeper_chat_slack_stream.plan_phase <> Some Keeper_chat_slack_stream.Plan_working
                && !open_approvals = []
             then
               ( [ Slack_chat_stream.Plan_update { title = Keeper_chat_slack_stream.plan_title Keeper_chat_slack_stream.Plan_working } ]
               , Some Keeper_chat_slack_stream.Plan_working )
             else ([], st.Keeper_chat_slack_stream.plan_phase)
           in
           match
             transport.Keeper_chat_slack_stream.append_stream ~ts ~chunks:(plan_chunks @ Keeper_chat_slack_stream.task_chunks shown)
           with
           | Ok () ->
             mark_sent shown;
             stream :=
               Keeper_chat_slack_stream.Open
                 { st with
                   Keeper_chat_slack_stream.card_ids = card_ids @ added
                 ; plan_phase = next_plan_phase
                 }
           | Error Slack_chat_stream.Not_in_streaming_state ->
             (* Slack ends a stream 10 minutes after it starts. A card that
                closed without Slack taking it goes on the new message too:
                the ended one shows it as Slack left it. *)
             mark_unsent shown;
             earlier_streams := ts :: !earlier_streams;
             start_with_cards transport
               ~also:(Keeper_chat_slack_stream.closed_cards (unsent_cards (card_ids @ added)))
           | Error Slack_chat_stream.Stopped_by_user ->
             stream :=
               Keeper_chat_slack_stream.Stopped_by_user
                 { ts
                 ; has_plan = st.Keeper_chat_slack_stream.has_plan
                 ; plan_phase = st.Keeper_chat_slack_stream.plan_phase
                 ; text_state = st.Keeper_chat_slack_stream.text_state
                 }
           | Error
               (( Slack_chat_stream.Streaming_mode_mismatch
                | Slack_chat_stream.Rate_limited _
                | Slack_chat_stream.Rejected _
                | Slack_chat_stream.Server_error _
                | Slack_chat_stream.Transport _ ) as error) ->
             (* The message's last call carries these cards again. *)
             stream_failed ~call:"chat.appendStream" error;
             mark_unsent shown;
             stream := Keeper_chat_slack_stream.Open { st with Keeper_chat_slack_stream.card_ids = card_ids @ added })
  in
  (* The first preview and the one after a card stream expires have the
     same delivery semantics. A lost start cannot be appended to or deleted. *)
  let failed_append st ~response ~wire ~confirmed failure =
    stream_failed ~call:"chat.appendStream" failure;
    Pacing.sent pacing;
    match Keeper_chat_slack_stream.stream_refusal failure with
    | Keeper_chat_slack_stream.Maybe_applied error ->
      stream := Keeper_chat_slack_stream.Open { st with Keeper_chat_slack_stream.text_state = Keeper_chat_slack_stream.Text_uncertain { response; wire; confirmed; error } }
    | Keeper_chat_slack_stream.Ended_by_slack | Keeper_chat_slack_stream.Method_paused | Keeper_chat_slack_stream.Applied_nothing | Keeper_chat_slack_stream.Stop_delivery _ -> ()
  in
  let start_preview transport ~response ~wire ~carried ~phase =
    let text = Slack_chat_stream.Markdown_text wire in
    let chunks, plan_phase =
      match carried with
      | [] -> [ text ], None
      | _ :: _ ->
        let phase = Option.value (approval_phase ()) ~default:phase in
        ( Slack_chat_stream.Plan_update { title = Keeper_chat_slack_stream.plan_title phase }
          :: Keeper_chat_slack_stream.task_chunks carried @ [ text ]
        , Some phase )
    in
    match transport.Keeper_chat_slack_stream.start_stream ~chunks with
    | Ok ts ->
      recarry_card_ids := [];
      mark_sent carried;
      Pacing.sent pacing;
      stream :=
        Keeper_chat_slack_stream.Open
          { ts
          ; Keeper_chat_slack_stream.card_ids = List.map Keeper_chat_slack_stream.card_id carried
          ; Keeper_chat_slack_stream.has_plan = Option.is_some plan_phase
          ; plan_phase
          ; Keeper_chat_slack_stream.text_state = Keeper_chat_slack_stream.Streaming_text { response; wire }
          }
    | Error error ->
      stream_failed ~call:"chat.startStream" error;
      stream :=
        (match Keeper_chat_slack_stream.stream_refusal error with
         | Keeper_chat_slack_stream.Maybe_applied error ->
           Keeper_chat_slack_stream.Unconfirmed_preview { response = Some response; wire; before_append = None; error }
         | Keeper_chat_slack_stream.Ended_by_slack | Keeper_chat_slack_stream.Method_paused | Keeper_chat_slack_stream.Applied_nothing | Keeper_chat_slack_stream.Stop_delivery _ -> Keeper_chat_slack_stream.Unavailable)
  in
  (* Check the budget before rendering the growing draft, resolving
     mentions or parsing chart fences. The final write has its own path. *)
  let flush_live_text ~response () =
    match stream_transport, !stream with
    | None, _ | Some _, (Keeper_chat_slack_stream.Unavailable | Keeper_chat_slack_stream.Unconfirmed_preview _ | Keeper_chat_slack_stream.Finished | Keeper_chat_slack_stream.Stopped_by_user _
                          | Keeper_chat_slack_stream.Open { Keeper_chat_slack_stream.text_state = Keeper_chat_slack_stream.Text_uncertain _; _ }) -> ()
    | Some transport, (Keeper_chat_slack_stream.Not_started | Keeper_chat_slack_stream.Open { Keeper_chat_slack_stream.text_state = Keeper_chat_slack_stream.No_text | Keeper_chat_slack_stream.Streaming_text _; _ }) ->
      let method_pacing =
        match !stream with
        | Keeper_chat_slack_stream.Not_started -> start_pacing
        | Keeper_chat_slack_stream.Open _ | Keeper_chat_slack_stream.Finished | Keeper_chat_slack_stream.Unavailable | Keeper_chat_slack_stream.Unconfirmed_preview _ | Keeper_chat_slack_stream.Stopped_by_user _ -> pacing
      in
      match Pacing.plan method_pacing Preview with
      | Merge | Wait _ -> ()
      | Send ->
      let flushable = Keeper_chat_slack_text.without_trailing_space (Keeper_chat_reply_draft.stable_preview !draft) in
      if String.equal flushable "" then ()
      else
        let () =
          if not (Keeper_chat_slack_stream.stream_has_markdown !stream) then stream_mentionable := current_mentions ()
        in
        (* A chart fence streams only once it is whole, and then as a chart
           at the end, not as code. *)
        let drawn = Keeper_chat_slack_text.draw_reply ~open_fence:Hold flushable in
        let preview = Keeper_chat_slack_text.without_trailing_space drawn.text in
        let candidate_wire =
          Keeper_chat_slack_text.markdown_of_text ~allow_subteam:true ~mentionable:!stream_mentionable preview
        in
        (* The limit as [reply_pieces] counts it, every mention escaped: text
           past the answer's first piece would not be its prefix. *)
        if String.equal candidate_wire ""
           || Keeper_chat_slack_text.fallback_chars preview + Keeper_chat_slack_text.fallback_chars drawn.visual_fallback > Keeper_chat_slack_text.slack_post_text_limit
           || Keeper_chat_slack_text.utf8_codepoint_count
                (Keeper_chat_slack_text.markdown_of_text ~allow_subteam:false ~mentionable:[] preview)
              > Slack_limits.markdown_text_chars
        then ()
        else
            match !stream with
            | Keeper_chat_slack_stream.Unavailable | Keeper_chat_slack_stream.Unconfirmed_preview _ | Keeper_chat_slack_stream.Finished | Keeper_chat_slack_stream.Stopped_by_user _ -> ()
            | Keeper_chat_slack_stream.Not_started ->
              let recarried = cards_for_fresh_stream ~also:[] in
              let phase =
                if Keeper_chat_slack_cards.open_cards !cards = [] && !open_approvals = []
                then Keeper_chat_slack_stream.Plan_completed
                else Keeper_chat_slack_stream.Plan_working
              in
              start_preview transport ~response ~wire:candidate_wire ~carried:recarried ~phase
            | Keeper_chat_slack_stream.Open st ->
              (match st.Keeper_chat_slack_stream.text_state with
               | Keeper_chat_slack_stream.Text_uncertain _ -> ()
               | Keeper_chat_slack_stream.No_text ->
                 let plan_chunks, next_plan_phase =
                   if st.Keeper_chat_slack_stream.has_plan
                      && Keeper_chat_slack_cards.open_cards !cards = []
                      && !open_approvals = []
                      && st.Keeper_chat_slack_stream.plan_phase <> Some Keeper_chat_slack_stream.Plan_completed
                   then
                     ( [ Slack_chat_stream.Plan_update
                           { title = Keeper_chat_slack_stream.plan_title Keeper_chat_slack_stream.Plan_completed }
                       ]
                     , Some Keeper_chat_slack_stream.Plan_completed )
                   else ([], st.Keeper_chat_slack_stream.plan_phase)
                 in
                 let chunks =
                   plan_chunks @ [ Slack_chat_stream.Markdown_text candidate_wire ]
                 in
                 (match transport.Keeper_chat_slack_stream.append_stream ~ts:st.Keeper_chat_slack_stream.ts ~chunks with
                  | Ok () ->
                    Pacing.sent pacing;
                    stream :=
                      Keeper_chat_slack_stream.Open
                        { st with
                          Keeper_chat_slack_stream.plan_phase = next_plan_phase
                        ; text_state =
                            Keeper_chat_slack_stream.Streaming_text { response; wire = candidate_wire }
                        }
                  | Error Slack_chat_stream.Stopped_by_user ->
                    stream :=
                      Keeper_chat_slack_stream.Stopped_by_user
                        { ts = st.Keeper_chat_slack_stream.ts
                        ; has_plan = st.Keeper_chat_slack_stream.has_plan
                        ; plan_phase = st.Keeper_chat_slack_stream.plan_phase
                        ; text_state = st.Keeper_chat_slack_stream.text_state
                        }
                  | Error Slack_chat_stream.Not_in_streaming_state ->
                    let carried = Keeper_chat_slack_stream.closed_cards (unsent_cards st.Keeper_chat_slack_stream.card_ids) in
                    earlier_streams := st.Keeper_chat_slack_stream.ts :: !earlier_streams;
                    stream := Keeper_chat_slack_stream.Not_started;
                    start_preview transport ~response ~wire:candidate_wire ~carried
                      ~phase:Keeper_chat_slack_stream.Plan_completed
                  | Error
                      (( Slack_chat_stream.Rate_limited _
                       | Slack_chat_stream.Rejected _
                       | Slack_chat_stream.Streaming_mode_mismatch ) as error) ->
                    stream_failed ~call:"chat.appendStream" error;
                    Pacing.sent pacing
                  | Error
                      (( Slack_chat_stream.Server_error _
                       | Slack_chat_stream.Transport _ ) as error) ->
                    failed_append st ~response ~wire:candidate_wire ~confirmed:None error)
               | Keeper_chat_slack_stream.Streaming_text { response = streamed_response; wire = streamed_wire } ->
                 if not (Keeper_chat_events.same_text_response streamed_response response) then ()
                 else if
                   String.length candidate_wire <= String.length streamed_wire
                   || not (String.starts_with ~prefix:streamed_wire candidate_wire)
                 then ()
                 else
                   let delta =
                     String.sub candidate_wire (String.length streamed_wire)
                       (String.length candidate_wire - String.length streamed_wire)
                   in
                   (match
                      transport.Keeper_chat_slack_stream.append_stream ~ts:st.Keeper_chat_slack_stream.ts
                        ~chunks:[ Slack_chat_stream.Markdown_text delta ]
                    with
                    | Ok () ->
                      Pacing.sent pacing;
                      stream :=
                        Keeper_chat_slack_stream.Open
                          { st with
                            Keeper_chat_slack_stream.text_state =
                              Keeper_chat_slack_stream.Streaming_text { response; wire = candidate_wire }
                          }
                    | Error Slack_chat_stream.Stopped_by_user ->
                      stream :=
                        Keeper_chat_slack_stream.Stopped_by_user
                          { ts = st.Keeper_chat_slack_stream.ts
                          ; has_plan = st.Keeper_chat_slack_stream.has_plan
                          ; plan_phase = st.Keeper_chat_slack_stream.plan_phase
                          ; text_state = st.Keeper_chat_slack_stream.text_state
                          }
                    | Error Slack_chat_stream.Not_in_streaming_state ->
                      remember_recarry st.Keeper_chat_slack_stream.card_ids;
                      stream := Keeper_chat_slack_stream.Not_started;
                      Pacing.restart pacing;
                      (match transport.Keeper_chat_slack_stream.delete_stream ~ts:st.Keeper_chat_slack_stream.ts with
                       | Ok () -> ()
                       | Error error ->
                         (* Slack refused the delta. Only the last acknowledged
                            prefix may remain, owned by its original response. *)
                         stream := Keeper_chat_slack_stream.Unconfirmed_preview
                           { response = Some streamed_response; wire = streamed_wire
                           ; before_append = None; error };
                         Log.Keeper.warn
                           "keeper_chat_slack: chat.delete of expired text stream %s failed: %s"
                           st.Keeper_chat_slack_stream.ts (Format.asprintf "%a" Keeper_chat_slack_post.pp_error error))
                    | Error
                        (( Slack_chat_stream.Rate_limited _
                         | Slack_chat_stream.Rejected _
                         | Slack_chat_stream.Streaming_mode_mismatch ) as error) ->
                      stream_failed ~call:"chat.appendStream" error;
                      Pacing.sent pacing
                    | Error
                        (( Slack_chat_stream.Server_error _
                         | Slack_chat_stream.Transport _ ) as error) ->
                      failed_append st ~response ~wire:candidate_wire ~confirmed:(Some streamed_wire) error))
  in
  let current_stream () =
    match !stream with
    | Keeper_chat_slack_stream.Open { Keeper_chat_slack_stream.ts; card_ids; _ } -> Some (ts, card_ids)
    | Keeper_chat_slack_stream.Stopped_by_user { ts; _ } ->
      (* No card goes on a stream the person stopped. *)
      Some (ts, [])
    | Keeper_chat_slack_stream.Not_started | Keeper_chat_slack_stream.Finished | Keeper_chat_slack_stream.Unavailable | Keeper_chat_slack_stream.Unconfirmed_preview _ -> None
  in
  (* The run leaves no message: every stream message it made goes. Each
     failure is logged; the first settles the run. *)
  let discard_streams () =
    recarry_card_ids := [];
    Pacing.restart pacing;
    match stream_transport with
    | None -> Ok ()
    | Some transport ->
      let current =
        match current_stream () with
        | Some (ts, _) ->
          (* Slack refuses to delete a message that is still streaming
             ([cant_delete_message]) and deletes it once the stream stops,
             right after (RFC §6). The messages before it were stopped when
             the run moved on from them. *)
          stop_before_delete transport ~ts ~session_status:(terminal_session_status ())
            ~next:Keeper_chat_slack_stream.Finished;
          [ ts ]
        | None -> []
      in
      let messages = List.rev_append !earlier_streams current in
      earlier_streams := [];
      List.fold_left
        (fun settled ts ->
          match transport.Keeper_chat_slack_stream.delete_stream ~ts with
          | Ok () -> settled
          | Error error ->
            Log.Keeper.warn "keeper_chat_slack: chat.delete of stream %s failed: %s" ts
              (Format.asprintf "%a" Keeper_chat_slack_post.pp_error error);
            (match settled with
             | Ok () -> Error error
             | Error _ -> settled))
        (Ok ()) messages
  in
  (* The run's last call on its stream: [chunks] end it, after the cards
     whose latest state Slack has not taken, with [blocks] under them. *)
  let finish_stream transport ~ts ~card_ids ~chunks ~blocks =
    let held = Keeper_chat_slack_stream.task_chunks (unsent_cards card_ids) in
    let final_status = terminal_session_status () in
    let end_with chunks =
      match
        transport.Keeper_chat_slack_stream.stop_stream ~wait:Slack_chat_stream.Return_at_once ~ts
          ~chunks ~blocks:[] ~session_status:final_status
      with
      | Ok () -> stream := Keeper_chat_slack_stream.Finished
      | Error error -> stream_failed ~call:"chat.stopStream" error
    in
    match
      observe_stream ~chunks ~blocks (fun () ->
        transport.Keeper_chat_slack_stream.stop_stream ~wait:Slack_chat_stream.Wait_once ~ts
          ~chunks:(held @ chunks) ~blocks ~session_status:final_status)
    with
    | Ok () ->
      stream := Keeper_chat_slack_stream.Finished;
      Keeper_chat_slack_stream.Ended_as_asked
    | Error error ->
      stream_failed ~call:"chat.stopStream" error;
      (match Keeper_chat_slack_stream.stream_refusal error with
       | Keeper_chat_slack_stream.Ended_by_slack ->
         stream := Keeper_chat_slack_stream.Finished;
         Keeper_chat_slack_stream.Refused
       | Keeper_chat_slack_stream.Method_paused -> Keeper_chat_slack_stream.Refused
       | Keeper_chat_slack_stream.Applied_nothing ->
         (* What the call carried goes out another way. The stream still
            ends, with its cards as they now are, or it would show streaming
            until Slack ends it. *)
         end_with held;
         Keeper_chat_slack_stream.Refused
       | Keeper_chat_slack_stream.Stop_delivery error ->
         (* A complete text survives a refused feedback block. A draft
            stays provisional until the last piece has been confirmed. *)
         let withdraw preview =
           (match discard_streams () with
            | Ok () -> retract_preview ()
            | Error _ -> remember preview);
           Keeper_chat_slack_stream.Withdrawn error
         in
         (match !pending_reply with
          | Confirmed_reply _ -> end_with []; Keeper_chat_slack_stream.Failed error
          | Awaiting_reply preview -> withdraw preview
          | No_pending_reply -> withdraw No_evidence)
       | Keeper_chat_slack_stream.Maybe_applied error -> Keeper_chat_slack_stream.Failed error)
  in
  let post_piece ~mentionable ~event_blocks piece =
    let content = Keeper_chat_slack_text.accessible_reply piece in
    let blocks =
      Keeper_chat_slack_blocks.final_message_blocks ~base_url ~expand_images ~allow_subteam ~mentionable
        ~content:piece ~event_blocks
    in
    match send_blocks ~content ~blocks with
    | Error error
      when reviewing && event_blocks = [] && content <> "" && Slack_rest_client.refused_blocks error ->
      (* The text contains every cell and point. An event block has no
         equivalent here. [send_plain] checks the live grant again. *)
      send_plain ~content
    | (Ok () | Error _) as result -> result
  in
  let terminal_plan_chunks ~has_plan ~plan_phase ~target_phase =
    if has_plan && plan_phase <> Some target_phase then
      [ Slack_chat_stream.Plan_update { title = Keeper_chat_slack_stream.plan_title target_phase } ]
    else []
  in
  (* A successful terminal start leaves a real stream until stop succeeds.
     Keep its identity while the final stop is pending, even for cards alone. *)
  let opened_terminal ~ts ~plan_phase ~wire recarried =
    recarry_card_ids := [];
    mark_sent recarried;
    let text_state =
      if wire = "" then Keeper_chat_slack_stream.No_text
      else Keeper_chat_slack_stream.Streaming_text { response = Keeper_chat_events.Server_text; wire } in
    stream := Keeper_chat_slack_stream.Open { ts; Keeper_chat_slack_stream.card_ids = List.map Keeper_chat_slack_stream.card_id recarried
                   ; Keeper_chat_slack_stream.has_plan = Option.is_some plan_phase; plan_phase; text_state }
  in
  (* What the plan says once the turn's last message is out. *)
  let terminal_plan_phase () =
    if !awaiting_approval then Keeper_chat_slack_stream.Plan_awaiting_approval else Keeper_chat_slack_stream.Plan_completed
  in
  (* A reply with no text: a status, or the links and media the turn made. *)
  let deliver_blocks ~blocks =
    if Keeper_chat_slack_stream.stream_has_markdown !stream then discard_stream_for_replacement ();
    let target_phase = terminal_plan_phase () in
    match stream_transport, !stream with
    | Some transport, Keeper_chat_slack_stream.Open { Keeper_chat_slack_stream.ts; card_ids; has_plan; plan_phase; Keeper_chat_slack_stream.text_state = _ } ->
      let chunks = terminal_plan_chunks ~has_plan ~plan_phase ~target_phase in
      (match finish_stream transport ~ts ~card_ids ~chunks ~blocks with
       | Keeper_chat_slack_stream.Ended_as_asked -> Ok ()
       | Keeper_chat_slack_stream.Refused -> send_blocks ~content:"" ~blocks
       | Keeper_chat_slack_stream.Withdrawn error | Keeper_chat_slack_stream.Failed error -> Error error)
    | Some transport, Keeper_chat_slack_stream.Stopped_by_user { ts; has_plan; plan_phase; text_state = _ } ->
      let chunks = terminal_plan_chunks ~has_plan ~plan_phase ~target_phase in
      (match finish_stream transport ~ts ~card_ids:[] ~chunks ~blocks with
       | Keeper_chat_slack_stream.Ended_as_asked -> Ok ()
       | Keeper_chat_slack_stream.Refused -> send_blocks ~content:"" ~blocks
       | Keeper_chat_slack_stream.Withdrawn error | Keeper_chat_slack_stream.Failed error -> Error error)
    | Some transport, Keeper_chat_slack_stream.Not_started ->
      (match cards_for_fresh_stream ~also:[] with
       | [] -> send_blocks ~content:"" ~blocks
       | recarried ->
         let start_chunks =
           Slack_chat_stream.Plan_update { title = Keeper_chat_slack_stream.plan_title target_phase }
           :: Keeper_chat_slack_stream.task_chunks recarried
         in
         (match transport.Keeper_chat_slack_stream.start_stream ~chunks:start_chunks with
          | Ok ts ->
            opened_terminal ~ts ~plan_phase:(Some target_phase) ~wire:"" recarried;
            (match finish_stream transport ~ts ~card_ids:[] ~chunks:[] ~blocks with
             | Keeper_chat_slack_stream.Ended_as_asked -> Ok ()
             | Keeper_chat_slack_stream.Refused -> send_blocks ~content:"" ~blocks
             | Keeper_chat_slack_stream.Withdrawn error | Keeper_chat_slack_stream.Failed error -> Error error)
          | Error error ->
            stream_failed ~call:"chat.startStream" error;
            send_blocks ~content:"" ~blocks))
    | None, _ | Some _, (Keeper_chat_slack_stream.Finished | Keeper_chat_slack_stream.Unavailable | Keeper_chat_slack_stream.Unconfirmed_preview _) ->
      send_blocks ~content:"" ~blocks
  in
  (* [feedback] goes under the answer's last piece. *)
  let deliver_reply ~reply ~event_blocks ~feedback ~answer ~selected ~upload =
    match Keeper_chat_slack_pieces.reply_pieces ~expand_images ~reserved:(List.length event_blocks + List.length feedback) reply with
    | [] ->
      upload Connector_laws.No_evidence;
      deliver_blocks ~blocks:event_blocks
    | head :: rest ->
      let preview_mentions = !stream_mentionable in
      let selected_preview =
        match Keeper_chat_slack_stream.stream_response !stream with
        | Some owner -> Option.exists (Keeper_chat_events.same_text_response owner) selected
        | None -> false
      in
      let turn_mentionable = if selected_preview then preview_mentions else current_mentions () in
      let head_feedback =
        match rest with
        | [] -> feedback
        | _ :: _ -> []
      in
      let media = Keeper_chat_slack_blocks.media_blocks_of_text ?base_url ~expand_images head in
      let block_budget =
        Keeper_chat_slack_blocks.slack_max_blocks - List.length media - List.length event_blocks - List.length head_feedback - 1
      in
      let drawn = Keeper_chat_slack_text.draw_reply ~block_budget ~open_fence:Keep head in
      (* Moving a trailing table into a separate block leaves its paragraph
         separator behind. Match the preview so the separator cannot turn
         a refused block into a retry of already delivered answer text. *)
      let prose =
        match drawn.visuals with
        | [] -> drawn.text
        | _ :: _ -> Keeper_chat_slack_text.without_trailing_space drawn.text
      in
      let render mentionable = Keeper_chat_slack_text.markdown_wire ~allow_subteam ~mentionable prose in
      let target_wire = render turn_mentionable in
      (* A surviving preview may have escaped different people. Its original
         roster is evidence for comparison only. A replacement uses its own. *)
      let same_wire wire =
        Keeper_chat_slack_stream.same_preview_wire ~target_wire wire
        || (not (List.equal String.equal turn_mentionable preview_mentions)
            && Keeper_chat_slack_stream.same_preview_wire ~target_wire:(render preview_mentions) wire)
      in
      let preview =
        Connector_laws.plan_preview selected_preview
          (Keeper_chat_slack_stream.preview_observation !stream ~target_wire ~same_wire)
      in
      upload preview.on_upload;
      let blocks = media @ drawn.visuals @ event_blocks in
      let post_missing_blocks () =
        match blocks with
        | [] -> Ok ()
        | _ :: _ -> send_blocks ~content:drawn.visual_fallback ~blocks
      in
      (* A chart or table replaces part of the text. Acknowledging the
         prose cannot confirm those values, even on a one-page answer. *)
      let has_prose = target_wire <> "" in
      let remainder = Connector_laws.after_prose has_prose (drawn.visuals <> []) (rest <> []) in
      let confirm_head () =
        match remainder with
        | Head_complete -> confirm_reply answer
        | Pending_blocks | Pending_pages -> ()
      in
      let finish_after_text outcome =
        let delivered block_result =
          if has_prose then remember Connector_laws.Committed;
          match remainder with
          | Pending_blocks -> Keeper_chat_slack_stream.Head_sent block_result
          | Pending_pages | Head_complete ->
            Result.iter_error remember_media_error block_result;
            Keeper_chat_slack_stream.Head_sent (Ok ())
        in
        match outcome with
        | Keeper_chat_slack_stream.Withdrawn error -> Keeper_chat_slack_stream.Head_sent (Error error)
        | Keeper_chat_slack_stream.Ended_as_asked -> delivered (Ok ())
        | Keeper_chat_slack_stream.Refused -> delivered (post_missing_blocks ())
        | Keeper_chat_slack_stream.Failed error -> delivered (if blocks = [] then Ok () else Error error)
      in
      let deliver_on_fresh_stream transport =
        let recarried = cards_for_fresh_stream ~also:[] in
        let start_chunks, plan_phase =
          match recarried with
          | [] -> Keeper_chat_slack_stream.text_chunks target_wire, None
          | _ :: _ ->
            let phase = terminal_plan_phase () in
            ( Slack_chat_stream.Plan_update { title = Keeper_chat_slack_stream.plan_title phase }
              :: Keeper_chat_slack_stream.task_chunks recarried
              @ Keeper_chat_slack_stream.text_chunks target_wire
            , Some phase )
        in
        match start_chunks with
        | [] -> Keeper_chat_slack_stream.Head_not_sent Keeper_chat_slack_stream.No_stream
        | _ :: _ ->
          (match observe_stream ~chunks:start_chunks ~blocks:[]
                   ~acknowledge:(fun () -> arm_reply Connector_laws.Committed)
                   (fun () -> transport.Keeper_chat_slack_stream.start_stream ~chunks:start_chunks) with
          | Ok ts ->
            confirm_head ();
            opened_terminal ~ts ~plan_phase ~wire:target_wire recarried;
            finish_after_text
              (finish_stream transport ~ts ~card_ids:[] ~chunks:[]
                 ~blocks:(blocks @ head_feedback))
          | Error error ->
            (match Keeper_chat_slack_stream.stream_refusal error with
             | Keeper_chat_slack_stream.Ended_by_slack | Keeper_chat_slack_stream.Method_paused | Keeper_chat_slack_stream.Applied_nothing ->
               stream_failed ~call:"chat.startStream" error;
               Keeper_chat_slack_stream.Head_not_sent Keeper_chat_slack_stream.No_stream
             | Keeper_chat_slack_stream.Stop_delivery error | Keeper_chat_slack_stream.Maybe_applied error -> Keeper_chat_slack_stream.Head_sent (Error error)))
      in
      let avoid_duplicate ~error otherwise =
        if preview.may_repeat then (
          remember Connector_laws.Uncertain;
          Keeper_chat_slack_stream.Head_unconfirmed error)
        else otherwise ()
      in
      let finish_existing transport ~ts ~card_ids ~has_plan ~plan_phase ~text_state =
        let plan_chunks =
          terminal_plan_chunks ~has_plan ~plan_phase ~target_phase:(terminal_plan_phase ())
        in
        match text_state with
        | Keeper_chat_slack_stream.No_text ->
          (match
             finish_stream transport ~ts ~card_ids
               ~chunks:(plan_chunks @ Keeper_chat_slack_stream.text_chunks target_wire)
               ~blocks:(blocks @ head_feedback)
           with
           | Keeper_chat_slack_stream.Ended_as_asked -> Keeper_chat_slack_stream.Head_sent (Ok ())
           | Keeper_chat_slack_stream.Refused -> Keeper_chat_slack_stream.Head_not_sent Keeper_chat_slack_stream.After_refusal
           | Keeper_chat_slack_stream.Withdrawn error | Keeper_chat_slack_stream.Failed error -> Keeper_chat_slack_stream.Head_sent (Error error))
        | Keeper_chat_slack_stream.Streaming_text { wire; _ }
          when selected_preview && String.starts_with ~prefix:wire target_wire ->
          let suffix =
            if Keeper_chat_slack_stream.same_preview_wire ~target_wire wire then ""
            else
              String.sub target_wire (String.length wire)
                (String.length target_wire - String.length wire)
          in
          let text_chunks =
            if String.equal suffix "" then []
            else [ Slack_chat_stream.Markdown_text suffix ]
          in
          if String.equal suffix "" then confirm_head ();
          let outcome =
            finish_stream transport ~ts ~card_ids
              ~chunks:(plan_chunks @ text_chunks)
              ~blocks:(blocks @ head_feedback)
          in
          let prefix_visible () =
            if wire <> "" then remember Connector_laws.Committed
          in
          if String.equal suffix "" then finish_after_text outcome
          else
            (match outcome with
             | Keeper_chat_slack_stream.Ended_as_asked -> Keeper_chat_slack_stream.Head_sent (Ok ())
             | Keeper_chat_slack_stream.Refused ->
               (match transport.Keeper_chat_slack_stream.delete_stream ~ts with
                | Ok () -> retract_preview ()
                | Error error ->
                  prefix_visible ();
                  Log.Keeper.warn
                    "keeper_chat_slack: chat.delete of partial stream %s failed: %s"
                    ts (Format.asprintf "%a" Keeper_chat_slack_post.pp_error error));
               Keeper_chat_slack_stream.Head_not_sent Keeper_chat_slack_stream.After_refusal
             | Keeper_chat_slack_stream.Withdrawn error -> Keeper_chat_slack_stream.Head_sent (Error error)
             | Keeper_chat_slack_stream.Failed error ->
               prefix_visible ();
               Keeper_chat_slack_stream.Head_sent (Error error))
        | Keeper_chat_slack_stream.Text_uncertain _ | Keeper_chat_slack_stream.Streaming_text _ ->
          arm_reply preview.on_removal;
          discard_stream_for_replacement ();
          (match !stream with
           | Keeper_chat_slack_stream.Unconfirmed_preview { error; _ } ->
             remember preview.on_upload;
             avoid_duplicate ~error (fun () -> deliver_on_fresh_stream transport)
           | Keeper_chat_slack_stream.Not_started | Keeper_chat_slack_stream.Open _ | Keeper_chat_slack_stream.Stopped_by_user _ | Keeper_chat_slack_stream.Finished | Keeper_chat_slack_stream.Unavailable ->
             deliver_on_fresh_stream transport)
      in
      let head_delivery =
        match stream_transport, !stream with
        | Some transport, Keeper_chat_slack_stream.Open { Keeper_chat_slack_stream.ts; card_ids; has_plan; plan_phase; text_state } ->
          finish_existing transport ~ts ~card_ids ~has_plan ~plan_phase ~text_state
        | Some transport, Keeper_chat_slack_stream.Stopped_by_user { ts; has_plan; plan_phase; text_state } ->
          finish_existing transport ~ts ~card_ids:[] ~has_plan ~plan_phase ~text_state
        | Some transport, Keeper_chat_slack_stream.Not_started -> deliver_on_fresh_stream transport
        | Some _, Keeper_chat_slack_stream.Unconfirmed_preview { error; _ } ->
          avoid_duplicate ~error (fun () ->
            remember preview.on_upload;
            Keeper_chat_slack_stream.Head_not_sent Keeper_chat_slack_stream.No_stream)
        | None, _ | Some _, (Keeper_chat_slack_stream.Finished | Keeper_chat_slack_stream.Unavailable) -> Keeper_chat_slack_stream.Head_not_sent Keeper_chat_slack_stream.No_stream
      in
      let kept_feedback =
        match head_delivery with
        | Keeper_chat_slack_stream.Head_sent _ | Keeper_chat_slack_stream.Head_not_sent Keeper_chat_slack_stream.No_stream -> feedback
        | Keeper_chat_slack_stream.Head_unconfirmed _ | Keeper_chat_slack_stream.Head_not_sent Keeper_chat_slack_stream.After_refusal -> []
      in
      let post_piece = post_piece ~mentionable:turn_mentionable in
      let rec post_rest result pieces =
        match result, pieces with
        | Error _, _ | Ok (), [] -> result
        | Ok (), [ last ] -> post_piece ~event_blocks:kept_feedback last
        | Ok (), piece :: more -> post_rest (post_piece ~event_blocks:[] piece) more
      in
      (match head_delivery with
       | Keeper_chat_slack_stream.Head_sent result -> post_rest result rest
       | Keeper_chat_slack_stream.Head_unconfirmed error ->
         (* Carry only the missing writes through the usual stop-on-error
            path. Their success cannot confirm the first piece. *)
         Result.iter_error remember_media_error (post_rest (post_missing_blocks ()) rest);
         Error error
       | Keeper_chat_slack_stream.Head_not_sent reason ->
         let head_feedback =
           match reason, rest with
           | Keeper_chat_slack_stream.No_stream, [] -> feedback
           | Keeper_chat_slack_stream.No_stream, _ :: _ | Keeper_chat_slack_stream.After_refusal, ([] | _ :: _) -> []
         in
         post_rest (post_piece ~event_blocks:(event_blocks @ head_feedback) head) rest)
  in
  let tell_left_out ~content =
    let result = remark ~content in
    Result.iter_error (fun error ->
      Log.Keeper.warn "keeper_chat_slack: could not tell the channel of missing files: %s"
        (Format.asprintf "%a" Keeper_chat_slack_post.pp_error error)) result;
    result
  in
  let deliver_notice notice =
    let wire = Keeper_chat_slack_text.notice_wire notice in
    let chunk = Slack_chat_stream.Markdown_text wire in
    mark_unsent (Keeper_chat_slack_cards.fail_open !cards);
    if Keeper_chat_slack_stream.stream_has_markdown !stream then discard_stream_for_replacement ();
    match stream_transport, !stream with
    | Some transport, Keeper_chat_slack_stream.Open { Keeper_chat_slack_stream.ts; card_ids; _ } ->
      (match
         finish_stream transport ~ts ~card_ids ~chunks:[ chunk ]
           ~blocks:[]
       with
       | Keeper_chat_slack_stream.Ended_as_asked -> Ok ()
       | Keeper_chat_slack_stream.Refused -> send_plain ~content:notice
       | Keeper_chat_slack_stream.Withdrawn error | Keeper_chat_slack_stream.Failed error -> Error error)
    | Some transport, Keeper_chat_slack_stream.Stopped_by_user { ts; _ } ->
      (match
         finish_stream transport ~ts ~card_ids:[] ~chunks:[ chunk ]
           ~blocks:[]
       with
       | Keeper_chat_slack_stream.Ended_as_asked -> Ok ()
       | Keeper_chat_slack_stream.Refused -> send_plain ~content:notice
       | Keeper_chat_slack_stream.Withdrawn error | Keeper_chat_slack_stream.Failed error -> Error error)
    | Some transport, Keeper_chat_slack_stream.Not_started ->
      (match cards_for_fresh_stream ~also:[] with
       | [] -> send_plain ~content:notice
       | recarried ->
         let start_chunks =
           Slack_chat_stream.Plan_update { title = Keeper_chat_slack_stream.plan_title Keeper_chat_slack_stream.Plan_working }
           :: Keeper_chat_slack_stream.task_chunks recarried
           @ [ chunk ]
         in
         (match observe_stream ~chunks:start_chunks ~blocks:[]
                   (fun () -> transport.Keeper_chat_slack_stream.start_stream ~chunks:start_chunks) with
          | Ok ts ->
            opened_terminal ~ts ~plan_phase:(Some Keeper_chat_slack_stream.Plan_working) ~wire recarried;
            (* startStream already contained the notice. The empty stop is
               cleanup only, even on a 429 or a lost acknowledgement. *)
            confirm_reply None;
            ignore (finish_stream transport ~ts ~card_ids:[] ~chunks:[] ~blocks:[] : Keeper_chat_slack_stream.stream_end);
            Ok ()
          | Error error ->
            stream_failed ~call:"chat.startStream" error;
            (match Keeper_chat_slack_stream.stream_refusal error with
             | Keeper_chat_slack_stream.Stop_delivery failure | Keeper_chat_slack_stream.Maybe_applied failure -> Error failure
             | Keeper_chat_slack_stream.Ended_by_slack | Keeper_chat_slack_stream.Method_paused | Keeper_chat_slack_stream.Applied_nothing -> send_plain ~content:notice)))
    | None, _ | Some _, (Keeper_chat_slack_stream.Finished | Keeper_chat_slack_stream.Unavailable | Keeper_chat_slack_stream.Unconfirmed_preview _) ->
      send_plain ~content:notice
  in
  (* An interrupted turn -- the session's stop button, a dashboard stop, a
     Steer -- fails the switch this fiber runs on, so it leaves mid-wait
     without a terminal event. Its open cards end as errors and its stream
     stops; Slack would otherwise show it streaming until its 10 minutes run
     out. Slack does not move a session out of [processing] by itself, so
     the session is set [active] (or [closed] if explicitly closed) either way.
     Nothing here waits out a rate limit: each call ends within its request
     timeout. *)
  let close_interrupted () =
    clear_approval_waits ~outcome_label:"중단됨" ();
    let final_status = terminal_session_status () in
    (match stream_transport, current_stream () with
     | Some _, Some _ when !pending_stop_post = Some Slack_rest_client.Rejected_429 -> ()
     | Some transport, Some (ts, card_ids) ->
       mark_unsent (Keeper_chat_slack_cards.fail_open !cards);
       (match
          transport.Keeper_chat_slack_stream.stop_stream ~wait:Slack_chat_stream.Return_at_once ~ts
            ~chunks:(Keeper_chat_slack_stream.task_chunks (unsent_cards card_ids))
            ~blocks:[] ~session_status:final_status
        with
        | Ok () ->
          stream := Keeper_chat_slack_stream.Finished
        | Error error -> stream_failed ~call:"chat.stopStream" error)
     | None, _ | Some _, None -> ());
    end_activity ()
  in
  let rec loop () =
    match Keeper_chat_events.subscribe events with
    | Keeper_chat_events.Closed ->
        (* The turn closed the bus before any terminal event: there is no
           reply to deliver, so the stream goes away, and the turn layer is
           waiting on this result. The settlement names the missing terminal
           whatever the cleanup returns; a failed cleanup is logged. *)
        clear_approval_waits ~outcome_label:"연결 종료로 취소됨" ();
        (match discard_streams () with
         | Ok () -> ()
         | Error error ->
           Log.Keeper.warn
             "keeper_chat_slack: stream cleanup after a closed bus failed: %s"
             (Format.asprintf "%a" Keeper_chat_slack_post.pp_error error));
        on_send_result
          (Error (Keeper_chat_slack_post.Other "Keeper turn closed its event bus without a terminal event"));
        end_activity ()
    | Keeper_chat_events.Next event ->
    (* The internal bus retains private diagnostics. Project errors before
       formatting anything that can reach a channel or an accepted reply. *)
    let event = Keeper_chat_events.public_content ~redact_text:Fun.id event in
    (* Discard any live markdown narration stream before [show_cards] runs so
       pre-tool narration or a retired attempt's text never shares a stream
       with new tool cards. *)
    (match event with
     | Tool_call_start _ | Native_tool_start _
     | Agent_core_runtime_attempt_started _ ->
       if Keeper_chat_slack_stream.stream_has_markdown !stream then discard_stream_for_replacement ()
     | Text_delta _ | Text_message_start _ | Text_message_end | Reply_details _
     | Run_started _ | Run_finished _ | Event_error _
     | External_effect_completed _ | Provider_retry_observed _
     | Batch_bound _ | Continuation_checkpoint _
     | Agent_core_stream_connected | Agent_core_stream_message_start _
     | Agent_core_stream_message_delta _ | Agent_core_stream_message_stop _
     | Agent_core_stream_ping | Agent_core_content_block_start _
     | Model_content_activity _ | Agent_core_content_block_stop _
     | Agent_core_thinking_delta _ | Agent_core_thinking_snapshot _
     | Agent_core_thinking_signature_delta _ | Agent_core_media_delta _
     | Agent_core_stream_protocol_error _
     | Tool_call_admitted _ | Tool_call_args _ | Tool_call_args_snapshot _
     | Tool_call_end _ | Tool_result_ready _ | Native_tool_end _
     | Native_tool_progress _ | Tool_approval_requested _
     | Tool_approval_settled _ | Tool_transcript_committed _
     | Link_block _ | Attachment_emitted _ | Image_block _ | Status_block _
     | Audio_block _ | Tool_context_block _ -> ());
    Keeper_chat_tool_trail.on_event !tool_trail event;
    show_cards (Keeper_chat_slack_cards.on_event !cards ~trail:!tool_trail event);
    match event with
    | Text_delta {text; response} ->
        (match Keeper_chat_response_ownership.admit !ownership response with
         | Keeper_chat_response_ownership.Stale -> ()
         | Admitted admitted | Server_written admitted ->
           ownership := admitted;
           (match Keeper_chat_slack_stream.stream_response !stream with
            | Some prev when not (Keeper_chat_events.same_text_response prev response) ->
              discard_stream_for_replacement ()
            | Some _ | None -> ());
           draft := Keeper_chat_reply_draft.append_text !draft ~response text;
           flush_live_text ~response ());
        loop ()
    | Text_message_end ->
        (* The reply is settled once, at Run_finished, from Reply_details. *)
        loop ()
    | Reply_details details ->
        draft := Keeper_chat_reply_draft.settle !draft details;
        let settled = Keeper_chat_reply_draft.delivery !draft in
        (* The final response can be selected without a delta of its own. *)
        (match !stream, details.terminal_stream_scope with
         | Keeper_chat_slack_stream.Unconfirmed_preview { response = Some response; _ }, Some _ ->
           if not (Option.exists (Keeper_chat_events.same_text_response response) settled.selected_response)
           then discard_stream_for_replacement ()
         | Keeper_chat_slack_stream.Unconfirmed_preview { response = None; _ }, _
         | Keeper_chat_slack_stream.Unconfirmed_preview _, None
         | (Keeper_chat_slack_stream.Not_started | Keeper_chat_slack_stream.Open _ | Keeper_chat_slack_stream.Stopped_by_user _ | Keeper_chat_slack_stream.Finished | Keeper_chat_slack_stream.Unavailable), _ -> ());
        (* Approval waits can also end on cancellation or a closed bus. *)
        awaiting_approval :=
          (match settled.projection with
           | Some (Keeper_chat_blocks.Connector_waiting_text _
                  | Connector_status { kind = Awaiting_gate_approval }) -> true
           | None | Some (Connector_text _ | Connector_no_visible_reply
                        | Connector_status { kind = Continuation_checkpoint }) -> false);
        loop ()
    | Run_finished { run_id = _ } ->
        let before_send = retire_approval_messages ~outcome_label:"실행 종료로 취소됨" in
        let final = Keeper_chat_reply_draft.delivery !draft in
        (* A server reconciliation without settled reply details, or a
           status for a waiting turn, belongs to the operator. A checkpoint
           can still carry files that only this attempt knows about. *)
        let projection =
          match final.projection with
          | Some (Keeper_chat_blocks.Connector_status _ | Connector_text _ | Connector_waiting_text _)
            when reviewing && Option.is_none final.answer_turn -> None
          | Some (Connector_text text) -> Some (Keeper_chat_blocks.Connector_text (Keeper_chat_slack_text.redact text))
          | Some (Connector_waiting_text text) ->
            Some (Keeper_chat_blocks.Connector_waiting_text (Keeper_chat_slack_text.redact text))
          | Some (Connector_status _ | Connector_no_visible_reply) | None -> final.projection
        in
        let selected_blocks =
          match final.media with
          | Connector_laws.Omit_media ->
            drop_pending_media ~because:"this outcome carries no reply media";
            []
          | Include_media -> List.rev !acc_blocks
        in
        (* Resolve and mask the file set once. The release callback can
           suspend, so the upload must reuse the exact reviewed snapshot. *)
        let refusals = Reply_media.refusals !acc_media in
        let prepared = lazy (
          match base_path, final.media with
          | Some base_path, Connector_laws.Include_media ->
            prepare_media ~base_path ~keeper_name !acc_media
          | None, _ | Some _, Omit_media -> Ok [])
        in
        let release =
          match release_reply with
          | None -> Ok ()
          | Some review ->
            let text = match projection with
              | Some (Keeper_chat_blocks.Connector_text text | Connector_waiting_text text) -> text
              | None | Some (Connector_status _ | Connector_no_visible_reply) -> ""
            in
            let items, unprepared =
              match Lazy.force prepared with
              | Ok items -> items, 0
              | Error failure -> [], failure.count
            in
            (* Report omissions to the reviewer only when there is something
               to release. An unavailable file cannot authorize a message. *)
            match text, selected_blocks, items with
            | "", [], [] -> Ok ()
            | _ ->
              let hide = Keeper_chat_review.hide_refs !private_refs in
              request_release review
                { stage = Keeper_chat_run_signal.reply_stage final.projection
                ; text = hide text
                ; blocks =
                    List.map (fun block -> Keeper_chat_review.map_block hide block.Keeper_chat_slack_blocks.shown)
                      selected_blocks
                ; files = List.map (outgoing_file hide) items
                ; unavailable_files = List.length refusals + unprepared
                }
        in
        let sends = match projection with
          | Some (Keeper_chat_blocks.Connector_text _ | Connector_waiting_text _ | Connector_status _) -> true
          | Some Connector_no_visible_reply | None ->
            (match selected_blocks, final.media with
             | _ :: _, _ -> true
             | [], Connector_laws.Omit_media -> false
             | [], Include_media -> Reply_media.count !acc_media > 0)
        in
        let admitted =
          match release with
          | Error _ ->
            drop_pending_media ~because:"the answer was not released";
            release
          | Ok () when not sends -> Ok ()
          | Ok () ->
            let begun = begin_answer final.turn in
            (* Nothing of the answer goes out, so its draft goes too: the
               process that sends the answer cannot find it. *)
            Result.iter_error (fun (_ : string) ->
              drop_pending_media ~because:"the send was not admitted";
              Result.iter_error (fun error ->
                Log.Keeper.warn "keeper_chat_slack: stream cleanup after a refused send failed: %s"
                  (Format.asprintf "%a" Keeper_chat_slack_post.pp_error error))
                (discard_streams ()))
              begun;
            begun
        in
        let event_blocks = List.map (fun block -> block.Keeper_chat_slack_blocks.wire) selected_blocks in
        let upload preview =
          (match projection, event_blocks with
           | Some (Keeper_chat_blocks.Connector_text _ | Connector_waiting_text _ | Connector_status _), _
           | (Some Connector_no_visible_reply | None), _ :: _ -> arm_reply preview
           | (Some Connector_no_visible_reply | None), [] -> ());
          match final.media with
          | Connector_laws.Omit_media -> before_send (); false
          | Include_media ->
            let required = match projection with
              | None | Some Keeper_chat_blocks.Connector_no_visible_reply -> true
              | Some (Connector_text _ | Connector_waiting_text _ | Connector_status _) -> false in
            flush_pending_media ~prepared ~refusals ~required ~preview ~before_send
        in
        let result, receipt =
          match admitted, projection with
          | Error detail, _ ->
            Error (Keeper_chat_slack_post.Other detail), `Silent
          | Ok (), Some (Keeper_chat_blocks.Connector_text reply) ->
            (* The answer, and only the answer, can be rated. *)
            let feedback =
              match final.answer_turn with
              | Some _ when reviewing -> []
              | None -> []
              | Some turn ->
                (match Slack_feedback.buttons_block ~keeper_name ~turn with
                 | Some block -> [ block ]
                 | None ->
                   Log.Keeper.warn
                     "keeper_chat_slack: no feedback buttons for %s: the value passes Slack's limit"
                     (Ids.Turn_ref.to_string turn);
                   [])
            in
            deliver_reply ~reply ~event_blocks ~feedback ~answer:final.answer_turn
              ~selected:final.prefix_response
              ~upload:(fun preview -> ignore (upload preview : bool)), `Text
          | Ok (), Some (Keeper_chat_blocks.Connector_waiting_text words) ->
            (* The request is still open, so there is nothing to rate yet. *)
            deliver_reply ~reply:words ~event_blocks ~feedback:[] ~answer:None
              ~selected:final.prefix_response
              ~upload:(fun preview -> ignore (upload preview : bool)), `Text
          | Ok (), Some (Keeper_chat_blocks.Connector_status status) ->
            (* The status stands in for the turn's text as a block of its
               own. *)
            ignore (upload Connector_laws.No_evidence : bool);
            deliver_blocks ~blocks:(event_blocks @ [ Keeper_chat_slack_blocks.status_block_json status ]), `Status
          | Ok (), (Some Keeper_chat_blocks.Connector_no_visible_reply | None) ->
            let uploaded_media = upload Connector_laws.No_evidence in
            (match event_blocks, uploaded_media, !media_error with
             | _ :: _, _, _ ->
               (* Media-only turns carry their own visible receipt. *)
               deliver_blocks ~blocks:event_blocks, `Media
             | [], true, None ->
               (* Every requested file is visible. An interruption while
                  removing the card stream cannot retract this receipt. *)
               on_visible_reply ~answer:None (Ok ());
               remember_cleanup (discard_streams ());
               Ok (), `Files_reported
             | [], _, Some err ->
               (* Keep the media failure even if cleanup also fails. *)
               (match discard_streams () with
                | Ok () -> ()
                | Error cleanup_err ->
                  Log.Keeper.warn
                    "keeper_chat_slack: stream cleanup failed after media upload error: %s"
                    (Format.asprintf "%a" Keeper_chat_slack_post.pp_error cleanup_err));
               Error err, `Media
             | [], false, None ->
               (* The turn left no answer here: an external effect
                  delivered it, the Keeper chose silence, or the run ended
                  without one. The stream messages and their cards go away. *)
               discard_streams (), `Silent)
        in
        (* Only a settled text or the media itself can be the answer.
           A file receipt may already have been sent before stream cleanup. *)
        let needs_receipt, carries_answer =
          match receipt with
          | `Text -> true, Option.is_some final.answer_turn
          | `Status -> true, false
          | `Media -> true, true
          | `Files_reported -> false, true
          | `Silent -> false, false
        in
        let delivery =
          match result, !media_error with
          | Ok (), Some error -> Error error
          | Error _, _ | Ok (), None -> result
        in
        (* A media-only answer needs all its files. For a text answer keep
           the text receipt independent of any missing supplementary file.
           A text that did not arrive says more than its missing files. *)
        let result, files_only =
          match projection with
          | Some Keeper_chat_blocks.Connector_no_visible_reply | None -> delivery, true
          | Some (Connector_text _ | Connector_waiting_text _ | Connector_status _) -> result, false
        in
        (* Only text the channel received in full names the answer; a failed
           or partial send reports its result without it. *)
        (if needs_receipt then
           let answer =
             match result with
             | Ok () -> final.answer_turn
             | Error _ -> None
           in
           on_visible_reply ~answer result);
        (* An unreviewed missing-file notice cannot follow a reviewed reply.
           Preserve the failure for the operator, including supplementary files.
           Even a successful missing-file notice leaves the answer incomplete. *)
        settle_delivery
          ~complete_answer:(carries_answer && Option.is_none !untold_error)
          (Left_out.settle !left_out ~reviewed:reviewing ~files_only
             ~body_complete:(Result.is_ok result) ~untold_error:!untold_error
             ~tell:tell_left_out delivery);
        end_activity ();
        Keeper_chat_events.reader_gone events
    | External_effect_completed _ ->
        (* Reply_details names what the run delivers. A settled effect left
           nothing for this channel; a checkpoint that also posted still
           leaves its status here. *)
        loop ()
    | Event_error _ when reviewing ->
        drop_pending_media ~because:"the reviewed turn failed";
        settle_delivery (Error (Keeper_chat_slack_post.Other "Slack turn ended before releasing an answer"));
        Keeper_chat_events.reader_gone events
    | Event_error { issue; _ } ->
        arm_reply Connector_laws.No_evidence;
        clear_approval_waits ~outcome_label:"오류로 취소됨" ();
        let result = deliver_notice (Keeper_chat_run_signal.failure_notice issue) in
        settle_delivery result;
        on_visible_reply ~answer:None result;
        end_activity ();
        Keeper_chat_events.reader_gone events
    | Run_started { run_id = _; thread_id = _ } ->
        clear_approval_waits ~outcome_label:"새 실행으로 취소됨" ();
        (match discard_streams () with
         | Ok () -> ()
         | Error error ->
           Log.Keeper.warn "keeper_chat_slack: stale stream cleanup failed: %s"
             (Format.asprintf "%a" Keeper_chat_slack_post.pp_error error));
        stream := initial_stream;
        unsent := [];
        recarry_card_ids := [];
        Pacing.restart pacing;
        update_activity Keeper_chat_slack_post.Session_processing;
        (* A new run's work is its own. *)
        tool_trail := Keeper_chat_tool_trail.for_channel ();
        cards := Keeper_chat_slack_cards.create ();
        draft := Keeper_chat_reply_draft.empty;
        acc_blocks := [];
        private_refs := [];
        drop_pending_media ~because:"a new run started before this one finished";
        ownership := Keeper_chat_response_ownership.create ();
        loop ()
    | Agent_core_runtime_attempt_started _ ->
        (* The interrupted attempt's text and blocks are dropped; its open
           cards ended as errors above. *)
        clear_approval_waits ~outcome_label:"재시도로 취소됨" ();
        (match !last_activity_status with
         | Some Keeper_chat_slack_post.Session_suspended -> update_activity Keeper_chat_slack_post.Session_processing
         | Some (Keeper_chat_slack_post.Session_processing | Keeper_chat_slack_post.Session_active | Keeper_chat_slack_post.Session_closed) | None -> ());
        Pacing.restart pacing;
        ownership := Keeper_chat_response_ownership.retire_attempt !ownership;
        draft := Keeper_chat_reply_draft.attempt_restarted !draft;
        acc_blocks := [];
        private_refs := [];
        drop_pending_media ~because:"the runtime attempt restarted";
        loop ()
    | Tool_call_start _ | Native_tool_start _ ->
        (* The open response turned into a tool call: its text was narration
           and leaves the draft (any streamed narration was discarded above). *)
        draft := Keeper_chat_reply_draft.tool_call_started !draft;
        loop ()
    | Provider_retry_observed _ -> loop ()
    | Text_message_start { message_id = _; role = _ } -> loop ()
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
    | Agent_core_thinking_signature_delta _ ->
        loop ()
    | Agent_core_media_delta { media_type; media_ref; response; _ } ->
        (match Keeper_chat_response_ownership.admit !ownership (Observed_response response) with
         | Stale -> ()
         | Admitted admitted | Server_written admitted ->
           ownership := admitted;
           let external_block () =
             match Option.map Attachment_store.media_kind_of_mime
                     (Attachment_store.mime_of_string media_type) with
             | Some Attachment_store.Image ->
               Keeper_chat_slack_blocks.external_image_block ~url:media_ref ~caption:None
             | Some (Audio | Video | Document) | None -> None
           in
           queue_media_url ~url:media_ref ~title:None ~external_block);
        loop ()
    | Agent_core_stream_protocol_error error ->
        (* Interim stream diagnostics belong in the operator event journal /
           Dashboard / TUI and live task-card status, not as permanent plain
           messages in the user's Slack thread. *)
        Log.Keeper.warn ~keeper_name
          "keeper_chat_slack: stream protocol diagnostic: %s"
          (Keeper_chat_events.stream_protocol_error_summary error);
        loop ()
    | Tool_call_admitted _ | Tool_call_args _ | Tool_call_args_snapshot _
    | Tool_call_end _ | Tool_result_ready _ | Native_tool_end _
    | Native_tool_progress _ ->
        (* The task cards took these above. *)
        loop ()
    (* The journal also records attempts answered from memory. The adapter
       may read a request after cancellation, settlement or displacement. *)
    | Tool_approval_requested { tool_call_id; approval_id; _ }
      when not (approval_pending ~tool_call_id ~approval_id) -> loop ()
    | Tool_approval_settled { approval_id; _ }
      when not (List.mem_assoc approval_id !open_approvals) -> loop ()
    (* Move the agent session to [suspended] on [Tool_approval_requested].
       Recheck [post_approval] before handling any arguments or registering
       the prompt. Shared conversations use the dashboard or TUI.
       Replace the buttons via [chat.update] once settled unless the Slack
       gateway already claimed the single settlement update. *)
    | Tool_approval_requested
        { tool_call_id; approval_id; tool_call_name; args; question; because } ->
        if not (List.mem_assoc approval_id !open_approvals) then
          open_approvals := (approval_id, tool_call_id) :: !open_approvals;
        let pending () = approval_pending ~tool_call_id ~approval_id in
        if not (String_map.mem approval_id !approval_messages) then begin
          match post_approval ~pending with
          | None -> ()
          | Some post ->
            let redacted_args = Keeper_chat_slack_text.redact args in
            let redacted_question = Keeper_chat_slack_text.redact question in
            let redacted_because = Keeper_chat_slack_text.redact because in
            (match
               Slack_tool_approval.prompt_blocks ~keeper_name ~approval_id
                 ~tool_call_name ~args:redacted_args ~question:redacted_question
                 ~because:redacted_because
             with
             | None ->
               Log.Keeper.warn
                 "keeper_chat_slack: approval prompt omitted (value passes Slack limit) approval_id=%s"
                 approval_id
             | Some blocks ->
               (match approval_context with
                | Some { Keeper_chat_slack_approval.channel_id; thread_ts; registration } ->
                  Slack_tool_approval.register_prompt ~approval_id ~tool_call_id
                    ~keeper_name ~tool_call_name ~channel_id ?registration ?thread_ts
                    ~now:(now ()) ();
                  registered_approval_ids :=
                    approval_id :: !registered_approval_ids
                | None -> ());
               let content =
                 Slack_tool_approval.prompt_fallback_text ~tool_call_name
                   ~question:redacted_question
               in
               (* This authorization covers one attempt. A 429 leaves the
                  request available through the Dashboard or TUI. *)
               (match post ~wait:Slack_rest_client.Return_at_once ~content ~blocks with
                | Ok ts ->
                  approval_messages :=
                    String_map.add approval_id { Keeper_chat_slack_approval.ts; tool_call_name }
                      !approval_messages;
                  (match approval_context with
                   | Some _ ->
                     Slack_tool_approval.attach_message_ts ~approval_id
                       ~message_ts:ts
                   | None -> ())
                | Error error ->
                  (match approval_context with
                   | Some _ ->
                     Slack_tool_approval.remove_prompt ~approval_id;
                     registered_approval_ids :=
                       List.filter
                         (fun id -> not (String.equal id approval_id))
                         !registered_approval_ids
                   | None -> ());
                  Log.Keeper.warn
                    "keeper_chat_slack: failed to post tool approval prompt approval_id=%s: %s"
                    approval_id (Format.asprintf "%a" Keeper_chat_slack_post.pp_error error)))
        end;
        Option.iter emit_plan_update (approval_phase ());
        if pending () then update_activity Keeper_chat_slack_post.Session_suspended;
        loop ()
    | Tool_approval_settled { tool_call_id = _; approval_id; outcome } ->
        open_approvals := List.remove_assoc approval_id !open_approvals;
        let global_prompt =
          match approval_context with
          | Some _ ->
            registered_approval_ids :=
              List.filter
                (fun id -> not (String.equal id approval_id))
                !registered_approval_ids;
            (match outcome with
             | Keeper_chat_events.Timed_out ->
               Slack_tool_approval.mark_timed_out ~now:(now ())
                 ~ttl_sec:Keeper_late_approval.ttl_sec ~approval_id
             | Keeper_chat_events.Answered_approve
             | Keeper_chat_events.Answered_deny
             | Keeper_chat_events.Remembered_approve
             | Keeper_chat_events.Remembered_deny
             | Keeper_chat_events.Remembered_withheld
             | Keeper_chat_events.Displaced
             | Keeper_chat_events.Cancelled
             | Keeper_chat_events.Failed ->
               Slack_tool_approval.take_prompt ~approval_id)
          | None -> None
        in
        (match String_map.find_opt approval_id !approval_messages with
         | None -> ()
         | Some { Keeper_chat_slack_approval.ts; tool_call_name } ->
           approval_messages := String_map.remove approval_id !approval_messages;
           if owns_card_update global_prompt then
             update_posted_approval ~ts ~tool_call_name
               ~outcome_label:(Keeper_chat_slack_approval.approval_settlement_label outcome) ~actor:None);
        (match approval_phase () with
         | None ->
           emit_plan_update Keeper_chat_slack_stream.Plan_working;
           (match !last_activity_status with
            | Some Keeper_chat_slack_post.Session_suspended -> update_activity Keeper_chat_slack_post.Session_processing
            | Some (Keeper_chat_slack_post.Session_processing | Keeper_chat_slack_post.Session_active | Keeper_chat_slack_post.Session_closed) | None -> ())
         | Some phase -> emit_plan_update phase);
        loop ()
    | Tool_transcript_committed _ ->
        loop ()
    | Link_block { url; title; description; image = _ } ->
        acc_blocks :=
          add_block !acc_blocks
            { Keeper_chat_slack_blocks.wire = Keeper_chat_slack_blocks.link_block_json ~url ~title ~description
            ; shown = Link { destination = Keeper_chat_review.destination url; title; description }
            };
        loop ()
    | Attachment_emitted { attachment_id; role; tool_call_id = _; caption } ->
        (* A tool's files come from the call's own record of what it stored,
           so the reply carries the images, voice and music this turn made.
           The asker's upload is never sent back. *)
        (match role with
         | Keeper_chat_events.Attachment_user -> protect attachment_id
         | Keeper_chat_events.Attachment_tool
         | Keeper_chat_events.Attachment_assistant ->
           attachment ~title:caption attachment_id);
        loop ()
    | Image_block { url; caption } ->
        queue_media_url ~url ~title:caption
          ~external_block:(fun () -> Keeper_chat_slack_blocks.external_image_block ~url ~caption);
        loop ()
    | Status_block { kind = _ } ->
        (* The server sends a status block only after Reply_details with the
           same outcome, and Run_finished delivers that outcome's status from
           {!Keeper_chat_blocks.connector_projection}. *)
        loop ()
    | Audio_block { token; message_text; _ } ->
        resolve_file ~token (fun ~base_path ->
          Reply_media.load_local_audio_clip ~batch:!acc_media ~base_path ~keeper_name
            ~message_text token);
        loop ()
    | Tool_context_block _ -> loop ()
  in
  match loop () with
  | () -> ()
  | exception exn ->
    let backtrace = Printexc.get_raw_backtrace () in
    Eio.Cancel.protect (fun () ->
      Fun.protect ~finally:close_interrupted report_interrupted_reply);
    Printexc.raise_with_backtrace exn backtrace

let stream_recipient ~direct_messages_team_id ~team_id ~user_id =
  match direct_messages_team_id, team_id with
  | Some _, (Some _ | None) -> Some Slack_chat_stream.Direct_message
  | None, Some team_id when not (String.equal user_id "") ->
    Some (Slack_chat_stream.Channel_member { user_id; team_id })
  | None, (Some _ | None) -> None

let initial_session_title_of_turn ~direct_messages_team_id ~thread_ts
    ~external_message_id ~prompt =
  match direct_messages_team_id, thread_ts, external_message_id with
  | Some _, Some t_ts, Some msg_ts when String.equal t_ts msg_ts ->
    Slack_chat_stream.session_title_of_prompt (Keeper_chat_slack_text.redact prompt)
  | (Some _ | None), (Some _ | None), (Some _ | None) -> None

let adapter_loop ~authorize ~clock ~token ~channel ?thread_ts ?recipient
    ?initial_session_title ?approval_registration ?(interactive_tool_approval = fun () -> false)
    ?approval_ingress ~keeper_name
    ~mentionable ?(extra_mentionable = fun () -> []) ~events ?base_path
    ?base_url ~release_reply ~begin_answer ?on_upload ?on_visible_reply ?on_send_result () =
  let current_mentionable () =
    Keeper_chat_slack_post.merge_mentionable mentionable (extra_mentionable ())
  in
  (* Saving the app's settings again verifies it again, also while an answer
     is being written. What the reader is owed waits for that, as the turn's
     start did: refused, the answer would stay half written. A call that may
     not wait is refused, and a later one carries what it held. *)
  let once_verified permitted () =
    match Slack_apps.await_delivery_token ~clock ~keeper_name with
    | Ok live when String.equal live token -> permitted ()
    | Ok _ | Error _ -> false
  in
  let upload_files =
    match base_path with
    | None -> None
    | Some _ ->
      Some (fun ~on_sharing files ->
        Slack_rest_client.upload_files ~on_sharing ~authorize:(once_verified authorize) ~clock
          ~timeout_sec:(Env_config_slack.upload_timeout_sec ()) ~token
          ~channel_id:channel ?thread_ts ~files ())
  in
  let set_activity_status =
    match thread_ts with
    | Some thread_ts ->
        Some
          (Keeper_chat_slack_post.make_initial_title_status_sender ?initial_session_title
             ~send:(fun ?title ~status () ->
               Keeper_chat_slack_post.set_session_status ~authorize ~clock ~token ~channel ~thread_ts ?title ~status ())
             ())
    | None ->
        Log.Keeper.debug
          "keeper_chat_slack: agent session status unavailable without thread_ts";
        None
  in
  let stream_transport =
    match thread_ts, recipient with
    | Some thread_ts, Some recipient ->
      Some (fun ~on_post ~on_stop_post ->
        (* Empty stops and deletes only retire this turn's own streams.
           Even cleanup requires the original verified installation. *)
        let installation () =
          match Slack_apps.open_keeper_bot ~keeper_name with
          | Some (bot, live) when String.equal token live -> Some (bot.bot_app_id, bot.team_id)
          | Some _ | None -> None
        in
        let original = installation () in
        let same_app () = Option.is_some original && installation () = original in
        { Keeper_chat_slack_stream.start_stream =
            (fun ~chunks ->
              let task_display_mode = Keeper_chat_slack_stream.task_display_mode_of_chunks chunks in
              Slack_chat_stream.start ~on_post ~authorize:(once_verified authorize) ~clock
                ~wait:Slack_chat_stream.Wait_once ~token
                ~channel_id:channel ~thread_ts ~recipient ?task_display_mode ~chunks ())
        ; append_stream =
            (fun ~ts ~chunks ->
              Slack_chat_stream.append ~authorize ~clock ~wait:Slack_chat_stream.Return_at_once
                ~token ~channel_id:channel ~ts ~chunks ())
        ; stop_stream =
            (fun ~wait ~ts ~chunks ~blocks ~session_status ->
              let permitted =
                match chunks, blocks with
                | [], [] -> same_app
                | _ :: _, _ | [], _ :: _ -> authorize
              in
              let authorize =
                match (wait : Slack_chat_stream.rate_limit_wait) with
                | Wait_once -> once_verified permitted
                | Return_at_once -> permitted
              in
              Slack_chat_stream.stop ~on_post:on_stop_post ~authorize ~clock ~wait ~token ~channel_id:channel ~ts
                ~chunks ~blocks:(Keeper_chat_slack_blocks.limit_blocks_for_slack blocks) ~session_status ())
        ; delete_stream =
            (fun ~ts ->
              Keeper_chat_slack_post.delete_message ~authorize:(once_verified same_app) ~clock ~token ~channel ~message_id:ts ())
        })
    | None, _ | Some _, None ->
      (* Slack streams only as a reply in a thread, and a channel stream
         names its recipient; without them the reply is a plain message. *)
      Log.Keeper.debug
        "keeper_chat_slack: no stream without a thread_ts and a recipient";
      None
  in
  let post_approval ~pending =
    match approval_registration, approval_ingress with
    | None, _ | Some _, None -> None
    | Some _, Some _ ->
      Option.map (fun authorize ~wait ~content ~blocks ->
        Keeper_chat_slack_post.post_message_with_blocks_ts ~authorize ~wait ~clock ?thread_ts ~token ~channel ~content ~blocks ())
        (Keeper_chat_slack_approval.approval_poster ~keeper_name ~clock ~token ~pending ~permitted:interactive_tool_approval)
  in
  let update_approval ~ts ~content ~blocks =
    match approval_ingress with
    | None -> Error Keeper_chat_slack_post.Delivery_withdrawn
    | Some ingress ->
      Keeper_chat_slack_approval.enqueue_approval_update ~ingress ~keeper_name ~clock ~token ~opaque_id:ts
        ~authorize:interactive_tool_approval
        ~edit:(fun ~authorize ->
          Keeper_chat_slack_post.edit_message_with_blocks ~authorize ~clock ~token ~channel ~ts ~content ~blocks ())
      |> Result.map_error (fun reason -> Keeper_chat_slack_post.Other (Connector_ingress_lane.submit_error_to_string reason))
  in
  let run session_turn =
    (* A reload can put the app back into verification after token lookup.
       A later hello can authorize replies, but close cannot retire a turn
       that missed registration. Keep both session writers off for it. *)
    let set_activity_status, stream_transport =
      match session_turn with
      | Some _ -> set_activity_status, stream_transport
      | None -> None, None
    in
    adapter_loop_with_transport ?stream_transport
      ~send_plain:(fun ~on_post ~content ->
        Keeper_chat_slack_post.send_message ~on_post ~authorize:(once_verified authorize) ~clock ?thread_ts ~token ~channel
          ~content ())
      ~send_blocks:(fun ~on_post ~content ~blocks ->
        (* Only a generated Markdown block can contain authored mentions.
           A detached figure's notification text comes from data cells. *)
        let prose =
          List.exists (fun block -> Json_util.assoc_string_opt "type" block = Some "markdown") blocks
        in
        let prose = prose && Option.is_none release_reply in
        let mentionable = if prose then current_mentionable () else [] in
        Keeper_chat_slack_post.send_message_with_blocks ~on_post ~authorize:(once_verified authorize) ~clock ?thread_ts
          ~allow_subteam:prose ~mentionable ~token ~channel ~content
          ~blocks () |> Result.map ignore)
      ~approval_pending:(Keeper_chat_slack_approval.approval_pending (Keeper_tool_approval_registry.shared ()) ~base_path ~keeper_name)
      ~post_approval ~update_approval
      ~approval_context:{ Keeper_chat_slack_approval.channel_id = channel; thread_ts; registration = approval_registration }
      ~keeper_name ~mentionable ~extra_mentionable ~events ?set_activity_status
      ?session_turn
      ?base_path ?upload_files ?base_url ?release_reply ~begin_answer ?on_upload ?on_visible_reply ?on_send_result ()
  in
  match release_reply with
  | Some _ -> run None
  | None -> Slack_session_turn.with_turn ~keeper_name ~token ~channel_id:channel ~thread_ts run

module For_testing = struct
  let approval_poster = Keeper_chat_slack_approval.approval_poster

  type nonrec stream_transport = Keeper_chat_slack_stream.stream_transport =
    { start_stream :
        chunks:Slack_chat_stream.chunk list -> (string, Slack_chat_stream.error) result
    ; append_stream :
        ts:string ->
        chunks:Slack_chat_stream.chunk list ->
        (unit, Slack_chat_stream.error) result
    ; stop_stream :
        wait:Slack_chat_stream.rate_limit_wait ->
        ts:string ->
        chunks:Slack_chat_stream.chunk list ->
        blocks:Yojson.Safe.t list ->
        session_status:Keeper_chat_slack_post.session_status ->
        (unit, Slack_chat_stream.error) result
    ; delete_stream : ts:string -> (unit, Keeper_chat_slack_post.error) result
    }

  let escape_mrkdwn_text = Keeper_chat_slack_text.escape_mrkdwn_text
  let truncate_to_limit = Keeper_chat_slack_text.truncate_to_limit
  let limit_blocks_for_slack = Keeper_chat_slack_blocks.limit_blocks_for_slack
  let link_block_json = Keeper_chat_slack_blocks.link_block_json
  let image_block_json = Keeper_chat_slack_blocks.image_block_json
  let content_blocks_of_text ?(allow_subteam = true) ?(mentionable = []) text =
    Keeper_chat_slack_blocks.content_blocks_of_text ~allow_subteam ~mentionable text
  let message_blocks_of_text = Keeper_chat_slack_blocks.message_blocks_of_text
  let final_message_blocks =
    Keeper_chat_slack_blocks.final_message_blocks ~base_url:None ~expand_images:true ~allow_subteam:true ~mentionable:[]
  let build_session_status_body = Keeper_chat_slack_post.build_session_status_body
  let task_display_mode_of_chunks = Keeper_chat_slack_stream.task_display_mode_of_chunks
  let make_initial_title_status_sender = Keeper_chat_slack_post.make_initial_title_status_sender
  let build_message_body ?allow_subteam ?mentionable ~channel ~content ~blocks ?thread_ts () =
    Keeper_chat_slack_post.build_message_body ?allow_subteam ?mentionable ~channel ~content ~blocks ?thread_ts ()

  let adapter_loop ~keeper_name ?(mentionable = []) ?extra_mentionable ~events
      ?stream_transport ?(begin_post = fun signal -> signal Slack_rest_client.In_flight) ~send_plain
      ~send_blocks ?post_approval ?update_approval ?approval_registry
      ?approval_channel_id ?approval_registration
      ?set_activity_status ?session_turn ?now ?base_path ?upload_files ?file_snapshot
      ?base_url ?release_reply ?begin_answer ?on_upload ?on_visible_reply ?on_send_result () =
    let approval_context =
      Option.map
        (fun channel_id -> { channel_id; Keeper_chat_slack_approval.thread_ts = None; Keeper_chat_slack_approval.registration = approval_registration })
        approval_channel_id
    in
    let stream_transport = Option.map (fun transport ~on_post ~on_stop_post ->
        let start_stream ~chunks =
          begin_post on_post;
          transport.start_stream ~chunks
        and stop_stream ~wait ~ts ~chunks ~blocks ~session_status =
          begin_post on_stop_post;
          transport.stop_stream ~wait ~ts ~chunks ~blocks ~session_status
        in
        { transport with Keeper_chat_slack_stream.start_stream; stop_stream }) stream_transport in
    let send_plain ~on_post ~content = begin_post on_post; send_plain ~content in
    let send_blocks ~on_post ~content ~blocks = begin_post on_post; send_blocks ~content ~blocks in
    let pending =
      match approval_registry with
      | None -> (fun ~tool_call_id:_ ~approval_id:_ -> true)
      | Some registry -> Keeper_chat_slack_approval.approval_pending registry ~base_path ~keeper_name
    in
    let prepare_media = Option.map
        (fun snapshot ~base_path:_ ~keeper_name:_ -> Reply_media.For_testing.prepare_with_snapshot ~snapshot)
        file_snapshot
    in
    adapter_loop_with_transport ?prepare_media ~keeper_name ~mentionable ?extra_mentionable
      ~events ?stream_transport ~approval_pending:pending
      ~send_plain ~send_blocks
      ~post_approval:(fun ~pending -> if pending () then post_approval else None)
      ?update_approval ?approval_context ?set_activity_status ?session_turn ?now ?base_path
      ?upload_files ?base_url ?release_reply ?begin_answer ?on_upload ?on_visible_reply ?on_send_result ()
end
