open Masc_tui_core
open Masc_tui_protocol

let max_seen_positions = 4096

let add_seen_position s seen =
  if Fleet_state.Position_set.mem s seen then seen
  else
    let next = Fleet_state.Position_set.add s seen in
    if Fleet_state.Position_set.cardinal next > max_seen_positions then
      match Fleet_state.Position_set.min_elt_opt next with
      | Some oldest -> Fleet_state.Position_set.remove oldest next
      | None -> next
    else next

let empty_model_activity = Fleet_state.Waiting_for_content

let current_model_content buf =
  match buf.Fleet_state.model_activity with
  | Fleet_state.Waiting_for_content | Fleet_state.Response_stopped _ -> None
  | Fleet_state.Receiving_delta channel -> Some channel
  | Fleet_state.Receiving_response { blocks; _ } ->
      List.find_map
        (fun (block : Wire_fleet.model_content_activity) ->
          match block.content_state with
          | Content_observed -> Some block.channel
          | Content_ended -> None)
        blocks

let current_tool buf =
  let receiving_content = Option.is_some (current_model_content buf) in
  List.fold_left
    (fun pending tool ->
      match tool.Fleet_state.tool_state with
      | Fleet_state.Tool_result_pending { model_output_after_close = true } when receiving_content ->
          pending
      | Fleet_state.Tool_pending | Fleet_state.Tool_result_pending _ -> Some tool
      | Fleet_state.Tool_settled | Fleet_state.Tool_unfinished -> pending)
    None buf.Fleet_state.tools

let count_newlines s =
  let n = ref 0 in
  String.iter (fun c -> if Char.equal c '\n' then incr n) s;
  !n

let chat_scroll_delta_for_text ~prev_text ~next_text =
  let d = count_newlines next_text - count_newlines prev_text in
  if d > 0 then d else 0

let apply_chat_history ~observed_at ~keeper (page : Wire_fleet.chat_history_page)
    t =
  let chat_histories =
    let held =
      Option.value ~default:Observed.unreported
        (Fleet_state.String_map.find_opt keeper t.Fleet_state.chat_histories)
    in
    Fleet_state.String_map.add keeper
      (Observed.settle (Observed.answer ~observed_at page) held)
      t.Fleet_state.chat_histories
  in
  let chat_streams =
    match Fleet_state.String_map.find_opt keeper t.Fleet_state.chat_streams with
    | Some b when (not b.Fleet_state.terminal_seen) && (b.Fleet_state.from_observer || not b.Fleet_state.active) ->
        let op_ids = Fleet_state.buffer_operation_ids b in
        let retired_by_history =
          Fleet_roster.has_persisted_op_match Wire_fleet.terminal_operation page.messages op_ids
          || (b.Fleet_state.tool_only_settled
              && Fleet_roster.has_persisted_op_match Wire_fleet.tool_operation page.messages op_ids)
        in
        if retired_by_history then
          let retired =
            {
              b with
              Fleet_state.active = false;
              ended = true;
              terminal_seen = true;
              interrupting = false;
              tools = Fleet_turns.retire_pending_tools b.Fleet_state.tools;
            }
          in
          Fleet_state.String_map.add keeper retired t.Fleet_state.chat_streams
        else t.Fleet_state.chat_streams
    | Some _ | None -> t.Fleet_state.chat_streams
  in
  { t with Fleet_state.chat_histories; chat_streams }

let chat_queue_for ~keeper t =
  Option.value (Fleet_state.String_map.find_opt keeper t.Fleet_state.chat_queues)
    ~default:{ Fleet_state.operations = []; running_batch = None; read = Observed.unreported }

let set_chat_queue ~keeper queue t =
  { t with Fleet_state.chat_queues = Fleet_state.String_map.add keeper queue t.Fleet_state.chat_queues }

let queue_read_slot (queue : Fleet_state.chat_queue) = Observed.without_value queue.Fleet_state.read

let note_model_content current (event : Wire_fleet.model_content_activity) =
  let compare = Wire_chat_journal.compare_response_owner in
  let start () = Some (Fleet_state.Receiving_response { owner = event.owner; blocks = [ event ] }) in
  match current with
  | Fleet_state.Waiting_for_content | Fleet_state.Receiving_delta _ -> start ()
  | Fleet_state.Response_stopped owner ->
      if compare event.owner owner > 0 then start () else None
  | Fleet_state.Receiving_response { owner; blocks } ->
      let order = compare event.owner owner in
      if order < 0 then None
      else if order > 0 then start ()
      else
        let same_block (block : Wire_fleet.model_content_activity) =
          Int.equal block.block_index event.block_index
        in
        match blocks with
        | latest :: _ when same_block latest
                           && latest.content_state = event.content_state
                           && latest.channel = event.channel ->
            Some current
        | _ :: _ | [] -> (
            match List.find_opt same_block blocks with
            | Some block when block.content_state = Content_ended || block.channel <> event.channel ->
                None
            | Some _ | None ->
                Some (Fleet_state.Receiving_response
                  { owner; blocks = event :: List.filter (fun block -> not (same_block block)) blocks }))

let stop_model_response current owner =
  match current with
  | Fleet_state.Receiving_response { owner = prev; _ } ->
      if Wire_chat_journal.compare_response_owner owner prev = 0 then
        Fleet_state.Response_stopped owner
      else current
  | Fleet_state.Response_stopped _ -> current
  | Fleet_state.Waiting_for_content | Fleet_state.Receiving_delta _ -> Fleet_state.Response_stopped owner

(* A tool start ends delta activity that names no response; a known response
   keeps its owner. *)
let end_unowned_activity = function
  | Fleet_state.Waiting_for_content | Fleet_state.Receiving_delta _ -> Fleet_state.Waiting_for_content
  | (Fleet_state.Receiving_response _ | Fleet_state.Response_stopped _) as current -> current

let retire_model_activity = function
  | Fleet_state.Waiting_for_content | Fleet_state.Receiving_delta _ -> Fleet_state.Waiting_for_content
  | Fleet_state.Receiving_response { owner; _ } | Fleet_state.Response_stopped owner -> Fleet_state.Response_stopped owner

let note_unscoped_delta current channel delta =
  match current with
  | Fleet_state.Waiting_for_content | Fleet_state.Receiving_delta _ ->
      if String.equal delta "" then current else Fleet_state.Receiving_delta channel
  | Fleet_state.Receiving_response _ | Fleet_state.Response_stopped _ -> current

let model_response_owner = function
  | Fleet_state.Receiving_response { owner; _ } | Fleet_state.Response_stopped owner -> Some owner
  | Fleet_state.Waiting_for_content | Fleet_state.Receiving_delta _ -> None

let admit_model_bytes b owner =
  match owner, model_response_owner b.Fleet_state.model_activity with
  | Wire_chat_journal.Observed_response incoming, Some current
    when Wire_chat_journal.compare_response_owner incoming current < 0 -> Cut_reply.Drop
  | (Wire_chat_journal.Observed_response _ | Server_text), _ ->
      Cut_reply.admit b.Fleet_state.text_ownership owner

