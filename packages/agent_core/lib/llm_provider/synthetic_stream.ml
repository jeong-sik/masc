open Types

let emit (response : api_response) on_event =
  on_event
    (MessageStart { id = response.id; model = response.model; usage = response.usage });
  let unreadable =
    List.stable_sort
      (fun (a : unreadable_tool_use) b -> Int.compare a.tool_use_ordinal b.tool_use_ordinal)
      response.unreadable_tool_uses
  in
  let emit_unreadable index (call : unreadable_tool_use) =
    on_event
      (ContentBlockStart
         { index
         ; content_type = "tool_use"
         ; tool_id = Some call.tool_use_id
         ; tool_name = Some call.tool_name
         });
    on_event (ContentBlockDelta { index; delta = InputJsonSnapshot call.arguments });
    on_event (ContentBlockStop { index })
  in
  let emit_content index block =
    let content_type, tool_id, tool_name =
      match block with
      | Text _ -> "text", None, None
      | Thinking _ -> "thinking", None, None
      | ReasoningDetails _ -> "reasoning_details", None, None
      | ToolUse { id; name; _ } -> "tool_use", Some id, Some name
      | Image _ -> "image", None, None
      | Document _ -> "document", None, None
      | Audio _ -> "audio", None, None
      | RedactedThinking data -> "redacted_thinking", Some data, None
      | ToolReference _ | ToolResult _ -> "text", None, None
    in
    on_event (ContentBlockStart { index; content_type; tool_id; tool_name });
    (match block with
     | Text s -> on_event (ContentBlockDelta { index; delta = TextDelta s })
     | Thinking { content; signature } ->
       on_event (ContentBlockDelta { index; delta = ThinkingDelta content });
       (match signature with
        | Some s ->
          on_event (ContentBlockDelta { index; delta = ThinkingSignatureDelta s })
        | None -> ())
     | ReasoningDetails { reasoning_content; details } ->
       on_event
         (ContentBlockDelta
            { index; delta = ReasoningDetailsDelta { reasoning_content; details } })
     | ToolUse { input; _ } ->
       on_event
         (ContentBlockDelta
            { index; delta = InputJsonSnapshot (Yojson.Safe.to_string input) })
     | Image { media_type; source }
     | Document { media_type; source }
     | Audio { media_type; source } ->
       (* Re-emit media payload through the typed media channel so a
          non-streamed media block survives an api_response -> synthetic SSE
          -> accumulator round-trip instead of collapsing to empty text. *)
       on_event
         (ContentBlockDelta
            { index; delta = MediaDelta { media_type; source } })
     | RedactedThinking _ | ToolReference _ | ToolResult _ -> ());
    on_event (ContentBlockStop { index })
  in
  let replay = Option.bind response.telemetry (fun telemetry -> telemetry.inline_content_replay) in
  (* [index] counts all wire blocks. [tool_ordinal] counts only tool calls,
     including unreadable calls that occupy a wire block of their own. *)
  let rec emit ~index ~tool_ordinal pending blocks rev_indices =
    match blocks with
    | [] ->
      List.iteri (fun offset call -> emit_unreadable (index + offset) call) pending;
      rev_indices
    | block :: rest ->
      let is_tool =
        match block with
        | ToolUse _ -> true
        | Text _ | Thinking _ | ReasoningDetails _ | RedactedThinking _ | ToolReference _
        | ToolResult _ | Image _ | Document _ | Audio _ -> false
      in
      (match pending with
       | call :: remaining when is_tool && call.tool_use_ordinal <= tool_ordinal ->
         emit_unreadable index call;
         emit ~index:(index + 1) ~tool_ordinal:(tool_ordinal + 1) remaining blocks rev_indices
       | [] | _ :: _ ->
         emit_content index block;
         let rev_indices = match replay with None -> [] | Some _ -> index :: rev_indices in
         let tool_ordinal = if is_tool then tool_ordinal + 1 else tool_ordinal in
         emit ~index:(index + 1) ~tool_ordinal pending rest rev_indices)
  in
  let rev_indices = emit ~index:0 ~tool_ordinal:0 unreadable response.content [] in
  (* Inline replay names positions in the canonical content. Unreadable calls
     can shift those positions in the stream. *)
  (match replay with
   | None -> ()
   | Some {Inline_content_replay.raw_content;block_indices} ->
     let stream_indices = Array.of_list (List.rev rev_indices) in
     let block_indices =
       List.map
         (fun position ->
            if position >= 0 && position < Array.length stream_indices
            then stream_indices.(position)
            else position)
         block_indices
     in
     on_event (InlineContentReplay {raw_content;block_indices}));
  on_event (MessageDelta { stop_reason = Some response.stop_reason; usage = None });
  on_event MessageStop
;;
