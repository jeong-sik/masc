type tool_ref = {
  occurrence : Keeper_chat_events.tool_stream_occurrence;
  tool_call_id : string option;
  tool_call_name : string;
  args_fragments : string list;
}

type content_channel = Public_text | Provider_reasoning

type block_state =
  | Active_tool of tool_ref
  | Active_native_tool of Keeper_chat_events.native_tool
  | Ended_native_tool of Keeper_chat_events.native_tool
  | Occupied_non_tool_block of content_channel option
  | Invalid_tool_block of
      { failed_tool_call_id : string option
      ; quarantined_occurrence : Keeper_chat_events.tool_stream_occurrence option
      ; quarantine_kind : Keeper_chat_events.stream_protocol_error_kind option
      }
  | Invalid_media_block
  | Active_media of
      { media_type : string
      ; chunks : Agent_core.Types.media_chunks
      ; encoded_bytes : int
      }
      (* model-generated media accumulates here across [MediaDelta]
         chunks and is persisted to {!Keeper_chat_media_store} at the block stop,
         emitting a reader-facing URL instead of a byte count. *)

type tool_quarantine =
  { occurrence : Keeper_chat_events.tool_stream_occurrence
  ; kind : Keeper_chat_events.stream_protocol_error_kind
  }

(* What the current stream scope may still do after a provider failure. *)
type scope_disposition =
  | Scope_live
  | Scope_cut
      (* The provider reported an incomplete stream.
         The text and media it streamed stay deliverable,
         and the scope may still close normally (the OpenAI Responses parser
         emits [StreamIncomplete] on [response.incomplete] and then the
         terminal [MessageDelta] and [MessageStop]), so later events of the
         scope are not dropped and [fail_stream] has nothing left to add. One
         scope carries at most one such failure event: Agent Core stops
         reading a stream once it has failed, so the cut arms are not made
         idempotent here. *)
  | Scope_poisoned
      (* The failure invalidates the scope: every later event of it is
         dropped. *)