let close_tool_block tool =
  match tool.Fleet_state.tool_state with
  | Fleet_state.Tool_pending ->
      { tool with Fleet_state.tool_state = Fleet_state.Tool_result_pending { model_output_after_close = false } }
  | Fleet_state.Tool_result_pending _ | Fleet_state.Tool_settled | Fleet_state.Tool_unfinished -> tool

(* A provider can emit text after a tool block closes, before the tool runs.
   That text takes display precedence while it is open. A later provider
   scope starts after the earlier tool batch has returned. *)
let tool_from_earlier_scope ~stream_scope tool =
  Option.exists (fun scope -> scope < stream_scope) tool.Fleet_state.stream_scope

let retire_tool_from_earlier_scope ~stream_scope tool =
  if tool_from_earlier_scope ~stream_scope tool then Fleet_turns.retire_pending_tool tool
  else tool

let start_model_response b ~content_generation ~stream_scope =
  let current = model_response_owner b.Fleet_state.model_activity in
  let owner = { Wire_chat_journal.content_generation; stream_scope } in
  let order = Option.map (Wire_chat_journal.compare_response_owner owner) current in
  if Option.exists (fun n -> n < 0) order then b
  else
    match Cut_reply.admit b.Fleet_state.text_ownership (Observed_response owner) with
    | Cut_reply.Drop -> b
    | Append text_ownership when order = Some 0 -> { b with Fleet_state.text_ownership }
    | Append text_ownership ->
        let tools =
          match current with
          | Some prior when prior.content_generation < content_generation ->
              Fleet_turns.retire_pending_tools b.Fleet_state.tools
          | Some _ | None -> List.map (retire_tool_from_earlier_scope ~stream_scope) b.Fleet_state.tools
        in
        { b with Fleet_state.model_activity = Fleet_state.Receiving_response { owner; blocks = [] };
          text_ownership; tools }

let note_tool_during_model_output ~stream_scope tool =
  if tool_from_earlier_scope ~stream_scope tool then
    Fleet_turns.retire_pending_tool tool
  else
    match tool.Fleet_state.tool_state with
    | Fleet_state.Tool_result_pending { model_output_after_close = false } ->
        { tool with Fleet_state.tool_state = Fleet_state.Tool_result_pending { model_output_after_close = true } }
    | Fleet_state.Tool_pending | Fleet_state.Tool_result_pending _ | Fleet_state.Tool_settled | Fleet_state.Tool_unfinished -> tool

let rec note_tools_during_model_output ~stream_scope = function
  | [] -> []
  | tool :: rest as tools ->
      let next = note_tool_during_model_output ~stream_scope tool in
      let next_rest = note_tools_during_model_output ~stream_scope rest in
      if next == tool && next_rest == rest then tools else next :: next_rest

(* The bytes of a delta are the evidence that output followed a closed tool.
   The bridge writes one activity line per content block, so a block that was
   already open when the tool closed has no second line to say it kept going. *)
let note_tools_during_delta ~delta (owner : Wire_chat_journal.response_owner option) tools =
  match owner with
  | Some owner when not (String.equal delta "") ->
      note_tools_during_model_output ~stream_scope:owner.stream_scope tools
  | Some _ | None -> tools

let fresh_stream_buffer ~from_observer ~operation_id ~request_id =
  {
    request_id;
    operation_id;
    Fleet_state.execution_id = None;
    Fleet_state.batch_bindings = [];
    Fleet_state.turn_ref = None;
    Fleet_state.run_started = false;
    Fleet_state.interrupting = false;
    Fleet_state.text = "";
    Fleet_state.text_ownership = Cut_reply.fresh_ownership;
    Fleet_state.thinking = "";
    Fleet_state.model_activity = empty_model_activity;
    Fleet_state.tools = [];
    Fleet_state.attachments = [];
    Fleet_state.active_runtime_id = None;
    Fleet_state.attempt_index = None;
    Fleet_state.retry_notice = None;
    Fleet_state.checkpoint_notice = None;
    Fleet_state.protocol_warning = None;
    Fleet_state.active = true;
    Fleet_state.ended = false;
    Fleet_state.terminal_seen = false;
    Fleet_state.tool_only_settled = false;
    Fleet_state.last_error = None;
    from_observer;
    Fleet_state.seen_positions = Fleet_state.Position_set.empty;
  }

let start_chat_stream ~keeper ~request_id t =
  let buf =
    fresh_stream_buffer ~from_observer:false ~operation_id:None ~request_id
  in
  {
    t with
    Fleet_state.chat_streams = Fleet_state.String_map.add keeper buf t.Fleet_state.chat_streams;
    esc_attempted_operation_ids =
      Fleet_state.String_map.remove keeper t.Fleet_state.esc_attempted_operation_ids;
  }

let merge_opt_op prev_op incoming_op =
  match incoming_op with Some _ as x -> x | None -> prev_op

let is_explicit_execution_start = function
  | Wire_fleet.Chunk_run_started _
  | Wire_fleet.Chunk_runtime_attempt_started _ ->
      true
  | Wire_fleet.Chunk_accepted { state = Keeper_chat_operation.State_name.Running; _ } -> true
  | Wire_fleet.Chunk_accepted
      {
        state =
          ( Keeper_chat_operation.State_name.Queued
          | Keeper_chat_operation.State_name.Succeeded
          | Keeper_chat_operation.State_name.Failed
          | Keeper_chat_operation.State_name.Cancelled );
        _;
      }
  | Wire_fleet.Chunk_provider_retry _
  | Wire_fleet.Chunk_continuation_checkpoint _
  | Wire_fleet.Chunk_native_tool_progress _
  | Wire_fleet.Chunk_tool_approval_event _
  | Wire_fleet.Chunk_stream_protocol_error _
  | Wire_fleet.Chunk_text_delta _
  | Wire_fleet.Chunk_thinking_delta _
  | Wire_fleet.Chunk_thinking_snapshot _
  | Wire_fleet.Chunk_model_content _
  | Wire_fleet.Chunk_model_response_start _
  | Wire_fleet.Chunk_model_response_stop _
  | Wire_fleet.Chunk_tool_start _
  | Wire_fleet.Chunk_tool_args _
  | Wire_fleet.Chunk_tool_block_end _
  | Wire_fleet.Chunk_tool_end _
  | Wire_fleet.Chunk_tool_quarantined _
  | Wire_fleet.Chunk_batch_bound _
  | Wire_fleet.Chunk_external_effect_completed _
  | Wire_fleet.Chunk_attachment _
  | Wire_fleet.Chunk_media_delta _
  | Wire_fleet.Chunk_reply_details _
  | Wire_fleet.Chunk_turn_done _
  | Wire_fleet.Chunk_run_cancelled _
  | Wire_fleet.Chunk_error _
  | Wire_fleet.Chunk_ignored ->
      false

