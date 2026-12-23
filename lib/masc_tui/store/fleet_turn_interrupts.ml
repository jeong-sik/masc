let active_stream_for_operation ~keeper ~operation_id t =
  match Fleet_state.String_map.find_opt keeper t.Fleet_state.chat_streams with
  | Some b as found
    when b.Fleet_state.active
         && (String.equal b.Fleet_state.request_id operation_id
            || Option.equal String.equal b.Fleet_state.operation_id (Some operation_id)) ->
      found
  | Some _ | None -> None

let set_operation_interrupting ~keeper ~operation_id ~interrupting t =
  match active_stream_for_operation ~keeper ~operation_id t with
  | Some b ->
      let next = { b with Fleet_state.interrupting } in
      { t with Fleet_state.chat_streams = Fleet_state.String_map.add keeper next t.Fleet_state.chat_streams }
  | None -> t

let is_operation_interrupting ~keeper ~operation_id t =
  Option.exists (fun b -> b.Fleet_state.interrupting)
    (active_stream_for_operation ~keeper ~operation_id t)

let mark_turn_interrupting ~keeper ~interrupt_token t =
  {
    t with
    Fleet_state.interrupting_turn_tokens =
      Fleet_state.String_map.add keeper interrupt_token t.Fleet_state.interrupting_turn_tokens;
  }

let is_turn_interrupting ~keeper ~interrupt_token t =
  match Fleet_state.String_map.find_opt keeper t.Fleet_state.interrupting_turn_tokens with
  | Some tok -> String.equal tok interrupt_token
  | None -> false

let clear_turn_interrupting ~keeper ~interrupt_token t =
  if is_turn_interrupting ~keeper ~interrupt_token t then
    {
      t with
      Fleet_state.interrupting_turn_tokens =
        Fleet_state.String_map.remove keeper t.Fleet_state.interrupting_turn_tokens;
    }
  else t

let mark_esc_interrupt_attempted_turn ~keeper ~interrupt_token t =
  {
    t with
    Fleet_state.esc_attempted_turn_tokens =
      Fleet_state.String_map.add keeper interrupt_token t.Fleet_state.esc_attempted_turn_tokens;
  }

let is_esc_interrupt_attempted_turn ~keeper ~interrupt_token t =
  match Fleet_state.String_map.find_opt keeper t.Fleet_state.esc_attempted_turn_tokens with
  | Some tok -> String.equal tok interrupt_token
  | None -> false

let mark_esc_interrupt_attempted_op ~keeper ~operation_id t =
  {
    t with
    Fleet_state.esc_attempted_operation_ids =
      Fleet_state.String_map.add keeper operation_id t.Fleet_state.esc_attempted_operation_ids;
  }

let is_esc_interrupt_attempted_op ~keeper ~operation_id t =
  match Fleet_state.String_map.find_opt keeper t.Fleet_state.esc_attempted_operation_ids with
  | Some op -> String.equal op operation_id
  | None -> false
