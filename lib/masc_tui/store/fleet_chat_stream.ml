open Masc_tui_core
open Masc_tui_protocol
module Buffer = Chat_stream_buffer

let find_stream ~keeper (t : Fleet_state.t) =
  Fleet_state.String_map.find_opt keeper t.chat_streams

let put_stream ~keeper buffer (t : Fleet_state.t) =
  { t with chat_streams = Fleet_state.String_map.add keeper buffer t.chat_streams }

let forget_stopped_operation ~keeper (t : Fleet_state.t) =
  { t with
    esc_attempted_operation_ids =
      Fleet_state.String_map.remove keeper t.esc_attempted_operation_ids }

let is_in_history (page : Wire_chat_history.chat_history_page) (b : Buffer.t) =
  let holds kind =
    Fleet_roster.has_persisted_op_match kind page.messages
      (Fleet_state.buffer_operation_ids b)
  in
  holds Wire_chat_history.terminal_operation
  || (b.tool_only_settled && holds Wire_chat_history.tool_operation)

let apply_chat_history ~observed_at ~keeper page (t : Fleet_state.t) =
  let held =
    Fleet_state.String_map.find_opt keeper t.chat_histories
    |> Option.value ~default:Observed.unreported
  in
  let read = Observed.settle (Observed.answer ~observed_at page) held in
  let t =
    { t with chat_histories = Fleet_state.String_map.add keeper read t.chat_histories }
  in
  match find_stream ~keeper t with
  | Some b
    when (not b.terminal_seen)
         && (b.from_observer || not b.active)
         && is_in_history page b ->
      put_stream ~keeper (Buffer.settle b) t
  | Some _ | None -> t

let chat_queue_for ~keeper (t : Fleet_state.t) : Fleet_state.chat_queue =
  match Fleet_state.String_map.find_opt keeper t.chat_queues with
  | Some queue -> queue
  | None -> { operations = []; running_batch = None; read = Observed.unreported }

let set_chat_queue ~keeper queue (t : Fleet_state.t) =
  { t with chat_queues = Fleet_state.String_map.add keeper queue t.chat_queues }

let queue_read_slot (queue : Fleet_state.chat_queue) = Observed.without_value queue.read

(* Who sends a chunk. A direct request is known by its own id, and the observer
   by the id of the operation it follows. *)
type source = { keeper : string; id : string; from_observer : bool }

let fills { id; from_observer; _ } (b : Buffer.t) =
  Bool.equal b.from_observer from_observer
  && if from_observer then Buffer.belongs_to ~operation_id:id b
     else String.equal b.request_id id

let note source ~operation_id update t =
  match find_stream ~keeper:source.keeper t with
  | Some b
    when b.active && fills source b
         && Option.for_all
              (fun id -> Option.for_all (String.equal id) b.operation_id)
              operation_id ->
      let updated = update b in
      if updated == b then t else put_stream ~keeper:source.keeper updated t
  | Some _ | None -> t

let see_position source position t =
  match find_stream ~keeper:source.keeper t with
  | Some b when fills source b ->
      let seen = Buffer.see position b in
      if seen == b then t else put_stream ~keeper:source.keeper seen t
  | Some _ | None -> t

(* The buffer a run goes on in: the one this source fills, a new one, or none.
   An operation that only waits in the queue has nothing to show, so it opens
   no buffer and takes none over. *)
let stream_for source ~allow_takeover (run : Chat_stream_step.run) t =
  let { keeper; id; from_observer } = source in
  let fresh () =
    let operation_id = if from_observer then Some id else None in
    Some (Buffer.fresh ~from_observer ~operation_id ~request_id:id)
  in
  let opens =
    match run with Queued -> false | Starting | Under_way | Over -> true
  in
  match find_stream ~keeper t with
  | Some b when fills source b -> Some b
  | Some b when (not from_observer) && String.equal b.request_id id ->
      (* The observer went on with this request. Its own stream takes it back. *)
      if opens && not b.ended then Some { b with from_observer = false } else None
  | Some b ->
      let gives_way =
        match run with
        | Queued -> false
        | Starting -> true
        | Under_way | Over -> not b.active
      in
      if allow_takeover && gives_way then fresh () else None
  | None -> if opens then fresh () else None

let count_newlines =
  String.fold_left (fun count char -> if Char.equal char '\n' then count + 1 else count) 0

(* A reader who scrolled up keeps the same lines in view while the reply grows
   below them. *)
let hold_scroll ~keeper ~(before : Buffer.t) ~(after : Buffer.t) (t : Fleet_state.t) =
  if
    t.chat_scroll_offset > 0
    && Option.equal String.equal t.selected_keeper (Some keeper)
  then
    let added = count_newlines after.text - count_newlines before.text in
    { t with chat_scroll_offset = t.chat_scroll_offset + Int.max 0 added }
  else t

let take_control_token source control_token t =
  match control_token with
  | Some token when not source.from_observer ->
      Fleet_turns.update_chat_control_token ~keeper:source.keeper ~token t
  | Some _ | None -> t