let is_queued_acceptance = function
  | Wire_fleet.Chunk_accepted { state = Keeper_chat_operation.State_name.Queued; _ } -> true
  | Wire_fleet.Chunk_accepted
      {
        state =
          ( Keeper_chat_operation.State_name.Running
          | Keeper_chat_operation.State_name.Succeeded
          | Keeper_chat_operation.State_name.Failed
          | Keeper_chat_operation.State_name.Cancelled );
        _;
      }
  | Wire_fleet.Chunk_run_started _
  | Wire_fleet.Chunk_runtime_attempt_started _
  | Wire_fleet.Chunk_provider_retry _
  | Wire_fleet.Chunk_continuation_checkpoint _
  | Wire_fleet.Chunk_native_tool_progress _
  | Wire_fleet.Chunk_tool_approval_event _
  | Wire_fleet.Chunk_stream_protocol_error _
  | Wire_fleet.Chunk_text_delta _
  | Wire_fleet.Chunk_thinking_delta _
  | Wire_fleet.Chunk_thinking_snapshot _
  | Wire_fleet.Chunk_model_content _
  | Wire_fleet.Chunk_model_response_start _
  | Wire_fleet.Chunk_model_response_stop _
  | Wire_fleet.Chunk_tool_start _
  | Wire_fleet.Chunk_tool_args _
  | Wire_fleet.Chunk_tool_block_end _
  | Wire_fleet.Chunk_tool_end _
  | Wire_fleet.Chunk_tool_quarantined _
  | Wire_fleet.Chunk_batch_bound _
  | Wire_fleet.Chunk_external_effect_completed _
  | Wire_fleet.Chunk_attachment _
  | Wire_fleet.Chunk_media_delta _
  | Wire_fleet.Chunk_reply_details _
  | Wire_fleet.Chunk_turn_done _
  | Wire_fleet.Chunk_run_cancelled _
  | Wire_fleet.Chunk_error _
  | Wire_fleet.Chunk_ignored ->
      false

let buffer_matches_operation ~operation_id (b : Fleet_state.chat_stream_buffer) =
  String.equal b.Fleet_state.request_id operation_id
  || Option.equal String.equal b.Fleet_state.operation_id (Some operation_id)

let stream_matches_key ~from_observer ~request_id (b : Fleet_state.chat_stream_buffer) =
  if from_observer then buffer_matches_operation ~operation_id:request_id b
  else String.equal b.Fleet_state.request_id request_id

(* Activity frames annotate the matching live buffer. They cannot admit a
   request, replace another buffer, or reopen a settled stream. *)
let update_live_stream ~from_observer ~keeper ~request_id ~operation_id update t
    =
  match Fleet_state.String_map.find_opt keeper t.Fleet_state.chat_streams with
  | Some b
    when b.Fleet_state.active
         && Bool.equal b.Fleet_state.from_observer from_observer
         && stream_matches_key ~from_observer ~request_id b
         && Option.for_all
              (fun id -> Option.for_all (String.equal id) b.Fleet_state.operation_id)
              operation_id ->
      let updated = update b in
      if updated == b then t
      else
        { t with Fleet_state.chat_streams = Fleet_state.String_map.add keeper updated t.Fleet_state.chat_streams }
  | Some _ | None -> t

let update_model_activity ~from_observer ~keeper ~request_id ~operation_id
    update t =
  update_live_stream ~from_observer ~keeper ~request_id ~operation_id
    (fun b ->
      let model_activity = update b.Fleet_state.model_activity in
      if model_activity == b.Fleet_state.model_activity then b else { b with Fleet_state.model_activity })
    t

let update_stream_tool ~from_observer ~keeper ~request_id ~operation_id
    ~tool_use_id update t =
  update_live_stream ~from_observer ~keeper ~request_id ~operation_id
    (fun b ->
      let tools =
        List.map
          (fun tool ->
            if String.equal tool.Fleet_state.tool_use_id tool_use_id then update tool else tool)
          b.Fleet_state.tools
      in
      { b with Fleet_state.tools })
    t

let apply_thinking b ~operation_id ~owner ~thought ~update =
  match admit_model_bytes b (Observed_response owner) with
  | Cut_reply.Drop -> b
  | Append text_ownership ->
      { b with
        Fleet_state.operation_id = merge_opt_op b.Fleet_state.operation_id operation_id;
        run_started = true;
        thinking = update b.Fleet_state.thinking thought;
        text_ownership;
        model_activity = note_unscoped_delta b.Fleet_state.model_activity Content_thinking thought;
        tools = note_tools_during_delta ~delta:thought (Some owner) b.Fleet_state.tools;
        retry_notice = None;
        active = true }

let protocol_warning kind = function
  | Some reason -> kind ^ ": " ^ reason
  | None -> kind

