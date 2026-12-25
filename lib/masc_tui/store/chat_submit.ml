open Masc_tui_core
open Masc_tui_protocol

type steer_refusal =
  | Steer_turn_not_cuttable
  | Steer_no_turn_row
  | Steer_no_control_token

type steer_resolution =
  | Steer_own of { control_token : string; operation_id : string }
  | Steer_autonomous_turn of { control_token : string; interrupt_token : string }
  | Steer_refused of steer_refusal

let resolve_steer ~keeper (m : Model.t) =
  (* Only direct [Stream_keeper_chat] buffers ([not s.from_observer]) are
     guaranteed to be turns this TUI submitted, and the server keys that
     request's operation by its [request_id]. Without one, the Owner's turn row
     decides. An autonomous turn has no one waiting for its reply, and the
     stimuli it admitted stay queued when it is cut, so it is a steer target.
     A chat operation there is a request another client or Keeper sent
     (#54475 cut a delegated request that way), so it is not. *)
  let with_control_token resolve =
    match Fleet_turns.chat_control_token_for ~keeper m.fleet with
    | Some control_token -> resolve control_token
    | None -> Steer_refused Steer_no_control_token
  in
  match Fleet_state.String_map.find_opt keeper m.fleet.chat_streams with
  | Some s when s.active && not s.from_observer ->
      with_control_token (fun control_token ->
          Steer_own { control_token; operation_id = s.request_id })
  | Some _ | None -> (
      match Fleet_turns.owner_turn_for ~keeper m.fleet with
      | Some { Wire_keeper_turns.lane = Wire_keeper_turns.Lane_proactive; interrupt_token; _ } ->
          (* The Owner names an autonomous turn "autonomous", which the turn
             row decodes to [Lane_proactive]. *)
          with_control_token (fun control_token ->
              Steer_autonomous_turn { control_token; interrupt_token })
      | Some
          {
            Wire_keeper_turns.lane =
              ( Wire_keeper_turns.Lane_chat | Wire_keeper_turns.Lane_maintenance
              | Wire_keeper_turns.Lane_schedule | Wire_keeper_turns.Lane_board
              | Wire_keeper_turns.Lane_task | Wire_keeper_turns.Lane_verification
              | Wire_keeper_turns.Lane_internal );
            _;
          } ->
          (* The Owner's turn row only carries autonomous, chat_operation and
             maintenance. The other lanes come from other sources, so they are
             not read as an autonomous turn here. *)
          Steer_refused Steer_turn_not_cuttable
      | None -> Steer_refused Steer_no_turn_row)

let build_chat_submit_cmd (m : Model.t) (tx : Drafts.pending_message) ~mode
    ~is_btw =
  let req : Wire_chat_submit.chat_submit_request =
    {
      request_id = tx.request_id;
      keeper_name = tx.keeper;
      message = tx.body;
      origin = Wire_chat_submit.Origin_bare;
      mode;
      turn_instructions = None;
      since_seq = None;
      attachments = tx.attachments;
    }
  in
  Cmd.Http_post_stream
    { epoch = m.epoch; req = Cmd.Stream_keeper_chat { request = req; is_btw } }

let start_btw_query ~now ~prompt (m : Model.t) =
  match Rbac_policy.can_chat_with_keeper m.auth_session with
  | Rbac.Denied reason ->
      ( Model.with_toast ~now ~level:Model.Toast_warning
          (Rbac.deny_reason_say reason) m
      , [] )
  | Rbac.Allowed ->
  let trimmed = String.trim prompt in
  if String.equal trimmed "" then Nav_forms.open_inline_modal m Nav.Btw_query
  else
    match Model.target_keeper m with
    | None ->
        ( Model.with_toast ~now ~level:Model.Toast_warning
            (Say.make ~ko:"대상 Keeper를 먼저 선택하세요"
               ~en:"Select a target keeper first")
            m
        , [] )
    | Some keeper ->
        let drafts, request_id =
          Drafts.start_btw ~now ~keeper ~prompt:trimmed m.drafts
        in
        let req : Wire_chat_submit.chat_submit_request =
          {
            request_id;
            keeper_name = keeper;
            message = trimmed;
            origin = Wire_chat_submit.Origin_bare;
            mode = Wire_chat_submit.Follow_up;
            turn_instructions =
              Some "Answer concisely as an ephemeral /btw side-query.";
            since_seq = None;
            attachments = [];
          }
        in
        let nav =
          {
            m.nav with
            overlay = Some (Nav.Inline_action Nav.Btw_query);
            return_overlay = None;
            filter_focused = false;
            btw_scroll_offset = 0;
            modal_edit_cursor = 0;
          }
        in
        let next =
          {
            m with
            nav;
            config = Config_store.cancel_edit_field m.config;
            drafts = Drafts.set_focus false drafts;
            inline_modal = Some (Modal_form.inline_modal_for Nav.Btw_query);
          }
        in
        ( next
        , [
            Cmd.Http_post_stream
              {
                epoch = m.epoch;
                req = Cmd.Stream_keeper_chat { request = req; is_btw = true };
              };
          ] )

let btw_max_scroll (m : Model.t) =
  let body_opt =
    match m.drafts.btw with
    | Drafts.Btw_streaming { buffer; _ } -> Some buffer
    | Drafts.Btw_answered { reply; _ } -> Some reply
    | Drafts.Btw_idle | Drafts.Btw_sending _ | Drafts.Btw_failed _ -> None
  in
  match body_opt with
  | None -> 0
  | Some body ->
      let overlay_h = max 0 (m.viewport.rows - 2) in
      let w = min (max 0 (m.viewport.cols - 4)) 84 in
      let desired_h =
        min (max 13 (overlay_h * 65 / 100)) (max 7 (overlay_h - 4))
      in
      let h = min (max 0 (overlay_h - 2)) desired_h in
      let inner_w = if w >= 2 && h >= 2 then w - 2 else 0 in
      let inner_h = if w >= 2 && h >= 2 then h - 2 else 0 in
      if inner_w <= 0 || inner_h < 3 then 0
      else
        let pad_x = if inner_w >= 48 then 2 else 1 in
        let padded_w = max 1 (inner_w - (2 * pad_x)) in
        let md_h = max 1 (inner_h - 2) in
        let theme = Theme.of_preset m.theme_preset in
        let scrubbed = Chat_secrets.scrub_secrets_in_text body in
        Detail_text.markdown_max_scroll ~theme ~width:padded_w ~height:md_h scrubbed

let queue_intro_rows (m : Model.t) ~keeper =
  let overview_rows =
    match Chat_live_phase.keeper_work_overview ~model:m ~keeper with
    | [] -> 0
    | rows -> List.length rows + 2
  in
  let attention = Attention.count m.attention in
  let attention_rows = if attention > 0 then attention + 2 else 0 in
  overview_rows + attention_rows

type queue_run_next = {
  keeper : string;
  request_id : string;
  body : string;
  interrupt_token : string option;
}

let queue_run_next_target (m : Model.t) =
  if m.nav.queue_scroll_offset <> 0
     || Model.equal_breakpoint m.breakpoint Model.Micro
     || not (Option.equal Nav.equal_overlay m.nav.overlay
               (Some (Nav.Queue_context Nav.Drawer_queue)))
  then None
  else Option.bind (Model.target_keeper m) (fun keeper ->
      let queue = Fleet_chat_stream.chat_queue_for ~keeper m.fleet in
      let body_height = Int.min 24 (m.viewport.rows - 4) - 4 in
      let queue_header = if Option.is_some queue.running_batch then 2 else 1 in
      (* The convenience key applies exclusively to a confirmed queued row. *)
      (match queue.read, queue.operations with
       | Observed.Value { freshness = Observed.Fresh; _ },
         { id; state = Keeper_chat_operation.State_name.Queued; message = Some body; _ } :: _
         when queue_intro_rows m ~keeper + queue_header < body_height
              && not (String.equal (String.trim body) "") ->
           let request_id = Keeper_chat_operation.Operation_id.to_string id in
           let owns_request =
             Drafts.pending_txs_for_keeper ~keeper m.drafts
             |> List.exists (fun (tx : Drafts.pending_message) ->
                    match tx.state with
                    | Drafts.Queued ->
                        Option.equal String.equal tx.operation_id (Some request_id)
                        && String.equal tx.body body
                    | Drafts.Sending | Drafts.Pending_processing | Drafts.Confirming_delivery
                    | Drafts.Interrupting | Drafts.Delivered | Drafts.No_operation_record
                    | Drafts.Failed_retryable _ -> false)
           in
           if not owns_request then None
           else
             let interrupt_token =
               match m.fleet.turns with
               | Observed.Value { freshness = Observed.Fresh; data; _ } ->
                   List.find_map (fun (row : Wire_keeper_turns.keeper_turn_row) ->
                     if not (String.equal keeper row.keeper_name) then None
                     else match row.state with
                       | Wire_keeper_turns.Turn_active turn ->
                           if Fleet_turn_interrupts.is_turn_interrupting ~keeper
                                ~interrupt_token:turn.interrupt_token m.fleet
                           then None
                           else Some turn.interrupt_token
                       | Wire_keeper_turns.Turn_idle | Wire_keeper_turns.Turn_unavailable _ -> None)
                     data
               | Observed.Value { freshness = Observed.Stale; _ } | Observed.Loading _
               | Observed.Absent | Observed.Unreported | Observed.Failed _ -> None
             in
             Some { keeper; request_id; body; interrupt_token }
       | _ -> None) [@warning "-4"])