type state =
  { content_generation : int
  ; blocks_by_index : (int * block_state) list
  ; model_content : (int * content_channel * bool) list
  ; current_stream_scope : int option
  ; stream_phase : Keeper_stream_phase.t
  ; scope_disposition : scope_disposition
  ; current_message_has_text : bool
  ; last_completed_message_has_text : bool
  ; last_completed_stream_scope : int option
  ; message_open : bool
  ; current_provider_message_id : string option
  ; current_message_start :
      (string * string * Agent_core.Types.api_usage option) option
  ; finalized_tools : tool_ref list
  ; tool_quarantines : tool_quarantine list
  ; committed_tools : Keeper_chat_events.tool_stream_occurrence list
  ; max_wire_bytes : int
        (* Read once per stream. [Keeper_chat_media_store.max_wire_bytes]
           resolves an env var on every call, so reading it again at finalize
           could reject a payload the chunk path had already accepted, from an
           operator edit landing mid-stream (#24018). *)
  }

type translated_event = {
  bridge_state : state;
  chat_events : Keeper_chat_events.keeper_chat_event list;
}

let diagnostic_provider_id = function
  | Some provider_id -> provider_id
  | None -> "<provider-id-absent>"
;;

let empty_state ?(generation=0) () =
  { content_generation = generation
  ; blocks_by_index = []
  ; model_content = []
  ; current_stream_scope = None
  ; stream_phase = Keeper_stream_phase.Accepting_content
  ; scope_disposition = Scope_live
  ; current_message_has_text = false
  ; last_completed_message_has_text = false
  ; last_completed_stream_scope = None
  ; message_open = false
  ; current_provider_message_id = None
  ; current_message_start = None
  ; finalized_tools = []
  ; tool_quarantines = []
  ; committed_tools = []
  ; max_wire_bytes = Keeper_chat_media_store.max_wire_bytes ()
  }

let reset_runtime_attempt_state state =
  { state with
    blocks_by_index = []
  ; model_content = []
  ; current_stream_scope = None
  ; stream_phase = Keeper_stream_phase.Accepting_content
  ; scope_disposition = Scope_live
  ; current_message_has_text = false
  ; last_completed_message_has_text = false
  ; last_completed_stream_scope = None
  ; message_open = false
  ; current_provider_message_id = None
  ; current_message_start = None
  }
;;

let enter_stream_scope state stream_scope =
  match state.current_stream_scope with
  | Some current when current = stream_scope -> state
  | None -> { state with current_stream_scope = Some stream_scope }
  | Some _ ->
    { state with
      blocks_by_index = []
    ; model_content = []
    ; current_stream_scope = Some stream_scope
    ; stream_phase = Keeper_stream_phase.Accepting_content
    ; scope_disposition = Scope_live
    ; current_message_has_text = false
    ; message_open = false
    ; current_provider_message_id = None
    ; current_message_start = None
    }
;;

let terminal_message_had_text state =
  if state.message_open
  then state.current_message_has_text
  else state.last_completed_message_has_text

let terminal_text_scope state =
  if state.message_open then
    if state.current_message_has_text then state.current_stream_scope else None
  else if state.last_completed_message_has_text
          && state.last_completed_stream_scope = state.current_stream_scope then
    state.last_completed_stream_scope
  else None

let stream_block_for_index bridge_state index =
  List.assoc_opt index bridge_state.blocks_by_index

let replace_block bridge_state index block =
  { bridge_state with
    blocks_by_index =
      (index, block) :: List.remove_assoc index bridge_state.blocks_by_index
  }

let invalidate_block ?quarantined_occurrence ?quarantine_kind bridge_state index
    ~failed_tool_call_id =
  replace_block bridge_state index
    (Invalid_tool_block
       { failed_tool_call_id; quarantined_occurrence; quarantine_kind })

let invalidate_media_block bridge_state index =
  replace_block bridge_state index Invalid_media_block

let remove_block bridge_state index =
  { bridge_state with
    blocks_by_index = List.remove_assoc index bridge_state.blocks_by_index
  }

let occupy_non_tool_index ?channel bridge_state index =
  match stream_block_for_index bridge_state index with
  | None | Some (Occupied_non_tool_block None) ->
      replace_block bridge_state index (Occupied_non_tool_block channel)
  | Some (Active_tool _) | Some (Active_native_tool _) | Some (Ended_native_tool _)
  | Some (Occupied_non_tool_block _) | Some (Invalid_tool_block _) | Some (Invalid_media_block)
  | Some (Active_media _) -> bridge_state

let tool_start_is_replay existing tool =
  Option.equal String.equal existing.tool_call_id tool.tool_call_id
  && String.equal existing.tool_call_name tool.tool_call_name

let append_tool_args ~snapshot tool args =
  { tool with
    args_fragments = if snapshot then [ args ] else args :: tool.args_fragments
  }

let same_occurrence
    (left : Keeper_chat_events.tool_stream_occurrence)
    (right : Keeper_chat_events.tool_stream_occurrence) =
  Int.equal left.Keeper_chat_events.stream_scope right.stream_scope
  && Int.equal left.block_index right.block_index

let occurrence_is_quarantined state occurrence =
  List.exists
    (fun { occurrence = recorded; kind = _ } ->
       same_occurrence recorded occurrence)
    state.tool_quarantines
  || List.exists
       (fun (_, block) ->
          match block with
          | Invalid_tool_block { quarantined_occurrence = Some recorded; _ } ->
            same_occurrence recorded occurrence
          | Active_tool _
          | Active_native_tool _
          | Ended_native_tool _
          | Occupied_non_tool_block _
          | Invalid_tool_block { quarantined_occurrence = None; _ }
          | Invalid_media_block
          | Active_media _ -> false)
       state.blocks_by_index
;;

let first_quarantine_kind state occurrence =
  match
    List.find_opt
      (fun quarantine -> same_occurrence quarantine.occurrence occurrence)
      state.tool_quarantines
  with
  | Some quarantine -> Some quarantine.kind
  | None ->
    List.find_map
      (fun (_, block) ->
         match block with
         | Invalid_tool_block
             { quarantined_occurrence = Some recorded
             ; quarantine_kind = Some kind
             ; _
             }
           when same_occurrence recorded occurrence -> Some kind
         | Active_tool _
         | Active_native_tool _
         | Ended_native_tool _
         | Occupied_non_tool_block _
         | Invalid_tool_block _
         | Invalid_media_block
         | Active_media _ -> None)
      state.blocks_by_index
;;

let remember_tool_quarantines state ~kind tools =
  let tool_quarantines =
    List.fold_left
      (fun quarantines (tool : tool_ref) ->
         if
           List.exists
             (fun (quarantine : tool_quarantine) ->
                same_occurrence quarantine.occurrence tool.occurrence)
             quarantines
         then quarantines
         else { occurrence = tool.occurrence; kind } :: quarantines)
      state.tool_quarantines tools
  in
  { state with tool_quarantines }
;;

let finalized_tool_for_occurrence state
    (occurrence : Keeper_chat_events.tool_stream_occurrence) =
  List.find_opt
    (fun (finalized : tool_ref) ->
       same_occurrence finalized.occurrence occurrence)
    state.finalized_tools

let remember_finalized_tool state (tool : tool_ref) =
  if
    List.exists
      (fun (finalized : tool_ref) ->
         same_occurrence finalized.occurrence tool.occurrence)
      state.finalized_tools
  then state
  else { state with finalized_tools = tool :: state.finalized_tools }

let stream_start_is_tool ~index ~content_type ~tool_id ~tool_name =
  Agent_core.Llm_provider.Streaming.sse_event_is_deliverable_progress_signal
    (Agent_core.Types.ContentBlockStart
       { index; content_type; tool_id; tool_name })

let stream_start_is_media content_type =
  String.equal content_type "image"
  || String.equal content_type "audio"
  || String.equal content_type "document"
;;

let has_any_tool_identity ~tool_id ~tool_name =
  match tool_id, tool_name with
  | None, None -> false
  | _ -> true
;;

let protocol_error ?index ?tool_call_id ?event_type ?reason ?raw_bytes kind =
  Keeper_chat_events.Agent_core_stream_protocol_error
    { kind
    ; quarantined_occurrence = None
    ; index
    ; tool_call_id
    ; event_type
    ; reason
    ; raw_bytes
    }

(* Whether a broken stream takes the row of this call: only when the call has
   no result. *)
let loses_row state occurrence =
  not
    (Tool_dispatch_laws.keeps_tool_row
       (List.exists (same_occurrence occurrence) state.committed_tools)
       Tool_dispatch_laws.Cut_off)

(* The one place that names a row in an error, which removes it for every
   reader. An error on a call whose row stays is reported without its name. *)
let tool_row_error state ?occurrence ~index ?tool_call_id ~reason kind =
  let quarantined_occurrence =
    match occurrence with
    | Some occurrence when loses_row state occurrence -> Some occurrence
    | Some _ | None -> None
  in
  Keeper_chat_events.Agent_core_stream_protocol_error
    { kind
    ; quarantined_occurrence
    ; index = Some index
    ; tool_call_id
    ; event_type = None
    ; reason = Some reason
    ; raw_bytes = None
    }

let message_start_equal
    (left_id, left_model, left_usage)
    (right_id, right_model, right_usage) =
  String.equal left_id right_id
  && String.equal left_model right_model
  && Option.equal ( = ) left_usage right_usage
;;

let tools_in_current_scope state =
  let current_scope = state.current_stream_scope in
  let active =
    state.blocks_by_index
    |> List.filter_map (fun (_, block) ->
      match block with
      | Active_tool tool -> Some tool
      | Active_native_tool _
      | Ended_native_tool _
      | Occupied_non_tool_block _
      | Invalid_tool_block _
      | Active_media _
      | Invalid_media_block -> None)
  in
  let finalized =
    state.finalized_tools
    |> List.filter (fun (tool : tool_ref) ->
      Option.equal Int.equal current_scope (Some tool.occurrence.stream_scope))
  in
  (active @ finalized)
  |> List.filter (fun (tool : tool_ref) ->
    not (occurrence_is_quarantined state tool.occurrence))
  |> List.sort_uniq (fun (left : tool_ref) (right : tool_ref) ->
    let scope =
      Int.compare left.occurrence.stream_scope right.occurrence.stream_scope
    in
    if scope <> 0
    then scope
    else Int.compare left.occurrence.block_index right.occurrence.block_index)
;;

let record_tool_result state occurrence =
  { state with committed_tools = occurrence :: state.committed_tools }
;;

(* Activity is separate from body bytes: it preserves the exact producer
   occurrence after the reader-facing text projection discards block indices.
   Headers do not establish activity, and duplicate/unknown stops say nothing. *)
let model_content_event bridge_state ~stream_scope ~index ~channel state =
  Keeper_chat_events.Model_content_activity
    { content_generation = bridge_state.content_generation
    ; content_scope = stream_scope
    ; content_index = index
    ; content_provider_message_id = bridge_state.current_provider_message_id
    ; channel = (match channel with Public_text -> Model_text | Provider_reasoning -> Model_thinking)
    ; state
    }
;;

(* The tool occurrences of the current scope that will get no result: they have
   none recorded and no failure has quarantined them. *)
let tools_owed_a_result state =
  List.filter
    (fun (tool : tool_ref) -> loses_row state tool.occurrence)
    (tools_in_current_scope state)
;;

(* The ends of the model blocks the current scope observed and left open. *)
let open_content_ends state =
  match state.current_stream_scope with
  | None -> []
  | Some stream_scope ->
      state.model_content
      |> List.sort (fun (left,_,_) (right,_,_) -> Int.compare left right)
      |> List.filter_map (fun (index,channel,active) ->
          if active then Some (model_content_event state ~stream_scope ~index
            ~channel Keeper_chat_events.Content_ended) else None)
;;

let poison_scope ?(retire_content = true) state ~kind ~reason =
  let tools = tools_owed_a_result state in
  let chat_events =
    match tools with
    | [] -> [ protocol_error ~reason kind ]
    | tools ->
      List.map
        (fun (tool : tool_ref) ->
           tool_row_error state ~occurrence:tool.occurrence
             ~index:tool.occurrence.block_index
             ?tool_call_id:tool.tool_call_id ~reason kind)
        tools
  in
  let blocks_by_index =
    List.map
      (fun (index, block) ->
         match block with
         | Active_tool tool when loses_row state tool.occurrence ->
           ( index
           , Invalid_tool_block
               { failed_tool_call_id = tool.tool_call_id
               ; quarantined_occurrence = Some tool.occurrence
               ; quarantine_kind = Some kind
               } )
         | Active_tool _
         | Occupied_non_tool_block _
         | Active_native_tool _
         | Ended_native_tool _
         | Invalid_tool_block _
         | Active_media _
         | Invalid_media_block -> index, block)
      state.blocks_by_index
  in
  (* Poisoning makes later scope events inadmissible. Retire only the model
     blocks this scope actually observed; this is an activity boundary, not
     a provider MessageStop or a Keeper turn completion. *)
  let content_ends = if retire_content then open_content_ends state else [] in
  let state = remember_tool_quarantines state ~kind tools in
  { bridge_state =
      { state with
        blocks_by_index
      ; scope_disposition = Scope_poisoned
      ; message_open = false
      ; model_content = if retire_content then
          List.map (fun (index,channel,_) -> index,channel,false) state.model_content
        else state.model_content
      }
  ; chat_events = chat_events @ content_ends
  }
;;

let poison_scope_with state ~kind ~reason ~diagnostic extra_events =
  let took_rows = tools_owed_a_result state <> [] in
  let poisoned = poison_scope state ~kind ~reason in
  { poisoned with
    chat_events =
      (if took_rows then poisoned.chat_events
       else match poisoned.chat_events with
         | _old_diagnostic :: activity_ends -> diagnostic :: activity_ends
         | [] -> [ diagnostic ]) @ extra_events
  }
;;

let cut_tool_scope state ~reason =
  let quarantined =
    poison_scope ~retire_content:false state
      ~kind:Keeper_chat_events.Sse_stream_incomplete ~reason
  in
  { bridge_state =
      { quarantined.bridge_state with
        scope_disposition = Scope_cut
      ; message_open = state.message_open
      }
  ; chat_events =
      if tools_owed_a_result state = [] then [] else quarantined.chat_events
  }
;;

(* Whether a provider stream is open and still owes its end: an event of the
   current scope arrived and its message has not stopped. A request the
   provider refused before streaming leaves no scope when it was the first of
   its attempt, and otherwise the scope of the response before it, whose
   message stopped. *)
let stream_is_unfinished state =
  match state.current_stream_scope, state.stream_phase with
  | None, Keeper_stream_phase.(Accepting_content | Stop_reason_seen _ | Message_stopped)
  | Some _, Keeper_stream_phase.Message_stopped -> false
  | Some _, Keeper_stream_phase.(Accepting_content | Stop_reason_seen _) -> true
;;

(* What an attempt that is being replaced still owes the record. A tool
   occurrence without a result is superseded. With none of those, a stream
   that was open and never stopped is reported here: [fail_stream] reads only
   the last attempt of a turn, and the state it would read is reset at this
   boundary. An attempt that reported its own failure, cut or poisoned, has
   been diagnosed once. *)
let abandon_previous_scope state =
  if tools_owed_a_result state <> []
  then
    poison_scope state
      ~kind:Keeper_chat_events.Tool_attempt_superseded
      ~reason:"tool occurrence superseded by a new runtime attempt"
  else (
    match state.scope_disposition with
    | Scope_cut | Scope_poisoned -> { bridge_state = state; chat_events = [] }
    | Scope_live ->
      if stream_is_unfinished state
      then
        poison_scope state
          ~kind:Keeper_chat_events.Sse_stream_incomplete
          ~reason:"stream left unfinished when a new runtime attempt started"
      else { bridge_state = state; chat_events = [] })
;;

let start_runtime_attempt ?runtime_id ?attempt_index ~previous_scope state =
  let terminalized =
    match previous_scope with
    | Keeper_chat_events.Preserve_previous_scope ->
      { bridge_state = state; chat_events = [] }
    | Keeper_chat_events.Abandon_previous_scope -> abandon_previous_scope state
  in
  { bridge_state = reset_runtime_attempt_state terminalized.bridge_state
  ; chat_events =
      terminalized.chat_events
      @ [ Keeper_chat_events.Agent_core_runtime_attempt_started
            { runtime_id; attempt_index }
        ]
  }
;;

(* The Completion path calls this when the last attempt ended in error, and
   the cancellation path when the stream was cancelled. An attempt that
   already reported its own failure, cut or poisoned, has been diagnosed once.
   Of the rest, an incomplete stream is reported only for a stream that was
   open: a turn also fails with none open, and then no stream ended early.
   A tool occurrence that will get no result is quarantined either way. *)
let fail_stream state ~reason =
  match state.scope_disposition with
  | Scope_cut | Scope_poisoned -> { bridge_state = state; chat_events = [] }
  | Scope_live ->
    if stream_is_unfinished state || tools_owed_a_result state <> []
    then
      poison_scope state ~kind:Keeper_chat_events.Sse_stream_incomplete ~reason
    else { bridge_state = state; chat_events = [] }
;;

let reject_non_input_tool_delta ~stream_scope ~index ~delta_kind bridge_state =
  let reject ~occurrence ~tool_call_id =
    let reason =
      Printf.sprintf "non-input %s delta arrived for a tool-use block" delta_kind
    in
    Some
      { bridge_state =
          invalidate_block ~quarantined_occurrence:occurrence
            ~quarantine_kind:Keeper_chat_events.Tool_delta_invalid_kind
            bridge_state index ~failed_tool_call_id:tool_call_id
      ; chat_events =
          [ tool_row_error bridge_state ~occurrence
              ~index ?tool_call_id ~reason
              Keeper_chat_events.Tool_delta_invalid_kind
          ]
      }
  in
  match stream_block_for_index bridge_state index with
  | Some (Active_tool tool) -> reject ~occurrence:tool.occurrence ~tool_call_id:tool.tool_call_id
  | Some (Active_native_tool tool | Ended_native_tool tool) ->
      reject ~occurrence:tool.occurrence ~tool_call_id:tool.tool_call_id
  | Some
      (Invalid_tool_block { failed_tool_call_id; quarantined_occurrence; _ }) ->
    let reason =
      Printf.sprintf "non-input %s delta arrived for an invalid tool-use block"
        delta_kind
    in
    Some
      { bridge_state
      ; chat_events =
          [ tool_row_error bridge_state ?occurrence:quarantined_occurrence ~index
              ?tool_call_id:failed_tool_call_id ~reason
              Keeper_chat_events.Tool_delta_invalid_kind
          ]
      }
  | Some (Occupied_non_tool_block _ | Active_media _ | Invalid_media_block) -> None
  | None ->
    let occurrence : Keeper_chat_events.tool_stream_occurrence =
      { stream_scope
      ; provider_message_id = bridge_state.current_provider_message_id
      ; block_index = index
      }
    in
    (match finalized_tool_for_occurrence bridge_state occurrence with
     | Some tool -> reject ~occurrence:tool.occurrence ~tool_call_id:tool.tool_call_id
     | None -> None)

let media_persist_error_kind = function
  | Keeper_chat_media_store.Unsupported_source_type _ ->
      Keeper_chat_events.Media_source_unsupported
  | Keeper_chat_media_store.Invalid_base64 _ ->
      Keeper_chat_events.Media_decode_failed
  | Keeper_chat_media_store.Media_too_large _ ->
      Keeper_chat_events.Media_payload_too_large
  | Keeper_chat_media_store.Write_failed _ ->
      Keeper_chat_events.Media_persist_failed

let media_payload_too_large_reason ~size_bytes ~max_bytes =
  Printf.sprintf "generated media payload too large: size_bytes=%d max_bytes=%d"
    size_bytes
    max_bytes

let media_persist_protocol_reason = function
  | Keeper_chat_media_store.Write_failed _ -> "failed to persist generated media"
  | (Keeper_chat_media_store.Unsupported_source_type _ | Keeper_chat_media_store.Invalid_base64 _ | Keeper_chat_media_store.Media_too_large _) as err -> Keeper_chat_media_store.persist_error_to_string err

(* [chunks] already holds [chunk]; [chunk] counts toward the wire cap. *)
let add_media_chunk ~max_bytes ~media_type ~chunks ~encoded_bytes chunk =
  let encoded_bytes =
    encoded_bytes + String.length (Agent_core.Types.media_source_payload chunk)
  in
  if encoded_bytes > max_bytes
  then Error (encoded_bytes, max_bytes)
  else Ok (Active_media { media_type; chunks; encoded_bytes })

let media_payload_too_large_event ~index ~size_bytes ~max_bytes =
  protocol_error ~index ~raw_bytes:size_bytes
    ~reason:(media_payload_too_large_reason ~size_bytes ~max_bytes)
    Keeper_chat_events.Media_payload_too_large

let finalize_media_block ~response ~max_wire_bytes ~redact_text ~base_dir ~index ~media_type
    ~chunks ~encoded_bytes =
  if encoded_bytes > max_wire_bytes
  then
    [ media_payload_too_large_event ~index ~size_bytes:encoded_bytes
        ~max_bytes:max_wire_bytes
    ]
  else
    let source = Agent_core.Types.media_chunks_source chunks in
  match
    Keeper_chat_media_store.persist_media_source_result ~base_dir ~media_type
      ~source
  with
  | Ok (_token, media_ref) ->
      [ Keeper_chat_events.Agent_core_media_delta
          { index; media_type
          ; source_type = Llm_provider.Types.media_source_kind_of_source source
          ; media_ref; response }
      ]
  | Error err ->
      [ protocol_error ~index
          ~raw_bytes:(String.length (Agent_core.Types.media_source_payload source))
          ~reason:(redact_text (media_persist_protocol_reason err))
          (media_persist_error_kind err)
      ]

(* [Content_observed] is the transition from unseen to active: it fires on the
   first non-empty delta of a block and says nothing more for the later deltas
   of that block, which carry the same fact. A block that has ended stays
   silent as well. Every journal line costs a locked, durable append, so a
   block of N deltas writes one activity line instead of N. A reader that needs
   to know output kept arriving reads the deltas, which are in the journal: a
   thinking delta names its block, a text delta only its response. *)
let observe_model_content bridge_state ~stream_scope ~index ~channel text events =
  if text = "" then {bridge_state; chat_events=events}
  else match List.find_opt (fun (i,_,_) -> i=index) bridge_state.model_content with
  | Some (_,_,false) | Some (_,_,true) -> {bridge_state; chat_events=events}
  | None ->
    let bridge_state = {bridge_state with model_content =
      (index,channel,true) :: bridge_state.model_content} in
    {bridge_state; chat_events=events @
      [model_content_event bridge_state ~stream_scope ~index ~channel Content_observed]}
;;

let end_model_content bridge_state ~stream_scope ~index events =
  match List.find_opt (fun (i,_,_) -> i=index) bridge_state.model_content with
  | Some (_,channel,true) ->
    let bridge_state = {bridge_state with model_content =
      (index,channel,false) :: List.filter (fun (i,_,_) -> i<>index) bridge_state.model_content} in
    {bridge_state; chat_events=events @
      [model_content_event bridge_state ~stream_scope ~index ~channel Content_ended]}
  | Some (_,_,false) | None -> {bridge_state; chat_events=events}
;;

let close_open_content_blocks ~stream_scope ~redact_text ~base_dir state =
  let ordered =
    List.sort
      (fun (left, _) (right, _) -> Int.compare left right)
      state.blocks_by_index
  in
  let state = { state with blocks_by_index = [] } in
  List.fold_left
    (fun ({ bridge_state; chat_events } : translated_event) (index, block) ->
       match block with
       | Active_tool tool ->
         { bridge_state = remember_finalized_tool bridge_state tool
         ; chat_events =
             chat_events
             @ [ Keeper_chat_events.Tool_call_end
                   { occurrence = tool.occurrence
                   ; tool_call_id = tool.tool_call_id
                   }
               ]
         }
       | Active_media { media_type; chunks; encoded_bytes } ->
         { bridge_state =
             replace_block bridge_state index (Occupied_non_tool_block None)
         ; chat_events =
             chat_events
             @ finalize_media_block
                 ~response:{response_generation=bridge_state.content_generation; response_scope=stream_scope}
                 ~max_wire_bytes:bridge_state.max_wire_bytes
                 ~redact_text ~base_dir ~index ~media_type ~chunks
                 ~encoded_bytes
         }
       | Occupied_non_tool_block _ ->
         let bridge_state = replace_block bridge_state index block in
         (match bridge_state.current_stream_scope with
          | Some stream_scope -> end_model_content bridge_state ~stream_scope ~index chat_events
          | None -> {bridge_state; chat_events})
       | Active_native_tool _
       | Ended_native_tool _
       | Invalid_tool_block _
       | Invalid_media_block ->
         { bridge_state = replace_block bridge_state index block; chat_events })
    { bridge_state = state; chat_events = [] }
    ordered
;;

let content_block_start_event ~index ~content_type ~tool_id ~tool_name =
  Keeper_chat_events.Agent_core_content_block_start
    { index
    ; content_type
    ; tool_call_id = tool_id
    ; tool_call_name = tool_name
    }

let content_block_stop_event ~index =
  Keeper_chat_events.Agent_core_content_block_stop { index }

let tool_occurrence bridge_state ~stream_scope ~block_index =
  { Keeper_chat_events.stream_scope
  ; provider_message_id = bridge_state.current_provider_message_id
  ; block_index
  }

let tool_args_event ~redact_text ~stream_scope ~snapshot bridge_state index args =
  let open Keeper_chat_events in
  match stream_block_for_index bridge_state index with
  | Some (Active_tool tool) ->
      let bridge_state =
        replace_block bridge_state index
          (Active_tool (append_tool_args ~snapshot tool args))
      in
      let args =
        if snapshot
        then Command_secret_mask.redact_printed_arguments ~redact_text args
        else redact_text args
      in
      let chat_event =
        if snapshot then
          Tool_call_args_snapshot
            { occurrence = tool.occurrence
            ; tool_call_id = tool.tool_call_id
            ; snapshot = args
            }
        else
          Tool_call_args
            { occurrence = tool.occurrence
            ; tool_call_id = tool.tool_call_id
            ; delta = args
            }
      in
      { bridge_state; chat_events = [ chat_event ] }
  | Some
      (Invalid_tool_block { failed_tool_call_id; quarantined_occurrence; _ }) ->
      { bridge_state;
        chat_events =
          [ tool_row_error bridge_state ?occurrence:quarantined_occurrence
              ?tool_call_id:failed_tool_call_id ~index
              ~reason:"tool argument event arrived after invalid tool block start"
              Tool_args_without_start ]
      }
  | Some (Active_native_tool _ | Ended_native_tool _ | Occupied_non_tool_block _) ->
      { bridge_state
      ; chat_events =
          [ protocol_error ~index
              ~reason:"tool argument event arrived for an occupied non-tool block"
              Tool_args_without_start
          ]
      }
  | Some Invalid_media_block ->
      { bridge_state;
        chat_events =
          [ protocol_error ~index
              ~reason:"tool argument event arrived after invalid media block"
              Tool_args_without_start ]
      }
  | Some (Active_media _) ->
      { bridge_state;
        chat_events =
          [ protocol_error ~index
              ~reason:"tool argument event arrived for a media block"
              Tool_args_without_start ]
      }
  | None ->
      let occurrence : Keeper_chat_events.tool_stream_occurrence =
        { stream_scope
        ; provider_message_id = bridge_state.current_provider_message_id
        ; block_index = index
        }
      in
      (match finalized_tool_for_occurrence bridge_state occurrence with
       | Some tool ->
         { bridge_state =
             invalidate_block ~quarantined_occurrence:tool.occurrence
               ~quarantine_kind:Keeper_chat_events.Tool_args_without_start
               bridge_state index ~failed_tool_call_id:tool.tool_call_id
         ; chat_events =
             [ tool_row_error bridge_state ~occurrence:tool.occurrence
                 ~index ?tool_call_id:tool.tool_call_id
                 ~reason:"tool argument event arrived after tool block stop"
                 Tool_args_without_start
             ]
         }
       | None ->
         { bridge_state = occupy_non_tool_index bridge_state index
         ; chat_events =
             [ protocol_error ~index
                 ~reason:"tool argument event arrived before tool start"
                 Tool_args_without_start
             ]
         })

let content_event_allowed state (evt : Agent_core.Types.sse_event) =
  match evt with
  | Agent_core.Types.ContentBlockStart {index; _} | Agent_core.Types.ContentBlockDelta {index; _} ->
      Keeper_stream_phase.admits_new_content state.stream_phase
      && not (List.exists (fun (closed_index,_,active) -> closed_index=index && not active) state.model_content)
  | Agent_core.Types.ContentBlockStop _ ->
      Keeper_stream_phase.admits_trailing_events state.stream_phase
  | (Agent_core.Types.MessageStart _
    | Agent_core.Types.MessageDelta _
    | Agent_core.Types.MessageStop
    | Agent_core.Types.InlineContentReplay _ | Agent_core.Types.ResponsesOutputItems _ | Agent_core.Types.PromptProgress _
    | Agent_core.Types.Ping
    | Agent_core.Types.SSEError _
    | Agent_core.Types.NDJSONError _
    | Agent_core.Types.SSEParseFailed _
    | Agent_core.Types.SSEUndeclaredReasoningMember _
    | Agent_core.Types.NDJSONParseFailed _
    | Agent_core.Types.SSEUnknownEventType _
    | Agent_core.Types.SSEUnsupportedPart _
    | Agent_core.Types.SSEUnsupportedResponse _
    | Agent_core.Types.Connected
    | Agent_core.Types.Timeout _
    | Agent_core.Types.StreamIncomplete _
    ) -> true
;;

let reject_quarantined_content_event ~stream_scope state
    (evt : Agent_core.Types.sse_event) =
  let open Agent_core.Types in
  let index =
    match evt with
    | ContentBlockStart { index; _ }
    | ContentBlockDelta { index; _ }
    | ContentBlockStop { index } -> Some index
    | MessageStart _
    | MessageDelta _
    | MessageStop
    | InlineContentReplay _ | ResponsesOutputItems _ | PromptProgress _
    | Ping
    | SSEError _
    | NDJSONError _
    | SSEParseFailed _
    | SSEUndeclaredReasoningMember _
    | NDJSONParseFailed _
    | SSEUnknownEventType _
    | SSEUnsupportedPart _
    | SSEUnsupportedResponse _
    | Connected
    | Timeout _
    | StreamIncomplete _ -> None
  in
  match index with
  | None -> None
  | Some index ->
    let occurrence = tool_occurrence state ~stream_scope ~block_index:index in
    (match first_quarantine_kind state occurrence with
     | Some _ -> Some { bridge_state = state; chat_events = [] }
     | None when occurrence_is_quarantined state occurrence ->
       (* Defensive compatibility for a state created before quarantine kinds
          became mandatory. The first exact error is still write-once. *)
       Some { bridge_state = state; chat_events = [] }
     | None -> None)
;;

let declared_channel = function
  | "text" -> Some Public_text
  | "thinking" | "reasoning" | "reasoning_details" | "redacted_thinking" -> Some Provider_reasoning
  | _ -> None

let event_channel_conflicts state = function
  | Agent_core.Types.ContentBlockDelta {index; delta} ->
    let incoming = match delta with
      | Agent_core.Types.TextDelta _ | TextSnapshot _ -> Some Public_text
      | (ThinkingDelta _ | ThinkingSnapshot _) | ReasoningDetailsDelta _ | RedactedThinkingSnapshot _
      | ThinkingSignatureDelta _ -> Some Provider_reasoning
      | InputJsonDelta _ | InputJsonSnapshot _ | MediaDelta _ -> None in
    (match stream_block_for_index state index, incoming with
     | Some (Occupied_non_tool_block (Some expected)), Some actual -> expected <> actual
     | Some (Occupied_non_tool_block (Some _)), None
     | ( Some
           ( Active_tool _
           | Active_native_tool _
           | Ended_native_tool _
           | Occupied_non_tool_block None
           | Invalid_tool_block _
           | Invalid_media_block
           | Active_media _ )
       | None )
       , _ -> false)
  | Agent_core.Types.ContentBlockStart {index; content_type; _} ->
    (match stream_block_for_index state index, declared_channel content_type with
     | Some (Occupied_non_tool_block (Some expected)), Some actual -> expected <> actual
     | Some (Occupied_non_tool_block (Some _)), None
     | ( Some
           ( Active_tool _
           | Active_native_tool _
           | Ended_native_tool _
           | Occupied_non_tool_block None
           | Invalid_tool_block _
           | Invalid_media_block
           | Active_media _ )
       | None )
       , _ -> false)
  | Agent_core.Types.MessageStart _
  | Agent_core.Types.MessageDelta _
  | Agent_core.Types.MessageStop
  | Agent_core.Types.InlineContentReplay _ | Agent_core.Types.ResponsesOutputItems _ | Agent_core.Types.PromptProgress _
  | Agent_core.Types.Ping
  | Agent_core.Types.SSEError _
  | Agent_core.Types.NDJSONError _
  | Agent_core.Types.SSEParseFailed _
  | Agent_core.Types.SSEUndeclaredReasoningMember _
  | Agent_core.Types.NDJSONParseFailed _
  | Agent_core.Types.SSEUnknownEventType _
  | Agent_core.Types.SSEUnsupportedPart _
  | Agent_core.Types.SSEUnsupportedResponse _
  | Agent_core.Types.Connected
  | Agent_core.Types.Timeout _
  | Agent_core.Types.StreamIncomplete _
  | Agent_core.Types.ContentBlockStop _ -> false

(* Progress cannot reopen a native occurrence or set an execution outcome. *)
let progress_native_tool ~redact_text ~stream_scope ~block_index ~tool_call_id progress state =
  match state.current_stream_scope, state.scope_disposition, stream_block_for_index state block_index with
  | Some current, Scope_live, Some (Active_native_tool tool)
    when current=stream_scope && Keeper_stream_phase.admits_trailing_events state.stream_phase
         && Option.equal String.equal tool.tool_call_id tool_call_id ->
      {bridge_state=state; chat_events=[Keeper_chat_events.Native_tool_progress
        (tool, Runtime_native_tools.redact_progress redact_text progress)]}
  | (Some _ | None), (Scope_live | Scope_cut | Scope_poisoned),
    (None
    | Some
        ( Active_tool _
        | Active_native_tool _
        | Ended_native_tool _
        | Occupied_non_tool_block _
        | Invalid_tool_block _
        | Invalid_media_block
        | Active_media _ )) ->
      {bridge_state=state; chat_events=[protocol_error ~index:block_index ?tool_call_id
        ~reason:"native progress has no matching active provider occurrence"
        Keeper_chat_events.Tool_occurrence_mapping_invalid]}

(* The provider report arrives on the same callback path before its generic
   block stop. Only the exact open native occurrence may own it: this must not
   turn a MASC argument block or a superseded response into a native result. *)
let finish_native_tool ~redact_text ~stream_scope ~block_index ~tool_call_id completion state =
  let reject () =
    { bridge_state=state;
      chat_events=[protocol_error ~index:block_index ?tool_call_id
        ~reason:"native completion has no matching active provider occurrence"
        Keeper_chat_events.Tool_occurrence_mapping_invalid] }
  in
  if state.current_stream_scope <> Some stream_scope then reject ()
  else match state.scope_disposition, stream_block_for_index state block_index with
  | Scope_poisoned, _ -> {bridge_state=state; chat_events=[]}
  | (Scope_live | Scope_cut), Some (Active_native_tool tool)
    when Option.equal String.equal tool.tool_call_id tool_call_id ->
      let completion = Runtime_native_tools.redact_completion redact_text completion in
      { bridge_state=replace_block state block_index (Ended_native_tool tool);
        chat_events=[Keeper_chat_events.Native_tool_end (tool, completion)] }
  | (Scope_live | Scope_cut), Some (Ended_native_tool tool)
    when Option.equal String.equal tool.tool_call_id tool_call_id ->
      {bridge_state=state; chat_events=[]}
  | (Scope_live | Scope_cut),
    (None
    | Some
        ( Active_tool _
        | Active_native_tool _
        | Ended_native_tool _
        | Occupied_non_tool_block _
        | Invalid_tool_block _
        | Invalid_media_block
        | Active_media _ )) -> reject ()
;;

(* On a keeper chat request, text, thinking and tool-argument deltas and
   snapshots reach this function already redacted, across delta boundaries,
   by [Keeper_stream_text_redaction]; [redact_text] runs on them a second
   time here. It is the only redaction for the provider error messages,
   unsupported-part reasons and media failure reasons this function
   publishes, and for callers that feed provider events directly. *)
let translate ~redact_text ~base_dir ~stream_scope bridge_state
    (evt : Agent_core.Types.sse_event) =
  let open Agent_core.Types in
  let open Keeper_chat_events in
  let before = bridge_state in
  let bridge_state = enter_stream_scope before stream_scope in
  let quarantined_content_rejection =
    reject_quarantined_content_event ~stream_scope bridge_state evt
  in
  match bridge_state.scope_disposition, quarantined_content_rejection with
  | Scope_poisoned, _ -> { bridge_state; chat_events = [] }
  | (Scope_live | Scope_cut), Some rejected
    when tools_in_current_scope bridge_state = [] -> rejected
  | (Scope_live | Scope_cut), _ when not (content_event_allowed bridge_state evt) ->
    poison_scope bridge_state ~kind:Keeper_chat_events.Stream_event_after_terminal
      ~reason:"content event arrived after the provider content became terminal"
  | (Scope_live | Scope_cut), Some rejected -> rejected
  | (Scope_live | Scope_cut), None when event_channel_conflicts bridge_state evt ->
      poison_scope bridge_state ~kind:Keeper_chat_events.Sse_parse_failed
        ~reason:"content delta or header conflicts with the declared block channel"
  | (Scope_live | Scope_cut), None ->
  match evt with
  | Connected ->
      (* A scope left with open content held a response that was cut. *)
      let cut_content_ends =
        if before.current_stream_scope = Some stream_scope then []
        else open_content_ends before
      in
      { bridge_state; chat_events = cut_content_ends @ [ Agent_core_stream_connected ] }
  | MessageStart { id; model; usage } ->
      let incoming_start = id, model, usage in
      let provider_message_id =
        if String.trim id = "" then None else Some id
      in
      let message_start =
        Agent_core_stream_message_start
          { content_generation=bridge_state.content_generation; stream_scope; provider_message_id = id; model; usage }
      in
      if not (Keeper_stream_phase.admits_new_content bridge_state.stream_phase)
      then
        poison_scope bridge_state ~kind:Stream_event_after_terminal
          ~reason:"MessageStart arrived after the provider message became terminal"
      else if Option.is_none bridge_state.current_message_start
      then
        { bridge_state =
            { bridge_state with
              current_message_has_text = false
            ; message_open = true
            ; current_provider_message_id = provider_message_id
            ; current_message_start = Some incoming_start
            }
        ; chat_events = [ message_start ]
        }
      else if
        Option.equal message_start_equal
          (Some incoming_start) bridge_state.current_message_start
      then
        (* This is a replay in the same still-open producer scope, not a new
           response. Normalize it here, where scope authority is available;
           downstream readers must not guess from reusable provider ids. *)
        { bridge_state; chat_events = [] }
      else
        (* A rejected prelude cannot announce a new response before its
           protocol error. Retain the existing response and diagnose failure. *)
        poison_scope bridge_state ~kind:Tool_message_start_conflict
          ~reason:"conflicting MessageStart invalidated the provider stream scope"
  | MessageDelta { stop_reason; usage } ->
      let message_delta = Agent_core_stream_message_delta { content_generation=bridge_state.content_generation; stream_scope; stop_reason; usage } in
      (match Keeper_stream_phase.on_stop_reason bridge_state.stream_phase stop_reason with
       | Keeper_stream_phase.Stop_reason_unchanged ->
         { bridge_state; chat_events = [ message_delta ] }
       | Keeper_stream_phase.Stop_reason_first stop_reason ->
         (* A call without a result keeps its row only when this stop starts it. *)
         let cut =
           if Tool_dispatch_laws.keeps_tool_row false
                (Agent_core.Llm_provider.Stop_reason_wire.scope_end_of_stop_reason stop_reason)
           then { bridge_state; chat_events = [] }
           else
             cut_tool_scope bridge_state
               ~reason:
                 ("provider_"
                  ^ Agent_core.Llm_provider.Types.stop_reason_to_metric_label stop_reason)
         in
         let closed = close_open_content_blocks ~stream_scope ~redact_text ~base_dir cut.bridge_state in
         { bridge_state =
             { closed.bridge_state with
               stream_phase = Keeper_stream_phase.Stop_reason_seen stop_reason
             }
         ; chat_events = message_delta :: cut.chat_events @ closed.chat_events
         }
       | Keeper_stream_phase.Stop_reason_conflict ->
         poison_scope bridge_state ~kind:Stream_event_after_terminal
           ~reason:"MessageDelta conflicted with the frozen terminal state")
  | MessageStop ->
      (match Keeper_stream_phase.on_message_stop bridge_state.stream_phase with
       | Keeper_stream_phase.Message_stop_replayed ->
         { bridge_state; chat_events = [ Agent_core_stream_message_stop { response_generation = bridge_state.content_generation; response_scope = stream_scope } ] }
       | Keeper_stream_phase.Message_stop_without_reason | Keeper_stream_phase.Message_stop_after_reason ->
         let closed = close_open_content_blocks ~stream_scope ~redact_text ~base_dir bridge_state in
         { bridge_state =
             { closed.bridge_state with
               stream_phase = Keeper_stream_phase.Message_stopped
             ; current_message_has_text = false
             ; last_completed_message_has_text =
                 bridge_state.current_message_has_text
             ; last_completed_stream_scope = bridge_state.current_stream_scope
             ; message_open = false
             }
         ; chat_events = closed.chat_events @ [ Agent_core_stream_message_stop { response_generation = bridge_state.content_generation; response_scope = stream_scope } ]
         })
  | InlineContentReplay _ | ResponsesOutputItems _ | PromptProgress _ -> {bridge_state;chat_events=[]}
  | Ping ->
      { bridge_state; chat_events = [ Agent_core_stream_ping ] }
  | Timeout reason ->
      (* A stream liveness timeout ends this attempt, not the turn: the turn
         driver may move to the next lane candidate. The turn's Completion
         path is the only publisher of a terminal event. The scope is
         poisoned like every other attempt failure below, so an open tool
         block is quarantined under this kind and a later [fail_stream] finds
         the failure already recorded instead of adding a second diagnostic
         under another kind. *)
      let reason = redact_text reason in
      poison_scope_with bridge_state ~kind:Sse_timeout ~reason
        ~diagnostic:(protocol_error ~reason Sse_timeout)
        []
  | ContentBlockDelta { index; delta = TextSnapshot _ } ->
      poison_scope bridge_state ~kind:Sse_parse_failed
        ~reason:
          (Printf.sprintf
             "unresolved text snapshot crossed the canonical stream boundary at index %d"
             index)
  | ContentBlockDelta { index; delta = TextDelta text } -> (
      match
        reject_non_input_tool_delta ~stream_scope ~index ~delta_kind:"text"
          bridge_state
      with
      | Some rejected -> rejected
      | None ->
        let bridge_state = occupy_non_tool_index ~channel:Public_text bridge_state index in
        let bridge_state = {bridge_state with current_message_has_text =
          bridge_state.current_message_has_text || text <> ""} in
        let text = redact_text text in
        observe_model_content bridge_state ~stream_scope ~index ~channel:Public_text
          text [Text_delta {text; response=Observed_response {response_generation=bridge_state.content_generation;response_scope=stream_scope}}])
  | ContentBlockDelta {index;delta=ThinkingSnapshot text} ->
      (match reject_non_input_tool_delta ~stream_scope ~index ~delta_kind:"thinking-snapshot" bridge_state with
       | Some rejected -> rejected
       | None ->
         let bridge_state=occupy_non_tool_index ~channel:Provider_reasoning bridge_state index in
         let text=redact_text text in
         observe_model_content bridge_state ~stream_scope ~index ~channel:Provider_reasoning text
           [Agent_core_thinking_snapshot{index;snapshot=text;response=
             {response_generation=bridge_state.content_generation;response_scope=stream_scope}}])
  | ContentBlockDelta { index; delta = ThinkingDelta text } ->
      (match
         reject_non_input_tool_delta ~stream_scope ~index ~delta_kind:"thinking"
           bridge_state
       with
       | Some rejected -> rejected
       | None ->
         let bridge_state = occupy_non_tool_index ~channel:Provider_reasoning bridge_state index in
         let text = redact_text text in
         observe_model_content bridge_state ~stream_scope ~index ~channel:Provider_reasoning
           text [Agent_core_thinking_delta {index; delta=text; response={response_generation=bridge_state.content_generation;response_scope=stream_scope}}])
  | ContentBlockDelta
      { index; delta = ReasoningDetailsDelta { reasoning_content; details } } ->
      (* MiniMax split-reasoning stream (#2347): project the reasoning payload
         through the thinking-delta lane so keepers surface it like other
         provider reasoning. AGENT_CORE owns the typed text projection. *)
      (match
         reject_non_input_tool_delta ~stream_scope ~index
           ~delta_kind:"reasoning-details" bridge_state
       with
       | Some rejected -> rejected
       | None ->
         let bridge_state = occupy_non_tool_index ~channel:Provider_reasoning bridge_state index in
         let text =
           Agent_core.Types.reasoning_details_text ~reasoning_content ~details
         in
         let text = redact_text text in
         observe_model_content bridge_state ~stream_scope ~index ~channel:Provider_reasoning
           text [Agent_core_thinking_delta {index; delta=text; response={response_generation=bridge_state.content_generation;response_scope=stream_scope}}])
  | ContentBlockDelta { index; delta = RedactedThinkingSnapshot _ } ->
      (match
         reject_non_input_tool_delta ~stream_scope ~index
           ~delta_kind:"redacted-thinking-snapshot" bridge_state
       with
       | Some rejected -> rejected
       | None ->
         (* Canonical history owns the opaque carrier; there is no new visible
            text or signature to publish on the chat surface. *)
         { bridge_state = occupy_non_tool_index ~channel:Provider_reasoning bridge_state index
         ; chat_events = []
         })
  | ContentBlockDelta { index; delta = ThinkingSignatureDelta signature } ->
      (match
         reject_non_input_tool_delta ~stream_scope ~index
           ~delta_kind:"thinking-signature" bridge_state
       with
       | Some rejected -> rejected
       | None ->
         { bridge_state = occupy_non_tool_index ~channel:Provider_reasoning bridge_state index
         ; chat_events =
             [ Agent_core_thinking_signature_delta
                 { index; signature_bytes = String.length signature }
             ]
         })
  | ContentBlockDelta
      { index; delta = MediaDelta { media_type; source } } ->
      (* Accumulate the media payload across chunks in the block state;
         the persisted URL is emitted once at the block stop (or at message end if
         the stream never closes the block), not a per-chunk count. *)
      (match
         reject_non_input_tool_delta ~stream_scope ~index ~delta_kind:"media"
           bridge_state
       with
       | Some rejected -> rejected
       | None ->
       match stream_block_for_index bridge_state index with
       | Some (Active_media m) ->
           let added =
             if String.equal m.media_type media_type
             then Agent_core.Types.media_chunks_add m.chunks source
             else None
           in
           (match added with
            | Some chunks ->
                (match
                   add_media_chunk ~max_bytes:bridge_state.max_wire_bytes
                     ~media_type ~chunks
                     ~encoded_bytes:m.encoded_bytes source
                 with
                 | Ok block ->
                     { bridge_state = replace_block bridge_state index block; chat_events = [] }
                 | Error (size_bytes, max_bytes) ->
                     { bridge_state = invalidate_media_block bridge_state index;
                       chat_events =
                         [ media_payload_too_large_event ~index ~size_bytes ~max_bytes ]
                     })
            | None ->
                { bridge_state;
                  chat_events =
                    [ protocol_error ~index
                        ~reason:"media delta metadata changed for active media block"
                        Media_delta_invalid_block ]
                })
       | Some (Active_native_tool _ | Ended_native_tool _ | Occupied_non_tool_block _) ->
         { bridge_state
         ; chat_events =
             [ protocol_error ~index
                 ~reason:"media delta arrived for an occupied non-tool block"
                 Media_delta_invalid_block
             ]
         }
       | Some (Active_tool tool) ->
           { bridge_state;
             chat_events =
               [ protocol_error ~index ?tool_call_id:tool.tool_call_id
                   ~reason:"media delta arrived for an active tool block"
                   Media_delta_invalid_block ]
           }
      | Some
          (Invalid_tool_block { failed_tool_call_id; quarantined_occurrence; _ }) ->
          { bridge_state;
            chat_events =
              [ tool_row_error bridge_state ?occurrence:quarantined_occurrence
                  ?tool_call_id:failed_tool_call_id ~index
                  ~reason:"media delta arrived for an invalid tool block"
                  Media_delta_invalid_block ]
          }
      | Some Invalid_media_block -> { bridge_state; chat_events = [] }
      | None ->
          (match
             add_media_chunk ~max_bytes:bridge_state.max_wire_bytes
                ~media_type ~chunks:(Agent_core.Types.media_chunks_start source)
                ~encoded_bytes:0 source
            with
            | Ok block ->
                { bridge_state = replace_block bridge_state index block; chat_events = [] }
            | Error (size_bytes, max_bytes) ->
                { bridge_state = invalidate_media_block bridge_state index;
                  chat_events =
                    [ media_payload_too_large_event ~index ~size_bytes ~max_bytes ]
                }))
  | ContentBlockStart { index; content_type; tool_id; tool_name }
    when stream_start_is_tool ~index ~content_type ~tool_id ~tool_name -> (
      let tool_call_id =
        Option.bind tool_id (fun id ->
          if String.trim id = "" then None else Some id)
      in
      match tool_call_id, tool_name with
      | Some _, Some tname when String.trim tname <> "" ->
      let occurrence = tool_occurrence bridge_state ~stream_scope ~block_index:index in
      let tool =
        { occurrence
        ; tool_call_id
        ; tool_call_name = tname
        ; args_fragments = []
        }
      in
      let existing_block = stream_block_for_index bridge_state index in
      let block_start =
        content_block_start_event ~index ~content_type ~tool_id
          ~tool_name:(Some tname)
      in
      (match existing_block with
       | Some (Active_tool existing)
         when tool_start_is_replay existing tool && existing.args_fragments = [] ->
           { bridge_state; chat_events = [ block_start ] }
       | Some (Active_tool existing) ->
           { bridge_state =
               invalidate_block ~quarantined_occurrence:existing.occurrence
                 ~quarantine_kind:Keeper_chat_events.Tool_start_duplicate_index
                 bridge_state index
                 ~failed_tool_call_id:existing.tool_call_id;
             chat_events =
               [ block_start;
                 tool_row_error bridge_state ~occurrence:existing.occurrence
                   ~index ?tool_call_id:existing.tool_call_id
                   ~reason:
                     (Printf.sprintf
                        "tool-use block index already active: existing tool %s/%s, incoming tool %s/%s"
                        (diagnostic_provider_id existing.tool_call_id)
                        existing.tool_call_name
                        (diagnostic_provider_id tool_call_id)
                        tname)
                   Tool_start_duplicate_index ]
           }
       | Some (Active_native_tool _ | Ended_native_tool _ | Occupied_non_tool_block _) ->
         { bridge_state =
             invalidate_block
               ~quarantine_kind:Keeper_chat_events.Tool_start_duplicate_index
               bridge_state index
               ~failed_tool_call_id:tool_call_id
         ; chat_events =
             [ block_start
             ; protocol_error ~index ?tool_call_id
                 ~reason:"tool-use block start arrived for an occupied index"
                 Tool_start_duplicate_index
             ]
         }
       | Some
           (Invalid_tool_block { failed_tool_call_id; quarantined_occurrence; _ }) ->
           { bridge_state;
             chat_events =
               [ block_start;
                 tool_row_error bridge_state ?occurrence:quarantined_occurrence
                   ?tool_call_id:failed_tool_call_id ~index
                   ~reason:"tool-use block index already invalid"
                   Tool_start_duplicate_index ]
           }
       | Some Invalid_media_block ->
           { bridge_state;
             chat_events =
               [ block_start;
                 protocol_error ~index
                   ~reason:"tool-use block start arrived for an invalid media block index"
                   Tool_start_duplicate_index ]
           }
       | Some (Active_media _) ->
           { bridge_state =
               invalidate_block
                 ~quarantine_kind:Keeper_chat_events.Tool_start_duplicate_index
                 bridge_state index ~failed_tool_call_id:None;
             chat_events =
               [ block_start;
                 protocol_error ~index
                   ~reason:
                     "tool-use block start arrived for an active media block index"
                   Tool_start_duplicate_index ]
           }
       | None ->
           (match finalized_tool_for_occurrence bridge_state occurrence with
            | Some finalized ->
              { bridge_state =
                  invalidate_block
                    ~quarantined_occurrence:finalized.occurrence
                    ~quarantine_kind:Keeper_chat_events.Tool_start_duplicate_index
                    bridge_state index
                    ~failed_tool_call_id:finalized.tool_call_id
              ; chat_events =
                  [ block_start
                  ; tool_row_error bridge_state
                      ~occurrence:finalized.occurrence
                      ~index ?tool_call_id:finalized.tool_call_id
                      ~reason:"tool-use block start arrived after block stop"
                      Tool_start_duplicate_index
                  ]
              }
            | None ->
              { bridge_state = replace_block bridge_state index (Active_tool tool)
              ; chat_events =
                  [ block_start
                  ; Tool_call_start
                      { occurrence; tool_call_id; tool_call_name = tname }
                  ]
              }))
      | None, _ | _, None | Some _, Some _ ->
          let block_start =
            content_block_start_event ~index ~content_type ~tool_id ~tool_name
          in
          let invalidate ?quarantined_occurrence ?tool_call_id () =
            { bridge_state =
                invalidate_block ?quarantined_occurrence
                  ~quarantine_kind:Keeper_chat_events.Tool_start_missing_identity
                  bridge_state index
                  ~failed_tool_call_id:tool_call_id
            ; chat_events =
                [ block_start
                ; tool_row_error bridge_state ?occurrence:quarantined_occurrence
                    ~index ?tool_call_id
                    ~reason:"tool-use block start missed tool id or name"
                    Tool_start_missing_identity
                ]
            }
          in
          (match stream_block_for_index bridge_state index with
           | Some (Active_tool existing) ->
             invalidate ~quarantined_occurrence:existing.occurrence
               ?tool_call_id:existing.tool_call_id ()
           | Some
               (Invalid_tool_block
                 { failed_tool_call_id; quarantined_occurrence; _ }) ->
             invalidate ?quarantined_occurrence
               ?tool_call_id:failed_tool_call_id ()
           | Some (Active_native_tool _ | Ended_native_tool _ | Occupied_non_tool_block _ | Active_media _ | Invalid_media_block) ->
             invalidate ()
           | None ->
             let occurrence =
               tool_occurrence bridge_state ~stream_scope ~block_index:index
             in
             (match finalized_tool_for_occurrence bridge_state occurrence with
              | Some finalized ->
                invalidate ~quarantined_occurrence:finalized.occurrence
                  ?tool_call_id:finalized.tool_call_id ()
              | None -> invalidate ())))
  | ContentBlockStart { index; content_type; tool_id; tool_name } ->
      let block_start =
        content_block_start_event ~index ~content_type ~tool_id ~tool_name
      in
      let rejects_non_tool_identity =
        not (String.equal content_type Runtime_native_tools.stream_content_type)
        && has_any_tool_identity ~tool_id ~tool_name
      in
      let reject_non_tool_identity () =
        let incoming_tool_call_id =
          Option.bind tool_id (fun id ->
            let id = String.trim id in
            if String.equal id "" then None else Some id)
        in
        let occurrence =
          tool_occurrence bridge_state ~stream_scope ~block_index:index
        in
        let quarantined_occurrence, failed_tool_call_id =
          match stream_block_for_index bridge_state index with
          | Some (Active_tool existing) ->
            Some existing.occurrence, existing.tool_call_id
          | Some
              (Invalid_tool_block
                { failed_tool_call_id; quarantined_occurrence; _ }) ->
            quarantined_occurrence, failed_tool_call_id
          | Some (Active_native_tool _ | Ended_native_tool _ | Occupied_non_tool_block _ | Active_media _ | Invalid_media_block) ->
            None, incoming_tool_call_id
          | None ->
            (match finalized_tool_for_occurrence bridge_state occurrence with
             | Some finalized ->
               Some finalized.occurrence, finalized.tool_call_id
             | None -> None, incoming_tool_call_id)
        in
        { bridge_state =
            invalidate_block ?quarantined_occurrence
              ~quarantine_kind:Keeper_chat_events.Tool_start_missing_identity
              bridge_state index ~failed_tool_call_id
        ; chat_events =
            [ block_start
            ; tool_row_error bridge_state ?occurrence:quarantined_occurrence ~index
                ?tool_call_id:failed_tool_call_id
                ~reason:"non-tool content block carried tool id or name"
                Tool_start_missing_identity
            ]
        }
      in
      let conflict ?quarantined_occurrence ?tool_call_id reason =
        { bridge_state =
            invalidate_block ?quarantined_occurrence
              ~quarantine_kind:Keeper_chat_events.Tool_start_duplicate_index
              bridge_state index
              ~failed_tool_call_id:tool_call_id
        ; chat_events =
            [ block_start
            ; tool_row_error bridge_state ?occurrence:quarantined_occurrence
                ~index ?tool_call_id ~reason Tool_start_duplicate_index
            ]
        }
      in
      if rejects_non_tool_identity
      then reject_non_tool_identity ()
      else (match stream_block_for_index bridge_state index with
       | Some (Active_native_tool existing)
         when String.equal content_type Runtime_native_tools.stream_content_type
              && Option.equal String.equal tool_id existing.tool_call_id
              && Option.equal String.equal tool_name existing.tool_call_name ->
         { bridge_state; chat_events = [ block_start ] }
       | Some (Active_native_tool existing | Ended_native_tool existing) ->
         conflict ~quarantined_occurrence:existing.occurrence
           ?tool_call_id:existing.tool_call_id
           "content block header reused a native tool observation index"
       | Some (Active_tool existing) ->
         conflict ~quarantined_occurrence:existing.occurrence
           ?tool_call_id:existing.tool_call_id
           "non-tool content block header replaced an active tool occurrence"
       | Some
           (Invalid_tool_block { failed_tool_call_id; quarantined_occurrence; _ }) ->
         conflict ?quarantined_occurrence
           ?tool_call_id:failed_tool_call_id
           "non-tool content block header reused an invalid index"
       | Some (Occupied_non_tool_block None) ->
         { bridge_state = replace_block bridge_state index
             (Occupied_non_tool_block (declared_channel content_type))
         ; chat_events = [ block_start ] }
       | Some (Occupied_non_tool_block (Some _) | Active_media _ | Invalid_media_block) ->
         { bridge_state; chat_events = [ block_start ] }
       | None ->
         let occurrence =
           tool_occurrence bridge_state ~stream_scope ~block_index:index
         in
         (match finalized_tool_for_occurrence bridge_state occurrence with
          | Some finalized ->
            conflict ~quarantined_occurrence:finalized.occurrence
              ?tool_call_id:finalized.tool_call_id
              "non-tool content block header reused a closed tool occurrence"
          | None ->
            if String.equal content_type Runtime_native_tools.stream_content_type
            then
              let tool : Keeper_chat_events.native_tool =
                { occurrence; tool_call_id = tool_id; tool_call_name = tool_name }
              in
              { bridge_state = replace_block bridge_state index (Active_native_tool tool)
              ; chat_events = [ block_start; Native_tool_start tool ]
              }
            else if stream_start_is_media content_type
            then { bridge_state; chat_events = [ block_start ] }
            else
              { bridge_state =
                  replace_block bridge_state index (Occupied_non_tool_block (declared_channel content_type))
              ; chat_events = [ block_start ]
              }))
  | ContentBlockDelta { index; delta = InputJsonDelta args } ->
      tool_args_event ~redact_text ~stream_scope ~snapshot:false bridge_state index args
  | ContentBlockDelta { index; delta = InputJsonSnapshot args } ->
      tool_args_event ~redact_text ~stream_scope ~snapshot:true bridge_state index args
  | ContentBlockStop { index } -> (
      let block_stop = content_block_stop_event ~index in
      match stream_block_for_index bridge_state index with
      | Some (Active_native_tool tool) ->
          { bridge_state = replace_block bridge_state index (Ended_native_tool tool)
          ; chat_events = [ block_stop; Native_tool_end (tool, Runtime_native_tools.end_observed) ]
          }
      | Some (Ended_native_tool _) ->
          { bridge_state; chat_events = [ block_stop ] }
      | Some (Active_tool tool) ->
          let bridge_state =
            remove_block bridge_state index
            |> fun state -> remember_finalized_tool state tool
          in
          { bridge_state;
            chat_events =
              [ block_stop
              ; Tool_call_end
                  { occurrence = tool.occurrence
                  ; tool_call_id = tool.tool_call_id
                  }
              ]
          }
      | Some (Occupied_non_tool_block _) ->
        end_model_content bridge_state ~stream_scope ~index [block_stop]
      | Some
          (Invalid_tool_block { failed_tool_call_id; quarantined_occurrence; _ }) ->
          { bridge_state
          ; chat_events =
              [ block_stop;
                tool_row_error bridge_state ?occurrence:quarantined_occurrence
                  ?tool_call_id:failed_tool_call_id ~index
                  ~reason:"content block stop arrived for invalid tool block"
                  Tool_stop_without_start ]
          }
      | Some Invalid_media_block ->
          { bridge_state
          ; chat_events = [ block_stop ]
          }
      | Some (Active_media { media_type; chunks; encoded_bytes }) ->
          (* The media block is complete — persist the accumulated
             source to the media store, and emit the reader-facing URL (not a
             byte count). *)
          { bridge_state =
              replace_block bridge_state index (Occupied_non_tool_block None)
          ; chat_events =
              block_stop
              :: finalize_media_block
                   ~response:{response_generation=bridge_state.content_generation; response_scope=stream_scope}
                   ~max_wire_bytes:bridge_state.max_wire_bytes
                   ~redact_text ~base_dir ~index ~media_type
                   ~chunks ~encoded_bytes
          }
      | None ->
          { bridge_state; chat_events = [ block_stop ] })
  (* Provider stream failures below end one runtime attempt. The turn driver
     decides whether another lane candidate runs; the turn's Completion path
     is the only publisher of a terminal event. Each failure stays visible
     as its typed protocol error. *)
  | SSEError { message; error_type; provider_status = _; report = _; raw = _ } ->
      poison_scope_with bridge_state ~kind:Sse_error
        ~reason:(redact_text message)
        ~diagnostic:
          (protocol_error ?event_type:error_type ~reason:(redact_text message)
             Sse_error)
        []
  | NDJSONError { message; error_type; raw } ->
      poison_scope_with bridge_state ~kind:Ndjson_error
        ~reason:(redact_text message)
        ~diagnostic:
          (protocol_error ?event_type:error_type
             ~reason:(redact_text message)
             ~raw_bytes:(String.length raw)
             Ndjson_error)
        []
  | SSEParseFailed { raw; reason } ->
      poison_scope_with bridge_state ~kind:Sse_parse_failed
        ~reason:(redact_text reason)
        ~diagnostic:
          (protocol_error ~reason:(redact_text reason)
             ~raw_bytes:(String.length raw) Sse_parse_failed)
        []
  | SSEUndeclaredReasoningMember { declared; member; raw } ->
      let reason =
        redact_text (Agent_core.Types.undeclared_reasoning_member_reason ~declared ~member)
      in
      poison_scope_with bridge_state ~kind:Sse_undeclared_reasoning_member ~reason
        ~diagnostic:
          (protocol_error ~reason ~raw_bytes:(String.length raw)
             Sse_undeclared_reasoning_member)
        []
  | NDJSONParseFailed { raw; reason } ->
      poison_scope_with bridge_state ~kind:Ndjson_parse_failed
        ~reason:(redact_text reason)
        ~diagnostic:
          (protocol_error ~reason:(redact_text reason)
             ~raw_bytes:(String.length raw) Ndjson_parse_failed)
        []
  | SSEUnknownEventType { event_type; raw } ->
      poison_scope_with bridge_state ~kind:Sse_unknown_event_type
        ~reason:("unknown provider event type: " ^ event_type)
        ~diagnostic:
          (protocol_error ~event_type ~raw_bytes:(String.length raw)
             Sse_unknown_event_type)
        []
  | SSEUnsupportedPart { provider_kind; part; raw } ->
      let provider = Agent_core.Llm_provider.Provider_kind.to_string provider_kind in
      let reason = redact_text (Printf.sprintf "%s.part.%s" provider part) in
      poison_scope_with bridge_state ~kind:Sse_unsupported_part ~reason
        ~diagnostic:
          (protocol_error ~event_type:part ~reason
             ~raw_bytes:(String.length raw) Sse_unsupported_part)
        []
  | SSEUnsupportedResponse { provider_kind; response; raw } ->
      let provider = Agent_core.Llm_provider.Provider_kind.to_string provider_kind in
      let reason = redact_text (Printf.sprintf "%s.response.%s" provider response) in
      poison_scope_with bridge_state ~kind:Sse_unsupported_response ~reason
        ~diagnostic:
          (protocol_error ~event_type:response ~reason
             ~raw_bytes:(String.length raw) Sse_unsupported_response)
        []
  | StreamIncomplete { reason } ->
      let redacted_reason = redact_text reason in
      let cut = cut_tool_scope bridge_state ~reason:redacted_reason in
      { cut with
        chat_events = cut.chat_events
          @ [ protocol_error ~reason:redacted_reason Sse_stream_incomplete ]
      }