let apply_chat_stream_chunk_core ~from_observer ~allow_takeover ~keeper
    ~request_id ~operation_id_hint chunk t =
  match chunk with
  | Wire_fleet.Chunk_ignored -> t
  | Wire_fleet.Chunk_model_content { operation_id; activity } ->
      update_live_stream ~from_observer ~keeper ~request_id ~operation_id
        (fun b ->
          match note_model_content b.Fleet_state.model_activity activity with
          | None -> b
          | Some model_activity ->
              let tools =
                match activity.content_state with
                | Content_observed ->
                    note_tools_during_model_output ~stream_scope:activity.owner.stream_scope
                      b.Fleet_state.tools
                | Content_ended -> b.Fleet_state.tools
              in
              if model_activity == b.Fleet_state.model_activity && tools == b.Fleet_state.tools
              then b else { b with Fleet_state.model_activity; tools })
        t
  | Wire_fleet.Chunk_model_response_start { operation_id; content_generation; stream_scope } ->
      update_live_stream ~from_observer ~keeper ~request_id ~operation_id
        (fun b -> start_model_response b ~content_generation ~stream_scope) t
  | Wire_fleet.Chunk_model_response_stop { operation_id; owner } ->
      update_model_activity ~from_observer ~keeper ~request_id ~operation_id
        (fun current -> stop_model_response current owner) t
  | Wire_fleet.Chunk_provider_retry { operation_id; runtime_id; attempt; max_retries; retry_delay_ms; error_status } ->
      update_live_stream ~from_observer ~keeper ~request_id ~operation_id
        (fun buf ->
          let runtime = Option.fold ~none:"" ~some:(fun id -> id ^ " · ") runtime_id in
          let status = Option.fold ~none:"" ~some:(Printf.sprintf "HTTP %d · ") error_status in
          let retry_notice = Some (Printf.sprintf "%s%sretry %d/%d (%dms)"
              runtime status attempt max_retries retry_delay_ms) in
          { buf with Fleet_state.active_runtime_id = merge_opt_op buf.Fleet_state.active_runtime_id runtime_id; retry_notice }) t
  | Wire_fleet.Chunk_continuation_checkpoint { operation_id; message; request_id = checkpoint_request } ->
      if Option.for_all (String.equal request_id) checkpoint_request then
        update_live_stream ~from_observer ~keeper ~request_id ~operation_id
          (fun buf -> { buf with Fleet_state.checkpoint_notice = Some message }) t
      else t
  | Wire_fleet.Chunk_native_tool_progress { operation_id; tool_use_id; tool_name; progress_label } ->
      update_stream_tool ~from_observer ~keeper ~request_id ~operation_id ~tool_use_id
        (fun tool ->
          match tool.Fleet_state.tool_state with
          | Fleet_state.Tool_pending | Fleet_state.Tool_result_pending _ ->
              { tool with Fleet_state.progress_label = Some progress_label;
                          tool_name = Option.value tool_name ~default:tool.Fleet_state.tool_name }
          | Fleet_state.Tool_unfinished | Fleet_state.Tool_settled -> tool) t
  | Wire_fleet.Chunk_tool_approval_event
      { operation_id; tool_use_id; tool_name; status_label; refresh_approvals = _ } ->
      update_live_stream ~from_observer ~keeper ~request_id ~operation_id
        (fun b ->
          let is_open_tool tool =
            match tool.Fleet_state.tool_state with
            | Fleet_state.Tool_pending | Fleet_state.Tool_result_pending _ -> true
            | Fleet_state.Tool_unfinished | Fleet_state.Tool_settled -> false
          in
          let matches_exact (tool : Fleet_state.active_tool_call) =
            String.equal tool.Fleet_state.tool_use_id tool_use_id
            || Option.equal String.equal tool.Fleet_state.provider_tool_call_id (Some tool_use_id)
          in
          let has_exact = List.exists matches_exact b.Fleet_state.tools in
          let matched_fallback = ref false in
          let tools =
            List.map
              (fun tool ->
                let hit =
                  if has_exact then matches_exact tool
                  else
                    (not !matched_fallback)
                    && is_open_tool tool
                    &&
                    match tool_name with
                    | Some name -> String.equal tool.Fleet_state.tool_name name
                    | None ->
                        Option.equal String.equal tool.Fleet_state.progress_label
                          (Some "awaiting approval")
                in
                if hit then (
                  matched_fallback := true;
                  match tool.Fleet_state.tool_state with
                  | Fleet_state.Tool_pending | Fleet_state.Tool_result_pending _ ->
                      {
                        tool with
                        Fleet_state.progress_label = Some status_label;
                        tool_name = Option.value tool_name ~default:tool.Fleet_state.tool_name;
                      }
                  | Fleet_state.Tool_unfinished | Fleet_state.Tool_settled -> tool)
                else tool)
              b.Fleet_state.tools
          in
          { b with Fleet_state.tools })
        t
  | Wire_fleet.Chunk_stream_protocol_error { operation_id; kind; reason } ->
      update_live_stream ~from_observer ~keeper ~request_id ~operation_id
        (fun buf -> { buf with Fleet_state.protocol_warning = Some (protocol_warning kind reason) }) t
  | Wire_fleet.Chunk_tool_quarantined { operation_id; tool_use_id; kind; reason } ->
      update_live_stream ~from_observer ~keeper ~request_id ~operation_id
        (fun buf ->
          let tools = List.map (fun tool ->
              if String.equal tool.Fleet_state.tool_use_id tool_use_id then Fleet_turns.retire_pending_tool tool else tool)
            buf.Fleet_state.tools in
          { buf with tools; Fleet_state.protocol_warning = Some (protocol_warning kind reason) }) t
  | Wire_fleet.Chunk_tool_block_end { operation_id; tool_use_id } ->
      update_stream_tool ~from_observer ~keeper ~request_id ~operation_id ~tool_use_id
        close_tool_block t
  | Wire_fleet.Chunk_batch_bound { operation_id; execution_id } ->
      update_live_stream ~from_observer ~keeper ~request_id
        ~operation_id:(Some operation_id)
        (fun b ->
          let batch_bindings =
            if
              List.exists
                (fun (m, e) ->
                  String.equal m operation_id && String.equal e execution_id)
                b.Fleet_state.batch_bindings
            then b.Fleet_state.batch_bindings
            else (operation_id, execution_id) :: b.Fleet_state.batch_bindings
          in
          { b with Fleet_state.execution_id = Some execution_id; batch_bindings })
        t
  | Wire_fleet.Chunk_external_effect_completed { operation_id } ->
      update_live_stream ~from_observer ~keeper ~request_id ~operation_id
        (fun b -> { b with Fleet_state.tool_only_settled = true })
        t
  | Wire_fleet.Chunk_attachment { operation_id; attachment; _ } ->
      let img = Wire_fleet.retained_image_of_attachment attachment in
      let append_unique (b : Fleet_state.chat_stream_buffer) =
        let exists =
          List.exists
            (fun (x : Wire_fleet.retained_image) ->
              String.equal x.media_path img.media_path
              || (Option.is_some x.attachment_id
                 && Option.equal String.equal x.attachment_id img.attachment_id))
            b.Fleet_state.attachments
        in
        if exists then b else { b with Fleet_state.attachments = b.Fleet_state.attachments @ [ img ] }
      in
      update_live_stream ~from_observer ~keeper ~request_id ~operation_id
        append_unique t
  | Wire_fleet.Chunk_media_delta { operation_id; mime_type; url; attachment_id; _ } ->
      let path_opt =
        match url, attachment_id with
        | Some u, _ when not (String.equal (String.trim u) "") -> Some (String.trim u)
        | _, Some id when not (String.equal (String.trim id) "") ->
            Some (Wire_attachment.attachment_path id)
        | _ -> None
      in
      (match path_opt with
      | None -> t
      | Some media_path ->
          let img : Wire_fleet.retained_image =
            {
              media_path;
              caption = None;
              mime_type = Some mime_type;
              attachment_id;
              width = None;
              height = None;
              bytes = None;
              filename = None;
              kind = Wire_attachment.kind_of_mime mime_type;
            }
          in
          let append_unique (b : Fleet_state.chat_stream_buffer) =
            let exists =
              List.exists
                (fun (x : Wire_fleet.retained_image) ->
                  String.equal x.media_path img.media_path
                  || (Option.is_some x.attachment_id
                     && Option.equal String.equal x.attachment_id img.attachment_id))
                b.Fleet_state.attachments
            in
            if exists then b else { b with Fleet_state.attachments = b.Fleet_state.attachments @ [ img ] }
          in
          update_live_stream ~from_observer ~keeper ~request_id ~operation_id
            append_unique t)
  | ( Wire_fleet.Chunk_accepted _
    | Wire_fleet.Chunk_run_started _
    | Wire_fleet.Chunk_runtime_attempt_started _
    | Wire_fleet.Chunk_text_delta _
    | Wire_fleet.Chunk_thinking_delta _
    | Wire_fleet.Chunk_thinking_snapshot _
    | Wire_fleet.Chunk_tool_start _
    | Wire_fleet.Chunk_tool_args _
    | Wire_fleet.Chunk_tool_end _
    | Wire_fleet.Chunk_reply_details _
    | Wire_fleet.Chunk_turn_done _
    | Wire_fleet.Chunk_run_cancelled _
    | Wire_fleet.Chunk_error _ ) as chunk -> (
      let t =
        if from_observer then t
        else
          match chunk with
          | Wire_fleet.Chunk_accepted { control_token = Some tok; _ } ->
              Fleet_turns.update_chat_control_token ~keeper ~token:tok t
          | Wire_fleet.Chunk_accepted { control_token = None; _ }
          | Wire_fleet.Chunk_run_started _
          | Wire_fleet.Chunk_runtime_attempt_started _
          | Wire_fleet.Chunk_provider_retry _
          | Wire_fleet.Chunk_continuation_checkpoint _
          | Wire_fleet.Chunk_native_tool_progress _
          | Wire_fleet.Chunk_tool_approval_event _
          | Wire_fleet.Chunk_stream_protocol_error _
          | Wire_fleet.Chunk_text_delta _
          | Wire_fleet.Chunk_thinking_delta _
          | Wire_fleet.Chunk_thinking_snapshot _
          | Wire_fleet.Chunk_model_content _
          | Wire_fleet.Chunk_model_response_start _
          | Wire_fleet.Chunk_model_response_stop _
          | Wire_fleet.Chunk_tool_start _
          | Wire_fleet.Chunk_tool_args _
          | Wire_fleet.Chunk_tool_block_end _
          | Wire_fleet.Chunk_tool_end _
          | Wire_fleet.Chunk_tool_quarantined _
          | Wire_fleet.Chunk_batch_bound _
          | Wire_fleet.Chunk_external_effect_completed _
          | Wire_fleet.Chunk_attachment _
          | Wire_fleet.Chunk_media_delta _
          | Wire_fleet.Chunk_reply_details _
          | Wire_fleet.Chunk_turn_done _
          | Wire_fleet.Chunk_run_cancelled _
          | Wire_fleet.Chunk_error _
          | Wire_fleet.Chunk_ignored ->
              t
      in
      let prev_opt =
        match Fleet_state.String_map.find_opt keeper t.Fleet_state.chat_streams with
        | Some b
          when stream_matches_key ~from_observer ~request_id b
               && Bool.equal b.Fleet_state.from_observer from_observer ->
            Some b
        | Some b
          when (not from_observer)
               && b.Fleet_state.from_observer
               && String.equal b.Fleet_state.request_id request_id ->
            if is_queued_acceptance chunk || b.Fleet_state.ended then None
            else Some { b with Fleet_state.from_observer = false }
        | Some b ->
            if
              allow_takeover
              && (not (is_queued_acceptance chunk))
              && ((not b.Fleet_state.active) || is_explicit_execution_start chunk)
            then
              Some
                (fresh_stream_buffer ~from_observer
                   ~operation_id:operation_id_hint ~request_id)
            else None
        | None ->
            if is_queued_acceptance chunk then None
            else
              Some
                (fresh_stream_buffer ~from_observer
                   ~operation_id:operation_id_hint ~request_id)
      in
      match prev_opt with
      | None -> t
      | Some prev when prev.Fleet_state.ended -> t
      | Some prev ->
          let updated =
            match chunk with
            | Wire_fleet.Chunk_accepted { operation_id; state; _ } ->
                let run_started =
                  prev.Fleet_state.run_started
                  ||
                  match state with
                  | Keeper_chat_operation.State_name.Running -> true
                  | Keeper_chat_operation.State_name.Queued
                  | Keeper_chat_operation.State_name.Succeeded
                  | Keeper_chat_operation.State_name.Failed
                  | Keeper_chat_operation.State_name.Cancelled ->
                      false
                in
                let active =
                  match state with
                  | Keeper_chat_operation.State_name.Running -> true
                  | Keeper_chat_operation.State_name.Queued -> prev.Fleet_state.run_started
                  | Keeper_chat_operation.State_name.Succeeded
                  | Keeper_chat_operation.State_name.Failed
                  | Keeper_chat_operation.State_name.Cancelled ->
                      false
                in
                (* The head's state is the operation's when the submit
                   was taken. A settled operation's head is followed by its
                   replay and then its run's end, which ends the stream
                   (RFC-agui-1-0-conformance D2 「응답 머리」), so the head
                   ends nothing. *)
                { prev with Fleet_state.operation_id = Some operation_id; run_started; active }
            | Wire_fleet.Chunk_run_started { operation_id } ->
                {
                  prev with
                  Fleet_state.operation_id = merge_opt_op prev.Fleet_state.operation_id operation_id;
                  run_started = true;
                  text = "";
                  text_ownership = Cut_reply.fresh_ownership;
                  thinking = "";
                  model_activity = empty_model_activity;
                  tools = Fleet_turns.retire_pending_tools prev.Fleet_state.tools;
                  retry_notice = None;
                  checkpoint_notice = None;
                  protocol_warning = None;
                  active = true;
                }
            | Wire_fleet.Chunk_runtime_attempt_started
                { operation_id; runtime_id; attempt_index } ->
                {
                  prev with
                  Fleet_state.operation_id = merge_opt_op prev.Fleet_state.operation_id operation_id;
                  run_started = true;
                  text = "";
                  text_ownership = Cut_reply.retire_attempt prev.Fleet_state.text_ownership;
                  thinking = "";
                  model_activity = retire_model_activity prev.Fleet_state.model_activity;
                  tools = Fleet_turns.retire_pending_tools prev.Fleet_state.tools;
                  active_runtime_id =
                    (match runtime_id with
                    | Some _ as r -> r
                    | None -> prev.Fleet_state.active_runtime_id);
                  attempt_index =
                    (match attempt_index with
                    | Some _ as i -> i
                    | None -> prev.Fleet_state.attempt_index);
                  retry_notice = None;
                  active = true;
                }
            | Wire_fleet.Chunk_text_delta { operation_id; delta; owner } -> (
                match admit_model_bytes prev owner with
                | Cut_reply.Append text_ownership ->
                    let response_owner =
                      match owner with
                      | Wire_chat_journal.Observed_response response -> Some response
                      | Wire_chat_journal.Server_text -> None
                    in
                    {
                      prev with
                      Fleet_state.operation_id = merge_opt_op prev.Fleet_state.operation_id operation_id;
                      run_started = true;
                      text = prev.Fleet_state.text ^ delta;
                      text_ownership;
                      model_activity =
                        note_unscoped_delta prev.Fleet_state.model_activity Content_text delta;
                      tools = note_tools_during_delta ~delta response_owner prev.Fleet_state.tools;
                      retry_notice = None;
                      active = true;
                    }
                | Cut_reply.Drop -> prev)
            | Wire_fleet.Chunk_thinking_delta { operation_id; delta; owner } ->
                apply_thinking prev ~operation_id ~owner ~thought:delta ~update:( ^ )
            | Wire_fleet.Chunk_thinking_snapshot { operation_id; snapshot; owner } ->
                apply_thinking prev ~operation_id ~owner ~thought:snapshot ~update:(fun _ snapshot -> snapshot)
            | Wire_fleet.Chunk_tool_start { stream_scope = Some scope; _ }
              when Option.exists
                     (fun (current : Wire_chat_journal.response_owner) ->
                        scope < current.stream_scope)
                     (model_response_owner prev.Fleet_state.model_activity) ->
                prev
            | Wire_fleet.Chunk_tool_start
                {
                  operation_id;
                  tool_use_id;
                  provider_tool_call_id;
                  stream_scope;
                  tool_name;
                  args_preview;
                } ->
                let entry =
                  {
                    tool_use_id;
                    provider_tool_call_id;
                    stream_scope;
                    tool_name;
                    Fleet_state.execution_id = None;
                    args_preview;
                    Fleet_state.tool_state = Fleet_state.Tool_pending;
                    Fleet_state.suspended_state = None;
                    Fleet_state.progress_label = None;
                    Fleet_state.ok = None;
                    Fleet_state.output_preview = None;
                  }
                in
                let tools =
                  List.filter_map
                    (fun tool ->
                      if String.equal tool.Fleet_state.tool_use_id tool_use_id then None
                      else
                        let tool =
                          match stream_scope with
                          | Some stream_scope -> retire_tool_from_earlier_scope ~stream_scope tool
                          | None -> tool
                        in
                        Some tool)
                    prev.Fleet_state.tools
                  @ [ entry ]
                in
                {
                  prev with
                  Fleet_state.operation_id = merge_opt_op prev.Fleet_state.operation_id operation_id;
                  run_started = true;
                  model_activity = end_unowned_activity prev.Fleet_state.model_activity;
                  tools;
                  retry_notice = None;
                  active = true;
                }
            | Wire_fleet.Chunk_tool_args
                { operation_id; tool_use_id; arguments } ->
                let tools =
                  List.map
                    (fun (c : Fleet_state.active_tool_call) ->
                      if String.equal c.Fleet_state.tool_use_id tool_use_id then
                        let args_preview =
                          match arguments with
                          | Wire_fleet.Args_replaced text -> Some text
                          | Wire_fleet.Args_appended delta ->
                              Some (Option.value c.Fleet_state.args_preview ~default:"" ^ delta)
                        in
                        { c with Fleet_state.args_preview }
                      else c)
                    prev.Fleet_state.tools
                in
                {
                  prev with
                  Fleet_state.operation_id = merge_opt_op prev.Fleet_state.operation_id operation_id;
                  run_started = true;
                  tools;
                  active = true;
                }
            | Wire_fleet.Chunk_tool_end
                {
                  operation_id;
                  tool_use_id;
                  tool_name;
                  execution_id;
                  ok;
                  output_preview;
                } ->
                let found =
                  List.exists
                    (fun (c : Fleet_state.active_tool_call) ->
                      String.equal c.Fleet_state.tool_use_id tool_use_id)
                    prev.Fleet_state.tools
                in
                let tools =
                  if found then
                    List.map
                      (fun (c : Fleet_state.active_tool_call) ->
                        if String.equal c.Fleet_state.tool_use_id tool_use_id then
                          {
                            c with
                            Fleet_state.tool_name =
                              Option.value tool_name ~default:c.Fleet_state.tool_name;
                            execution_id =
                              (match execution_id with
                              | Some _ as x -> x
                              | None -> c.Fleet_state.execution_id);
                            tool_state = Fleet_state.Tool_settled;
                            ok =
                              (match ok with Some _ as x -> x | None -> c.Fleet_state.ok);
                            output_preview =
                              (match output_preview with
                              | Some _ as x -> x
                              | None -> c.Fleet_state.output_preview);
                          }
                        else c)
                      prev.Fleet_state.tools
                  else
                    prev.Fleet_state.tools
                    @ [
                        {
                          tool_use_id;
                          Fleet_state.provider_tool_call_id = None;
                          Fleet_state.stream_scope = None;
                          Fleet_state.tool_name = Option.value tool_name ~default:"tool";
                          execution_id;
                          Fleet_state.args_preview = None;
                          Fleet_state.tool_state = Fleet_state.Tool_settled;
                          Fleet_state.suspended_state = None;
                          Fleet_state.progress_label = None;
                          ok;
                          output_preview;
                        };
                      ]
                in
                {
                  prev with
                  Fleet_state.operation_id = merge_opt_op prev.Fleet_state.operation_id operation_id;
                  run_started = true;
                  tools;
                  active = true;
                }
            | Wire_fleet.Chunk_reply_details
                { operation_id; reply; turn_ref; turn_outcome } ->
                let tool_only =
                  Option.equal String.equal turn_outcome (Some "external_effect_completed")
                  || Option.equal String.equal turn_outcome (Some "no_visible_reply")
                in
                let text =
                  if tool_only || String.equal (String.trim reply) "" then prev.Fleet_state.text
                  else reply
                in
                {
                  prev with
                  Fleet_state.operation_id = merge_opt_op prev.Fleet_state.operation_id operation_id;
                  turn_ref =
                    (match turn_ref with
                    | Some _ as tr -> tr
                    | None -> prev.Fleet_state.turn_ref);
                  run_started = true;
                  text;
                  tool_only_settled = prev.Fleet_state.tool_only_settled || tool_only;
                  model_activity = retire_model_activity prev.Fleet_state.model_activity;
                  active = true;
                }
            | Wire_fleet.Chunk_turn_done { operation_id; turn_ref; reply } ->
                let text =
                  match reply with
                  | Some r when not (String.equal (String.trim r) "") -> r
                  | Some _ | None -> prev.Fleet_state.text
                in
                {
                  prev with
                  Fleet_state.operation_id = merge_opt_op prev.Fleet_state.operation_id operation_id;
                  turn_ref =
                    (match turn_ref with
                    | Some _ as tr -> tr
                    | None -> prev.Fleet_state.turn_ref);
                  text;
                  active = false;
                  ended = true;
                  terminal_seen = true;
                  interrupting = false;
                  tools = Fleet_turns.retire_pending_tools prev.Fleet_state.tools;
                }
            | Wire_fleet.Chunk_run_cancelled { operation_id } ->
                (* Cancelled while queued: before any turn, or between a
                   continuation's turns, whose text stays. There is no error
                   to show. *)
                {
                  prev with
                  Fleet_state.operation_id = merge_opt_op prev.Fleet_state.operation_id operation_id;
                  active = false;
                  ended = true;
                  terminal_seen = true;
                  interrupting = false;
                  tools = Fleet_turns.retire_pending_tools prev.Fleet_state.tools;
                }
            | Wire_fleet.Chunk_error { operation_id; message; code = _ } ->
                {
                  prev with
                  Fleet_state.operation_id = merge_opt_op prev.Fleet_state.operation_id operation_id;
                  active = false;
                  ended = true;
                  terminal_seen = true;
                  interrupting = false;
                  last_error = Some message;
                  tools = Fleet_turns.retire_pending_tools prev.Fleet_state.tools;
                }
            | Wire_fleet.Chunk_model_content _
            | Wire_fleet.Chunk_model_response_start _
            | Wire_fleet.Chunk_model_response_stop _
            | Wire_fleet.Chunk_provider_retry _
            | Wire_fleet.Chunk_continuation_checkpoint _
            | Wire_fleet.Chunk_native_tool_progress _
            | Wire_fleet.Chunk_tool_approval_event _
            | Wire_fleet.Chunk_stream_protocol_error _
            | Wire_fleet.Chunk_tool_quarantined _
            | Wire_fleet.Chunk_tool_block_end _
            | Wire_fleet.Chunk_batch_bound _
            | Wire_fleet.Chunk_external_effect_completed _
            | Wire_fleet.Chunk_attachment _
            | Wire_fleet.Chunk_media_delta _
            | Wire_fleet.Chunk_ignored -> prev
          in
          let chat_scroll_offset =
            if
              t.Fleet_state.chat_scroll_offset > 0
              && Option.equal String.equal t.Fleet_state.selected_keeper (Some keeper)
            then
              t.Fleet_state.chat_scroll_offset
              + chat_scroll_delta_for_text ~prev_text:prev.Fleet_state.text
                  ~next_text:updated.Fleet_state.text
            else t.Fleet_state.chat_scroll_offset
          in
          {
            t with
            Fleet_state.chat_streams = Fleet_state.String_map.add keeper updated t.Fleet_state.chat_streams;
            chat_scroll_offset;
          })

