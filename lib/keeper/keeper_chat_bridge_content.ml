(* See [keeper_chat_bridge_content.mli]. *)

module Events = Keeper_chat_events
module State = Keeper_chat_bridge_state

let declared_channel : string -> Events.model_content_channel option = function
  | "text" -> Some Model_text
  | "thinking" | "reasoning" | "reasoning_details" | "redacted_thinking" ->
    Some Model_thinking
  | _ -> None
;;

let delta_channel (delta : Agent_core.Types.content_delta)
  : Events.model_content_channel option
  =
  match delta with
  | TextDelta _ | TextSnapshot _ -> Some Model_text
  | ThinkingDelta _
  | ThinkingSnapshot _
  | ReasoningDetailsDelta _
  | RedactedThinkingSnapshot _
  | ThinkingSignatureDelta _ -> Some Model_thinking
  | InputJsonDelta _ | InputJsonSnapshot _ | MediaDelta _ -> None
;;

let conflicts (t : State.t) ~index ~channel =
  let settled =
    match State.block_at t index with
    | Some (Non_tool (Content settled)) -> settled
    | Some
        ( Tool _
        | Broken_tool _
        | Native_tool _
        | Ended_native_tool _
        | Non_tool (Media _ | Broken_media) )
    | None -> None
  in
  match settled, channel with
  | Some settled, Some channel -> settled <> channel
  | None, _ | Some _, None -> false
;;

(* ------------------------------------------------------------------ *)
(* Activity *)

let activity (t : State.t) ~scope ~index ~channel state =
  Events.Model_content_activity
    { content_generation = t.generation
    ; content_scope = scope
    ; content_index = index
    ; content_provider_message_id = State.message_id t
    ; channel
    ; state
    }
;;

let set_content (t : State.t) content : State.t =
  { t with response = { t.response with content } }
;;

let has_ended (t : State.t) index =
  match State.Blocks.find_opt index t.response.content with
  | Some { ended; _ } -> ended
  | None -> false
;;

let end_block (t : State.t) ~scope ~index =
  match State.Blocks.find_opt index t.response.content with
  | Some { channel; ended = false } ->
    let content =
      State.Blocks.add index { State.channel; ended = true } t.response.content
    in
    State.says (set_content t content) [ activity t ~scope ~index ~channel Content_ended ]
  | Some { ended = true; _ } | None -> State.silent t
;;

let open_ends (t : State.t) =
  match t.response.scope with
  | None -> []
  | Some scope ->
    State.Blocks.bindings t.response.content
    |> List.filter_map (fun (index, ({ channel; ended } : State.content)) ->
      if ended then None else Some (activity t ~scope ~index ~channel Content_ended))
;;

let end_all (t : State.t) =
  set_content t
    (State.Blocks.map
       (fun (content : State.content) -> { content with ended = true })
       t.response.content)
;;

(* ------------------------------------------------------------------ *)
(* Deltas *)

let at_content t ~scope ~index ~channel ~delta write =
  State.outside_tools t ~scope ~index ~delta (function
    | None | Some (Content None) ->
      write (State.set_block t index (Non_tool (Content (Some channel))))
    | Some (Content (Some _) | Media _ | Broken_media) -> write t)
;;

(* The first words of a block tell the reader that it is at work, and the
   later ones say nothing more: they carry the same fact. Every journal line
   costs a locked, durable append, so a block of N deltas writes one activity
   line instead of N. A reader that needs to know output kept arriving reads
   the deltas, which are in the journal: a thinking delta names its block, a
   text delta only its response. *)
let write (t : State.t) ~scope ~index ~channel ~text event =
  if String.equal text "" || State.Blocks.mem index t.response.content
  then State.says t [ event ]
  else (
    let content =
      State.Blocks.add index { State.channel; ended = false } t.response.content
    in
    State.says (set_content t content)
      [ event; activity t ~scope ~index ~channel Content_observed ])
;;

let text t ~redact_text ~scope ~index text =
  let channel = Events.Model_text in
  at_content t ~scope ~index ~channel ~delta:"text" (fun t ->
    let t : State.t =
      { t with
        response =
          { t.response with
            message_has_text =
              t.response.message_has_text || not (String.equal text "")
          }
      }
    in
    let text = redact_text text in
    write t ~scope ~index ~channel ~text
      (Text_delta { text; response = Observed_response (State.response_id t ~scope) }))
;;

let reasoning t ~redact_text ~scope ~index ~delta ~event text =
  let channel = Events.Model_thinking in
  at_content t ~scope ~index ~channel ~delta (fun t ->
    let text = redact_text text in
    write t ~scope ~index ~channel ~text
      (event ~text ~response:(State.response_id t ~scope)))
;;

let thinking t ~redact_text ~scope ~index ~delta text =
  reasoning t ~redact_text ~scope ~index ~delta text ~event:(fun ~text ~response ->
    Events.Agent_core_thinking_delta { index; delta = text; response })
;;

let thinking_snapshot t ~redact_text ~scope ~index text =
  reasoning t ~redact_text ~scope ~index ~delta:"thinking-snapshot" text
    ~event:(fun ~text ~response ->
      Events.Agent_core_thinking_snapshot { index; snapshot = text; response })
;;

let opaque_reasoning t ~scope ~index ~delta events =
  at_content t ~scope ~index ~channel:Events.Model_thinking ~delta (fun t ->
    State.says t events)
;;