let apply source ~allow_takeover (step : Chat_stream_step.t) t =
  match step with
  | Nothing -> t
  | Note { operation_id; update } -> note source ~operation_id update t
  | Bind { member_id; execution_id } ->
      note source ~operation_id:(Some member_id) (Buffer.bind ~member_id ~execution_id) t
  | Move { operation_id; run; control_token; update } -> (
      let t = take_control_token source control_token t in
      match stream_for source ~allow_takeover run t with
      | Some before when not before.ended ->
          let after =
            match update before with
            | None -> before
            | Some updated -> Buffer.name_operation operation_id updated
          in
          hold_scroll ~keeper:source.keeper ~before ~after t
          |> put_stream ~keeper:source.keeper after
      | Some _ | None -> t)

let start_chat_stream ~keeper ~request_id t =
  let buffer = Buffer.fresh ~from_observer:false ~operation_id:None ~request_id in
  put_stream ~keeper buffer t |> forget_stopped_operation ~keeper

let apply_chat_stream_chunk ?(allow_takeover = false) ?position ~keeper ~request_id
    chunk t =
  let source = { keeper; id = request_id; from_observer = false } in
  match find_stream ~keeper t with
  | Some b when String.equal b.request_id request_id && Buffer.saw position b -> t
  | Some _ | None ->
      let step = Chat_stream_step.of_chunk ~request_id chunk in
      let next = apply source ~allow_takeover step t in
      if next == t then t else see_position source position next

let is_queued : Chat_stream_step.t -> bool = function
  | Move { run = Queued; _ } -> true
  | Move { run = Starting | Under_way | Over; _ } | Note _ | Bind _ | Nothing -> false

(* The observer follows another operation while the buffer is receiving. The
   members of a batch run in one execution and each sends the start of it, so
   which member runs where is remembered: a sibling's start would otherwise
   clear the buffer. *)
let apply_beside ~keeper ~operation_id ~take (step : Chat_stream_step.t) b t =
  match step with
  | Bind { member_id; execution_id } ->
      let updated = Buffer.note_batch_member ~member_id ~execution_id b in
      if updated == b then t else put_stream ~keeper updated t
  | Move { run = Starting; _ } ->
      if Buffer.is_batch_sibling ~operation_id b then t else take t
  | Move { run = Queued | Under_way | Over; _ } | Note _ | Nothing -> t

(* The end of a run that nobody saw begin has nothing to show. *)
let apply_unopened ~take (step : Chat_stream_step.t) t =
  match step with
  | Move { run = Starting | Under_way; _ } -> take t
  | Move { run = Queued | Over; _ } | Note _ | Bind _ | Nothing -> t

let apply_observer_chat_stream_chunk ~keeper ~operation_id ~position chunk t =
  let source = { keeper; id = operation_id; from_observer = true } in
  let step = Chat_stream_step.of_chunk ~request_id:operation_id chunk in
  let take t = apply source ~allow_takeover:true step t |> see_position source position in
  match step, find_stream ~keeper t with
  | Nothing, (Some _ | None) -> t
  | (Note _ | Bind _ | Move _), Some b when b.active && not b.from_observer ->
      (* The direct request fills this Keeper's buffer. *)
      t
  | (Note _ | Bind _ | Move _), Some b when Buffer.belongs_to ~operation_id b ->
      if b.terminal_seen || Buffer.saw position b then t
      else if b.active then take t
      else if is_queued step then t
      else put_stream ~keeper (Buffer.resume ~operation_id b) t |> take
  | (Note _ | Bind _ | Move _), Some b when b.active ->
      apply_beside ~keeper ~operation_id ~take step b t
  | (Note _ | Bind _ | Move _), (Some _ | None) -> apply_unopened ~take step t

let clear_inactive_chat_stream_error ~keeper (t : Fleet_state.t) =
  match find_stream ~keeper t with
  | Some ({ active = false; last_error = Some _; _ } as b) ->
      let is_blank text = String.equal (String.trim text) "" in
      if is_blank b.text && is_blank b.thinking && List.is_empty b.tools then
        { t with chat_streams = Fleet_state.String_map.remove keeper t.chat_streams }
      else put_stream ~keeper { b with last_error = None } t
  | Some _ | None -> t

let finish_chat_stream ~keeper ~request_id ~error t =
  match find_stream ~keeper t with
  | Some b when (not b.from_observer) && String.equal b.request_id request_id ->
      let last_error = match error with Some _ -> error | None -> b.last_error in
      put_stream ~keeper { (Buffer.suspend b) with last_error } t
      |> forget_stopped_operation ~keeper
  | Some _ | None -> t

let detach_chat_streams (t : Fleet_state.t) =
  {
    t with
    chat_queues = Fleet_state.String_map.empty;
    esc_attempted_turn_tokens = Fleet_state.String_map.empty;
    esc_attempted_operation_ids = Fleet_state.String_map.empty;
    interrupting_turn_tokens = Fleet_state.String_map.empty;
    chat_streams =
      Fleet_state.String_map.map
        (fun (b : Buffer.t) -> if b.active then Buffer.suspend b else b)
        t.chat_streams;
  }