let record_stream_position ~keeper ~from_observer ~request_id ~position t =
  match position with
  | None -> t
  | Some s -> (
      match Fleet_state.String_map.find_opt keeper t.Fleet_state.chat_streams with
      | Some b
        when Bool.equal b.Fleet_state.from_observer from_observer
             && stream_matches_key ~from_observer ~request_id b ->
          if Fleet_state.Position_set.mem s b.Fleet_state.seen_positions then t
          else
            let updated = { b with Fleet_state.seen_positions = add_seen_position s b.Fleet_state.seen_positions } in
            { t with Fleet_state.chat_streams = Fleet_state.String_map.add keeper updated t.Fleet_state.chat_streams }
      | Some _ | None -> t)

let apply_chat_stream_chunk ?(allow_takeover = false) ?position ~keeper ~request_id
    chunk t =
  let is_dup =
    match position, Fleet_state.String_map.find_opt keeper t.Fleet_state.chat_streams with
    | Some s, Some b
      when String.equal b.Fleet_state.request_id request_id && Fleet_state.Position_set.mem s b.Fleet_state.seen_positions ->
        true
    | Some _, Some _ | Some _, None | None, (Some _ | None) -> false
  in
  if is_dup then t
  else
    let next =
      apply_chat_stream_chunk_core ~from_observer:false ~allow_takeover ~keeper
        ~request_id ~operation_id_hint:None chunk t
    in
    if next == t then next
    else record_stream_position ~keeper ~from_observer:false ~request_id ~position next

let is_observer_ghost_chunk = function
  | Wire_fleet.Chunk_ignored
  | Wire_fleet.Chunk_turn_done _
  | Wire_fleet.Chunk_run_cancelled _
  | Wire_fleet.Chunk_reply_details _
  | Wire_fleet.Chunk_external_effect_completed _
  | Wire_fleet.Chunk_batch_bound _
  | Wire_fleet.Chunk_error _ ->
      true
  | Wire_fleet.Chunk_accepted
      {
        state =
          ( Keeper_chat_operation.State_name.Queued
          | Keeper_chat_operation.State_name.Succeeded
          | Keeper_chat_operation.State_name.Failed
          | Keeper_chat_operation.State_name.Cancelled );
        _;
      } ->
      true
  | Wire_fleet.Chunk_accepted
      { state = Keeper_chat_operation.State_name.Running; _ }
  | Wire_fleet.Chunk_run_started _
  | Wire_fleet.Chunk_runtime_attempt_started _
  | Wire_fleet.Chunk_provider_retry _
  | Wire_fleet.Chunk_continuation_checkpoint _
  | Wire_fleet.Chunk_native_tool_progress _
  | Wire_fleet.Chunk_tool_approval_event _
  | Wire_fleet.Chunk_stream_protocol_error _
  | Wire_fleet.Chunk_text_delta _
  | Wire_fleet.Chunk_thinking_delta _
  | Wire_fleet.Chunk_thinking_snapshot _
  | Wire_fleet.Chunk_model_content _
  | Wire_fleet.Chunk_model_response_start _
  | Wire_fleet.Chunk_model_response_stop _
  | Wire_fleet.Chunk_tool_start _
  | Wire_fleet.Chunk_tool_args _
  | Wire_fleet.Chunk_tool_block_end _
  | Wire_fleet.Chunk_tool_end _
  | Wire_fleet.Chunk_tool_quarantined _
  | Wire_fleet.Chunk_attachment _
  | Wire_fleet.Chunk_media_delta _ ->
      false

let apply_observer_chat_stream_chunk ~keeper ~operation_id ~position chunk t =
  match chunk with
  | Wire_fleet.Chunk_ignored -> t
  | Wire_fleet.Chunk_accepted _
  | Wire_fleet.Chunk_run_started _
  | Wire_fleet.Chunk_runtime_attempt_started _
  | Wire_fleet.Chunk_provider_retry _
  | Wire_fleet.Chunk_continuation_checkpoint _
  | Wire_fleet.Chunk_native_tool_progress _
  | Wire_fleet.Chunk_tool_approval_event _
  | Wire_fleet.Chunk_stream_protocol_error _
  | Wire_fleet.Chunk_text_delta _
  | Wire_fleet.Chunk_thinking_delta _
  | Wire_fleet.Chunk_thinking_snapshot _
  | Wire_fleet.Chunk_model_content _
  | Wire_fleet.Chunk_model_response_start _
  | Wire_fleet.Chunk_model_response_stop _
  | Wire_fleet.Chunk_tool_start _
  | Wire_fleet.Chunk_tool_args _
  | Wire_fleet.Chunk_tool_block_end _
  | Wire_fleet.Chunk_tool_end _
  | Wire_fleet.Chunk_tool_quarantined _
  | Wire_fleet.Chunk_batch_bound _
  | Wire_fleet.Chunk_external_effect_completed _
  | Wire_fleet.Chunk_attachment _
  | Wire_fleet.Chunk_media_delta _
  | Wire_fleet.Chunk_reply_details _
  | Wire_fleet.Chunk_turn_done _
  | Wire_fleet.Chunk_run_cancelled _
  | Wire_fleet.Chunk_error _ ->
      let apply_on base =
        apply_chat_stream_chunk_core ~from_observer:true ~allow_takeover:true
          ~keeper ~request_id:operation_id
          ~operation_id_hint:(Some operation_id) chunk base
        |> record_stream_position ~keeper ~from_observer:true
             ~request_id:operation_id ~position
      in
      let is_seen b =
        match position with
        | Some s -> Fleet_state.Position_set.mem s b.Fleet_state.seen_positions
        | None -> false
      in
      let is_same_batch_sibling (b : Fleet_state.chat_stream_buffer) =
        match b.Fleet_state.execution_id with
        | None -> false
        | Some exec_id ->
            String.equal exec_id operation_id
            || List.exists
                 (fun (m, e) ->
                   String.equal m operation_id && String.equal e exec_id)
                 b.Fleet_state.batch_bindings
      in
      let record_batch_binding ~member_id ~exec_id (b : Fleet_state.chat_stream_buffer) =
        if
          List.exists
            (fun (m, e) -> String.equal m member_id && String.equal e exec_id)
            b.Fleet_state.batch_bindings
        then b
        else { b with Fleet_state.batch_bindings = (member_id, exec_id) :: b.Fleet_state.batch_bindings }
      in
      (match Fleet_state.String_map.find_opt keeper t.Fleet_state.chat_streams with
      | Some b when (not b.Fleet_state.from_observer) && b.Fleet_state.active ->
          (* Active direct POST /chat/stream owns this keeper's live buffer. *)
          t
      | Some b when buffer_matches_operation ~operation_id b ->
          if b.Fleet_state.terminal_seen || is_seen b then t
          else if b.Fleet_state.from_observer && b.Fleet_state.active then apply_on t
          else if is_queued_acceptance chunk then t
          else
            (* Direct stream ended on transport EOF/error or epoch detach
               without a terminal frame (or observer buffer was detached):
               hand off ownership to observer SSE while keeping accumulated
               text, thinking, tools, text_ownership, and seen_positions intact. *)
            let resumed =
              {
                b with
                Fleet_state.operation_id = Some operation_id;
                from_observer = true;
                active = true;
                ended = false;
                last_error = None;
                tools = Fleet_turns.reopen_suspended_tools b.Fleet_state.tools;
              }
            in
            let t_resumed =
              {
                t with
                Fleet_state.chat_streams = Fleet_state.String_map.add keeper resumed t.Fleet_state.chat_streams;
              }
            in
            apply_on t_resumed
      | Some b when b.Fleet_state.from_observer && b.Fleet_state.active -> (
          match chunk with
          | Wire_fleet.Chunk_batch_bound
              { operation_id = member_id; execution_id = exec_id } ->
              (* Remember sibling batch bindings arriving on other members of
                 this batch (even before the active buffer receives its own
                 [Batch_bound]) so later [Chunk_runtime_attempt_started] frames
                 from any sibling in an N>=2 batch never reset this buffer. *)
              let updated = record_batch_binding ~member_id ~exec_id b in
              if updated == b then t
              else
                {
                  t with
                  Fleet_state.chat_streams = Fleet_state.String_map.add keeper updated t.Fleet_state.chat_streams;
                }
          | Wire_fleet.Chunk_accepted _
          | Wire_fleet.Chunk_run_started _
          | Wire_fleet.Chunk_runtime_attempt_started _
          | Wire_fleet.Chunk_provider_retry _
          | Wire_fleet.Chunk_continuation_checkpoint _
          | Wire_fleet.Chunk_native_tool_progress _
          | Wire_fleet.Chunk_tool_approval_event _
          | Wire_fleet.Chunk_stream_protocol_error _
          | Wire_fleet.Chunk_text_delta _
          | Wire_fleet.Chunk_thinking_delta _
          | Wire_fleet.Chunk_thinking_snapshot _
          | Wire_fleet.Chunk_model_content _
          | Wire_fleet.Chunk_model_response_start _
          | Wire_fleet.Chunk_model_response_stop _
          | Wire_fleet.Chunk_tool_start _
          | Wire_fleet.Chunk_tool_args _
          | Wire_fleet.Chunk_tool_block_end _
          | Wire_fleet.Chunk_tool_end _
          | Wire_fleet.Chunk_tool_quarantined _
          | Wire_fleet.Chunk_external_effect_completed _
          | Wire_fleet.Chunk_attachment _
          | Wire_fleet.Chunk_media_delta _
          | Wire_fleet.Chunk_reply_details _
          | Wire_fleet.Chunk_turn_done _
          | Wire_fleet.Chunk_run_cancelled _
          | Wire_fleet.Chunk_error _
          | Wire_fleet.Chunk_ignored ->
              if is_same_batch_sibling b then t
              else if is_explicit_execution_start chunk then apply_on t
              else t)
      | Some _ | None ->
          if is_observer_ghost_chunk chunk then t else apply_on t)

let clear_inactive_chat_stream_error ~keeper t =
  match Fleet_state.String_map.find_opt keeper t.Fleet_state.chat_streams with
  | Some b when (not b.Fleet_state.active) && Option.is_some b.Fleet_state.last_error ->
      if
        String.equal (String.trim b.Fleet_state.text) ""
        && String.equal (String.trim b.Fleet_state.thinking) ""
        && b.Fleet_state.tools = []
      then { t with Fleet_state.chat_streams = Fleet_state.String_map.remove keeper t.Fleet_state.chat_streams }
      else
        let next = { b with Fleet_state.last_error = None } in
        { t with Fleet_state.chat_streams = Fleet_state.String_map.add keeper next t.Fleet_state.chat_streams }
  | Some _ | None -> t

let finish_chat_stream ~keeper ~request_id ~error t =
  match Fleet_state.String_map.find_opt keeper t.Fleet_state.chat_streams with
  | Some b when (not b.Fleet_state.from_observer) && String.equal b.Fleet_state.request_id request_id ->
      let next =
        {
          b with
          Fleet_state.active = false;
          ended = true;
          interrupting = false;
          tools = Fleet_turns.suspend_pending_tools b.Fleet_state.tools;
          last_error =
            (match error with Some _ as e -> e | None -> b.Fleet_state.last_error);
        }
      in
      {
        t with
        Fleet_state.chat_streams = Fleet_state.String_map.add keeper next t.Fleet_state.chat_streams;
        esc_attempted_operation_ids =
          Fleet_state.String_map.remove keeper t.Fleet_state.esc_attempted_operation_ids;
      }
  | Some _ | None -> t

let detach_chat_streams t =
  {
    t with
    Fleet_state.chat_queues = Fleet_state.String_map.empty;
    esc_attempted_turn_tokens = Fleet_state.String_map.empty;
    esc_attempted_operation_ids = Fleet_state.String_map.empty;
    interrupting_turn_tokens = Fleet_state.String_map.empty;
    chat_streams =
      Fleet_state.String_map.map
        (fun (b : Fleet_state.chat_stream_buffer) ->
          if b.Fleet_state.active then
            { b with Fleet_state.active = false; ended = true; interrupting = false;
                     tools = Fleet_turns.suspend_pending_tools b.Fleet_state.tools }
          else b)
        t.Fleet_state.chat_streams;
  }
