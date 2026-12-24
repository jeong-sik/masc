open Runtime_codex_error.Shared_json
open Result.Syntax

(* Human prose and ad-hoc scalar fields are observational detail only. *)
let turn_error_detail ~message error_fields =
  let annotation (name, value) =
    if String.equal name "message"
    then None
    else (
      match value with
      | `String value when String.trim value <> "" ->
        Some (name ^ "=" ^ String.trim value)
      | `Int value -> Some (name ^ "=" ^ string_of_int value)
      | `Intlit value -> Some (name ^ "=" ^ value)
      | `Bool value -> Some (name ^ "=" ^ string_of_bool value)
      | `Float value -> Some (name ^ "=" ^ Printf.sprintf "%g" value)
      | `String _ | `Null | `Assoc _ | `List _ -> None)
  in
  match List.filter_map annotation error_fields with
  | [] -> message
  | annotations -> message ^ " (" ^ String.concat " " annotations ^ ")"
;;

type codex_error_info_reading =
  | Context_window
  | Turn_failure of Runtime_codex_error.Codex_error_info.t

(* Codex can carry a Responses WebSocket error as a JSON-encoded [message]
   with [codexErrorInfo=other]. Decode that provider envelope, not its prose,
   so its context refusal reaches the same effect-aware recovery as the
   official enum. An explicit classification other than [other] still wins. *)
let wrapped_context_window_error message =
  try
    let json = Yojson.Safe.from_string message in
    match validate_unique_object_keys ~stage:"Responses error" ~path:"$" json with
    | Error _ -> false
    | Ok () ->
      (match json with
       | `Assoc fields ->
         (match List.assoc_opt "type" fields, List.assoc_opt "status" fields,
                List.assoc_opt "error" fields with
          | Some (`String "error"), Some (`Int 400), Some (`Assoc error) ->
            (match List.assoc_opt "type" error, List.assoc_opt "param" error,
                   List.assoc_opt "code" error with
             | Some (`String "invalid_request_error"), Some (`String "input"),
               Some (`String "context_length_exceeded") -> true
             | _ -> false)
          | _ -> false)
       | _ -> false)
  with Yojson.Json_error _ -> false
;;

let codex_error_info_of_json ~message json =
  let open Runtime_codex_error.Codex_error_info in
  let unrecognized = Turn_failure (Unrecognized json) in
  let http_status_code fields =
    match List.assoc_opt "httpStatusCode" fields with
    | None | Some `Null -> Some None
    | Some (`Int code) -> Some (Some code)
    | Some _ -> None
  in
  let with_status constructor = function
    | `Assoc fields ->
      (match http_status_code fields with
       | Some http_status_code -> Turn_failure (constructor http_status_code)
       | None -> unrecognized)
    | _ -> unrecognized
  in
  match json with
  | `String "contextWindowExceeded" -> Context_window
  | `String "sessionBudgetExceeded" -> Turn_failure Session_budget_exceeded
  | `String "usageLimitExceeded" -> Turn_failure Usage_limit_exceeded
  | `String "rateLimitExceeded" -> Turn_failure Rate_limit_exceeded
  | `String "serverOverloaded" -> Turn_failure Server_overloaded
  | `String "cyberPolicy" -> Turn_failure Cyber_policy
  | `String "misalignmentPolicyViolation" ->
    Turn_failure Misalignment_policy_violation
  | `String "internalServerError" -> Turn_failure Internal_server_error
  | `String "unauthorized" -> Turn_failure Unauthorized
  | `String "badRequest" -> Turn_failure Bad_request
  | `String "threadRollbackFailed" -> Turn_failure Thread_rollback_failed
  | `String "sandboxError" -> Turn_failure Sandbox_error
  | `String "other" ->
    if wrapped_context_window_error message then Context_window else Turn_failure Other
  | `Assoc [ ("httpConnectionFailed", payload) ] ->
    with_status
      (fun http_status_code ->
        Http_connection_failed { http_status_code })
      payload
  | `Assoc [ ("responseStreamConnectionFailed", payload) ] ->
    with_status
      (fun http_status_code ->
        Response_stream_connection_failed { http_status_code })
      payload
  | `Assoc [ ("responseStreamDisconnected", payload) ] ->
    with_status
      (fun http_status_code ->
        Response_stream_disconnected { http_status_code })
      payload
  | `Assoc [ ("responseTooManyFailedAttempts", payload) ] ->
    with_status
      (fun http_status_code ->
        Response_too_many_failed_attempts { http_status_code })
      payload
  | `Assoc [ ("activeTurnNotSteerable", `Assoc fields) ] ->
    (match List.assoc_opt "turnKind" fields with
     | Some (`String "review") ->
       Turn_failure (Active_turn_not_steerable { turn_kind = Review })
     | Some (`String "compact") ->
       Turn_failure (Active_turn_not_steerable { turn_kind = Compact })
     | Some _ | None -> unrecognized)
  | `String _ | `Assoc _ | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _
  | `List _ ->
    unrecognized
;;

let terminal_http_status ~message fields =
  match List.assoc_opt "codexErrorInfo" fields with
  | None -> None
  | Some json ->
      (match codex_error_info_of_json ~message json with
       | Turn_failure
           (Http_connection_failed { http_status_code }
           | Response_stream_connection_failed { http_status_code }
           | Response_stream_disconnected { http_status_code }
           | Response_too_many_failed_attempts { http_status_code }) ->
           (match http_status_code with
            | Some status when status >= 400 && status <= 599 -> Some status
            | Some _ | None -> None)
       | Context_window
       | Turn_failure
           (Session_budget_exceeded | Usage_limit_exceeded | Rate_limit_exceeded
           | Server_overloaded | Cyber_policy | Misalignment_policy_violation
           | Internal_server_error | Unauthorized | Bad_request | Thread_rollback_failed
           | Sandbox_error | Other | Active_turn_not_steerable _ | Unrecognized _) ->
           None)
;;

let turn_error_of_fields ~tool_effect_attempted ~response_emitted ~message error_fields =
  let detail = turn_error_detail ~message error_fields in
  match List.assoc_opt "codexErrorInfo" error_fields with
  | None | Some `Null ->
    if wrapped_context_window_error message
    then Runtime_codex_error.Context_window_exceeded { message; tool_effect_attempted; response_emitted }
    else Runtime_codex_error.Turn_failed { detail; codex_error_info = None; tool_effect_attempted; response_emitted }
  | Some json ->
    (match codex_error_info_of_json ~message json with
     | Context_window -> Runtime_codex_error.Context_window_exceeded { message; tool_effect_attempted; response_emitted }
     | Turn_failure info -> Runtime_codex_error.Turn_failed { detail; codex_error_info = Some info; tool_effect_attempted; response_emitted })
;;

let turn_error ~tool_effect_attempted ~response_emitted fields =
  match List.assoc_opt "error" fields with
  | Some (`Assoc error_fields) ->
    let message =
      match List.assoc_opt "message" error_fields with
      | Some (`String message) when String.trim message <> "" ->
        String.trim message
      | _ -> "turn failed without a typed error message"
    in
    turn_error_of_fields ~tool_effect_attempted ~response_emitted ~message error_fields
  | Some _ | None ->
    Runtime_codex_error.Turn_failed
      { detail = "turn failed without an error object"; codex_error_info = None
      ; tool_effect_attempted; response_emitted }
;;

type streamed_texts =
  { buffers : (string option, Buffer.t) Hashtbl.t
  ; reasoning_buffers : (string * Runtime_codex_turn.reasoning_part, Buffer.t) Hashtbl.t
  ; completed_texts : (string, unit) Hashtbl.t
  ; completed_reasoning : (string * Runtime_codex_turn.reasoning_part, unit) Hashtbl.t
  ; completed_reasoning_items : (string, unit) Hashtbl.t
  ; native_items : (string, Runtime_codex_item.item_kind) Hashtbl.t
      (* Native start/completion lifetime. *)
  ; declared_phases : (string, Runtime_codex_item.message_phase) Hashtbl.t
      (* The phase [item/started] declared for an agent message, read while
         the message has not completed. *)
  ; mutable current_item : string option
  ; mutable unfinished_messages : string option list
      (* Agent messages that streamed since the last completed agent message,
         newest delta first. A completed message empties it, so a message
         that streamed before a later completion and never completed itself
         is not read as the reply. *)
  ; mutable assistant_message_completed : bool
  ; seen_media_item_ids : (string, unit) Hashtbl.t
  ; mutable next_synth_media_idx : int
  ; mutable media_outputs_rev : Runtime_codex_turn.media_output list
  }

let record_media_output ~on_stream_event streamed_texts (media : Runtime_codex_turn.media_output) =
  if not (Hashtbl.mem streamed_texts.seen_media_item_ids media.Runtime_codex_turn.item_id) then begin
    Hashtbl.add streamed_texts.seen_media_item_ids media.Runtime_codex_turn.item_id ();
    streamed_texts.media_outputs_rev <- media :: streamed_texts.media_outputs_rev;
    Runtime_codex_turn.emit_stream_event on_stream_event (Runtime_codex_turn.Media_output media)
  end
;;

(* What an unfinished message offers as the reply: its streamed text, unless
   [item/started] declared it commentary. It never completed, so it is a
   fallback even when it was declared the final answer. *)
let unfinished_message_text streamed_texts key =
  let declared =
    match key with
    | Some item_id -> Hashtbl.find_opt streamed_texts.declared_phases item_id
    | None -> None
  in
  match Runtime_codex_item.reply_candidacy declared with
  | Runtime_codex_item.Not_a_reply -> None
  | Runtime_codex_item.Final_reply | Runtime_codex_item.Fallback_reply ->
    Option.map Buffer.contents (Hashtbl.find_opt streamed_texts.buffers key)
;;

(* The [response_emitted] axis for [Context_window_exceeded], derived from
   state already observed on this turn: a non-blank final text, any streamed
   visible text, or a completed assistant message. Not a new guess. *)
let response_emitted_of ~seen_final streamed_texts =
  (match seen_final with
   | Some text when String.trim text <> "" -> true
   | Some _ | None -> false)
  || streamed_texts.assistant_message_completed
  || streamed_texts.media_outputs_rev <> []
  || (Hashtbl.to_seq_values streamed_texts.buffers
      |> Seq.exists (fun buffer -> String.trim (Buffer.contents buffer) <> ""))
;;

(* The reply. A final answer comes first: the terminal list's newest, then
   [seen_final], the newest [item/completed] one. Otherwise the newest message
   that is not commentary and not blank is the reply, completed or not:
   - an unfinished message, the newest delta first: it streamed after every
     completion this turn saw;
   - then the terminal list's newest fallback, which repeats or extends the
     notified completions;
   - then [seen_fallback], the newest notified one.
   Two messages are never joined into one reply. A terminal list that names
   a message no [item/completed] reported completed it at a point this client
   never saw, which ends every unfinished message.

   With no reply, a turn that ran a MASC tool, completed an agent message or
   streamed visible text completes with empty text, and the Keeper's
   acceptance decides it. A turn with none of them carried no assistant
   message. *)
let terminal_result ~thread_id ~turn_id ~seen_final ~seen_fallback ~streamed_texts
    ~on_stream_event ~tool_calls_observed ~tool_effect_attempted params =
  let stage = "turn/completed" in
  let* fields = assoc_at stage params in
  let* terminal_thread_id = required_string stage "threadId" fields in
  if terminal_thread_id <> thread_id
  then Runtime_codex_error.protocol_error stage "terminal threadId does not match thread/start"
  else
    let* turn_json = required_member stage "turn" fields in
    let* turn_fields = assoc_at stage turn_json in
    let* terminal_turn_id = required_string stage "id" turn_fields in
    if terminal_turn_id <> turn_id
    then Runtime_codex_error.protocol_error stage "terminal turn id does not match turn/start"
    else
      let* status = required_string stage "status" turn_fields in
      match status with
      | "failed" ->
        Error
          (turn_error
             ~tool_effect_attempted
             ~response_emitted:(response_emitted_of ~seen_final streamed_texts)
             turn_fields)
      | "interrupted" -> Error Runtime_codex_error.Turn_interrupted
      | "inProgress" -> Runtime_codex_error.protocol_error stage "terminal notification carried inProgress status"
      | "completed" ->
        let* items = required_member stage "items" turn_fields in
        (match items with
         | `List item_list ->
           let synth_idx = ref 0 in
           List.iter
             (fun item ->
                let has_explicit_id =
                  match item with
                  | `Assoc fields ->
                    (match List.assoc_opt "id" fields with
                     | Some (`String s) when String.trim s <> "" -> true
                     | _ -> false)
                  | _ -> false
                in
                let fallback_idx = !synth_idx in
                match Runtime_codex_item.decode_image_generation_item ~fallback_idx item with
                | Some media ->
                  if not has_explicit_id then incr synth_idx;
                  record_media_output ~on_stream_event streamed_texts media
                | None -> ())
             item_list
         | _ -> ());
        let* terminal_final, terminal_fallback, terminal_message_completed,
             terminal_completion_unnotified =
          Runtime_codex_item.messages_of_items ~stage ~notified:streamed_texts.completed_texts items in
        let visible_text = function
          | Some text when String.trim text <> "" -> Some text
          | Some _ | None -> None
        in
        let unfinished =
          if terminal_completion_unnotified then None
          else
            List.find_map
              (fun key -> visible_text (unfinished_message_text streamed_texts key))
              streamed_texts.unfinished_messages
        in
        let text =
          match
            visible_text terminal_final,
            visible_text seen_final,
            unfinished,
            visible_text terminal_fallback,
            visible_text seen_fallback
          with
          | Some text, _, _, _, _ | None, Some text, _, _, _
          | None, None, Some text, _, _ | None, None, None, Some text, _
          | None, None, None, None, Some text -> Some text
          | None, None, None, None, None -> None
        in
        let streamed_visible_text () =
          Hashtbl.to_seq_values streamed_texts.buffers
          |> Seq.exists (fun buffer -> String.trim (Buffer.contents buffer) <> "")
        in
        (match text with
         | Some text -> Ok text
         | None when tool_calls_observed || streamed_texts.assistant_message_completed
                     || terminal_message_completed || streamed_visible_text ()
                     || streamed_texts.media_outputs_rev <> [] -> Ok ""
         | None -> Runtime_codex_error.protocol_error stage "completed turn has no assistant message")
      | other -> Runtime_codex_error.protocol_error stage (Printf.sprintf "unknown turn status %S" other)
;;

(* What this decides is identity: does this delta belong to the turn we are
   awaiting. threadId, turnId and itemId are identifiers, so emptiness in one
   of them is malformed and stays rejected.

   delta carries stream payload forwarded to the turn's typed stream callback,
   and an empty or whitespace chunk is ordinary in a streaming protocol. Requiring it to be
   non-empty turned such a chunk into a terminal protocol error, which put the
   official-client session into Recovery_required and made every later turn for
   that keeper fail closed on `official_client_session.claim` until an operator
   resolved it by hand. Three such chunks accounted for 3,236 rejected turns
   across three Keepers in one retained log window (#27967). *)
let item_delta_notification ~method_ ~thread_id ~turn_id params =
  let* fields = assoc_at method_ params in
  let* notification_thread_id = required_string method_ "threadId" fields in
  let* notification_turn_id = required_string method_ "turnId" fields in
  (* [delta] stays required: its presence is what makes this frame an item
     delta, and the identity check below is only meaningful on one. Its
     *content* is forwarded without non-empty validation -- #27967 rejected empty chunks a provider
     legitimately sends. [itemId] carries neither role. Nothing here reads it,
     so a frame that omits it or sends it empty changes nothing this function
     decides, while requiring it adds one more way to end a turn (#28010). *)
  let* delta = Runtime_codex_error.required_string_any method_ "delta" fields in
  if notification_thread_id <> thread_id || notification_turn_id <> turn_id
  then Runtime_codex_error.protocol_error method_ "item delta identity does not match the active turn"
  else Ok delta
;;

(* Optional item correlation at the notification boundary. Assistant deltas
   may still stream without it (#28010); native progress cannot attach to a
   tool without an exact item id and matching active item kind. *)
let notification_item_id params =
  match params with
  | `Assoc fields ->
    (match List.assoc_opt "itemId" fields with
     | Some (`String item_id) when String.trim item_id <> "" -> Some item_id
     | Some _ | None -> None)
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ -> None
;;

(* One [TokenUsageBreakdown] of a [thread/tokenUsage/updated] frame. Codex
   copies the provider's Responses usage into it unchanged (rust-v0.156.1,
   codex-api/src/sse/responses.rs), and masc reads it as an
   [Agent_core.Types.api_usage], whose [input_tokens] includes the cache
   reads and writes. So its counts must nest: cache reads and writes are
   part of the input, reasoning is part of the output, and nothing is output
   without input. Measured 2026-09-25 over 64,410 breakdowns (62,946 with
   cache reads, 60,187 with reasoning, none with cache writes): none broke
   these. A breakdown that breaks them is a shape this reading does not know:
   an estimate or a fill that gained a count besides its total, or a provider
   that counts input apart from its cache. Read on, it would put a count
   nobody sent in the usage ledger. The whole frame is refused: its [total]
   was counted the same way. *)
let token_usage_breakdown stage usage_fields name =
  let* breakdown_json = required_member stage name usage_fields in
  let* breakdown = assoc_at stage breakdown_json in
  let* input_tokens = Runtime_codex_error.required_count stage "inputTokens" breakdown in
  let* cached_input_tokens = Runtime_codex_error.required_count stage "cachedInputTokens" breakdown in
  let* output_tokens = Runtime_codex_error.required_count stage "outputTokens" breakdown in
  let* reasoning_output_tokens = Runtime_codex_error.required_count stage "reasoningOutputTokens" breakdown in
  let* total_tokens = Runtime_codex_error.required_count stage "totalTokens" breakdown in
  let* cache_write_input_tokens =
    match List.assoc_opt "cacheWriteInputTokens" breakdown with
    | None -> Ok None
    | Some _ ->
      Result.map Option.some (Runtime_codex_error.required_count stage "cacheWriteInputTokens" breakdown)
  in
  let* () =
    if cached_input_tokens + Option.value cache_write_input_tokens ~default:0 > input_tokens
    then
      Runtime_codex_error.protocol_error
        stage
        (Printf.sprintf "%S counts more cache reads and writes than input" name)
    else if reasoning_output_tokens > output_tokens
    then Runtime_codex_error.protocol_error stage (Printf.sprintf "%S counts more reasoning than output" name)
    else if input_tokens = 0 && output_tokens > 0
    then Runtime_codex_error.protocol_error stage (Printf.sprintf "%S counts output without input" name)
    else Ok ()
  in
  Ok
    { Runtime_codex_turn.input_tokens
    ; cached_input_tokens
    ; cache_write_input_tokens
    ; output_tokens
    ; reasoning_output_tokens
    ; total_tokens
    }
;;

(* thread/tokenUsage/updated carries the thread's running totals and the
   [last] breakdown of the turn it names. Identity decides whether the frame
   is about the turn this call awaits: one for another thread or turn is an
   observation about work nobody here is waiting on, so it changes nothing
   rather than ending the turn (#27967 is what a needless identity failure
   costs). A frame that is ours but malformed is a protocol error: these
   counts reach the usage ledger, and a half-read breakdown would be a number
   nobody sent. *)
let token_usage_notification ~thread_id ~turn_id params =
  let stage = "thread/tokenUsage/updated" in
  let* fields = assoc_at stage params in
  let* notification_thread_id = required_string stage "threadId" fields in
  let* notification_turn_id = required_string stage "turnId" fields in
  if notification_thread_id <> thread_id || notification_turn_id <> turn_id
  then Ok None
  else
    let* usage_json = required_member stage "tokenUsage" fields in
    let* usage_fields = assoc_at stage usage_json in
    let* last = token_usage_breakdown stage usage_fields "last" in
    let* thread_total = token_usage_breakdown stage usage_fields "total" in
    let* model_context_window =
      match List.assoc_opt "modelContextWindow" usage_fields with
      | None | Some `Null -> Ok None
      | Some (`Int window) when window > 0 -> Ok (Some window)
      | Some _ ->
        Runtime_codex_error.protocol_error stage "field \"modelContextWindow\" must be a positive integer or null"
    in
    Ok (Some (last, thread_total, model_context_window))
;;

(* Codex MCP requests include approvals and forms, independently of shell
   approvalPolicy. This host cannot collect their input. Cancel that request,
   never grant permission or attribute a denial to the user, and let Codex
   continue with the MASC dynamic tools whose own gates remain authoritative.
   Schema: codex app-server generate-json-schema (0.153.4),
   McpServerElicitationRequestParams / McpServerElicitationRequestResponse. *)
let cancel_unhandled_elicitation io ~thread_id ~turn_id ~on_stream_event ~id params =
  let stage = "mcpServer/elicitation/request" in
  let* fields = assoc_at stage params in
  let* request_thread = required_string stage "threadId" fields in
  let* request_turn = optional_string stage "turnId" fields in
  let* server_name = required_string stage "serverName" fields in
  let* _message = Runtime_codex_error.required_string_any stage "message" fields in
  let* mode_name = required_string stage "mode" fields in
  let* mode =
    match mode_name with
    | "form" ->
      let* schema = required_member stage "requestedSchema" fields in
      let* schema_fields = assoc_at stage schema in
      let* schema_type = required_string stage "type" schema_fields in
      let* properties = required_member stage "properties" schema_fields in
      let* _properties = assoc_at stage properties in
      if String.equal schema_type "object" then Ok Runtime_codex_turn.Form
      else Runtime_codex_error.protocol_error stage "form requestedSchema.type must be object"
    | "openai/form" | "openaiForm" ->
      let* _schema = required_member stage "requestedSchema" fields in
      Ok Runtime_codex_turn.Openai_form
    | "url" ->
      let* _url = required_string stage "url" fields in
      let* _elicitation_id = required_string stage "elicitationId" fields in
      Ok Runtime_codex_turn.Url
    | _ -> Runtime_codex_error.protocol_error stage "unknown elicitation mode"
  in
  if not (String.equal request_thread thread_id)
     || (match request_turn with Some value -> not (String.equal value turn_id) | None -> false)
  then Runtime_codex_error.protocol_error stage "elicitation identity does not match the active thread/turn"
  else (
    io.Runtime_codex_wire.send Runtime_codex_wire.Control (`Assoc [ "id", id; "result", `Assoc ["action", `String "cancel"; "content", `Null] ]);
    Log.Runtime_agent.info
      "Codex MCP elicitation cancelled because host input is unavailable (server=%s)" server_name;
    Runtime_codex_turn.emit_stream_event on_stream_event
      (Runtime_codex_turn.Elicitation_cancelled { server_name; mode; reason = Runtime_codex_turn.Host_input_unavailable });
    Ok ())
;;

let complete_reasoning_item ~stage ~on_stream_event streamed_texts item =
  let* fields = assoc_at stage item in
  let* item_id = required_string stage "id" fields in
  let complete_parts field part =
    let* parts = match List.assoc_opt field fields with
      | None -> Ok []
      | Some (`List values) -> Ok values
      | Some _ -> Runtime_codex_error.protocol_error stage (field ^ " must be an array") in
    List.fold_left (fun result (index, value) ->
      let* () = result in
      let* text = match value with
        | `String text -> Ok text
        | _ -> Runtime_codex_error.protocol_error stage (field ^ " entries must be strings") in
      let part = part index in
      let key = item_id, part in
      let buffer = match Hashtbl.find_opt streamed_texts.reasoning_buffers key with
        | Some buffer -> buffer
        | None -> let buffer = Buffer.create 256 in
            Hashtbl.add streamed_texts.reasoning_buffers key buffer; buffer in
      let prefix = Buffer.contents buffer in
      if String.starts_with ~prefix text then begin
        let delta = String.sub text (String.length prefix) (String.length text - String.length prefix) in
        if (Hashtbl.mem streamed_texts.completed_reasoning key
            || Hashtbl.mem streamed_texts.completed_reasoning_items item_id) && delta <> "" then
          Runtime_codex_error.protocol_error stage "completed reasoning changed after its content boundary"
        else begin
        Buffer.add_string buffer delta;
        if delta <> "" then Runtime_codex_turn.emit_stream_event on_stream_event (Runtime_codex_turn.Thinking_delta {item_id; part; delta});
        if not (Hashtbl.mem streamed_texts.completed_reasoning key) then begin
          Hashtbl.add streamed_texts.completed_reasoning key ();
          Runtime_codex_turn.emit_stream_event on_stream_event (Runtime_codex_turn.Thinking_completed {item_id; part})
        end;
        Ok ()
        end
      end else Runtime_codex_error.protocol_error stage "completed reasoning conflicts with streamed content")
      (Ok ()) (List.mapi (fun index value -> index, value) parts)
  in
  let* () = complete_parts "summary" (fun index -> Runtime_codex_turn.Summary index) in
  let* () = complete_parts "content" (fun index -> Runtime_codex_turn.Content index) in
  let compare_reasoning_key (id1, p1) (id2, p2) =
    let c = String.compare id1 id2 in
    if c <> 0 then c
    else
      match p1, p2 with
      | Runtime_codex_turn.Summary a, Runtime_codex_turn.Summary b | Runtime_codex_turn.Content a, Runtime_codex_turn.Content b -> Int.compare a b
      | Runtime_codex_turn.Summary _, Runtime_codex_turn.Content _ -> -1
      | Runtime_codex_turn.Content _, Runtime_codex_turn.Summary _ -> 1
  in
  (* The item closes every observed part, including one whose full text the
     completion payload does not restate. Sort to keep closure deterministic. *)
  Hashtbl.to_seq_keys streamed_texts.reasoning_buffers |> List.of_seq
  |> List.filter (fun (id, _) -> id = item_id)
  |> List.sort compare_reasoning_key
  |> List.iter (fun ((_, part) as key) ->
       if not (Hashtbl.mem streamed_texts.completed_reasoning key) then begin
         Hashtbl.add streamed_texts.completed_reasoning key ();
         Runtime_codex_turn.emit_stream_event on_stream_event (Runtime_codex_turn.Thinking_completed {item_id; part})
       end);
  Hashtbl.replace streamed_texts.completed_reasoning_items item_id ();
  Ok ()
;;

let rec await_turn_terminal io ~terminal_tools_closed ~tools ~tool_call_count ~tool_effect_attempted ~model_context_window ~thread_id ~turn_id ~model ~seen_final
    ~seen_fallback ~seen_usage ~streamed_texts ~on_stream_event =
  let continue () = await_turn_terminal io ~terminal_tools_closed ~tools
      ~tool_call_count ~tool_effect_attempted ~model_context_window ~thread_id ~turn_id
      ~model ~seen_final ~seen_fallback ~seen_usage ~streamed_texts ~on_stream_event in
  let* message = io.Runtime_codex_wire.receive () in
  match message with
  | Runtime_codex_wire.Response _ | Runtime_codex_wire.Response_error _ ->
    Runtime_codex_error.protocol_error "turn" "received an unsolicited JSON-RPC response"
  | Runtime_codex_wire.Server_request { id; method_ = "mcpServer/elicitation/request"; params } ->
    let* () = cancel_unhandled_elicitation io ~thread_id ~turn_id ~on_stream_event ~id params in
    await_turn_terminal io ~terminal_tools_closed ~tools ~tool_call_count ~tool_effect_attempted ~model_context_window ~thread_id ~turn_id ~model
      ~seen_final ~seen_fallback ~seen_usage ~streamed_texts ~on_stream_event
  | Runtime_codex_wire.Server_request { id; method_; _ } ->
    Runtime_codex_wire.reject_server_request io id;
    Error (Runtime_codex_error.Unsupported_server_request method_)
  | Runtime_codex_wire.Notification { method_ = "item/agentMessage/delta" as method_; params } ->
    let* delta = item_delta_notification ~method_ ~thread_id ~turn_id params in
    let item_id = notification_item_id params in
    let key = match item_id with
      | Some _ -> item_id
      | None -> streamed_texts.current_item in
    let* () = match key with
      | Some id when Hashtbl.mem streamed_texts.completed_texts id ->
          Runtime_codex_error.protocol_error method_ "text delta arrived after item completion"
      | Some _ | None -> Ok () in
    let buffer = match Hashtbl.find_opt streamed_texts.buffers key with
      | Some buffer -> buffer
      | None ->
          let buffer = match key, Hashtbl.find_opt streamed_texts.buffers None with
            | Some _, Some unnamed ->
                Hashtbl.remove streamed_texts.buffers None; unnamed
            | _ -> Buffer.create 256 in
          Hashtbl.add streamed_texts.buffers key buffer; buffer in
    streamed_texts.current_item <- key;
    streamed_texts.unfinished_messages <-
      key
      :: List.filter (fun other -> not (Option.equal String.equal other key))
           streamed_texts.unfinished_messages;
    Buffer.add_string buffer delta;
    Runtime_codex_turn.emit_stream_event on_stream_event (Runtime_codex_turn.Text_delta {item_id; delta});
    await_turn_terminal
      io ~terminal_tools_closed
      ~tools
      ~tool_call_count ~tool_effect_attempted ~model_context_window
      ~thread_id
      ~turn_id
      ~model
      ~seen_final
      ~seen_fallback
      ~seen_usage
      ~streamed_texts ~on_stream_event
  | Runtime_codex_wire.Notification
      { method_ = (("item/reasoning/summaryTextDelta" | "item/reasoning/textDelta") as method_)
      ; params
      } ->
    let* delta = item_delta_notification ~method_ ~thread_id ~turn_id params in
    let* fields = assoc_at method_ params in
    let* item_id = required_string method_ "itemId" fields in
    let* part = match method_ with
      | "item/reasoning/summaryTextDelta" ->
          let* index = Runtime_codex_error.required_count method_ "summaryIndex" fields in Ok (Runtime_codex_turn.Summary index)
      | _ -> let* index = Runtime_codex_error.required_count method_ "contentIndex" fields in Ok (Runtime_codex_turn.Content index) in
    let key = item_id, part in
    let* () = if Hashtbl.mem streamed_texts.completed_reasoning_items item_id then
      Runtime_codex_error.protocol_error method_ "reasoning delta arrived after item completion"
      else Ok () in
    let buffer = match Hashtbl.find_opt streamed_texts.reasoning_buffers key with
      | Some buffer -> buffer
      | None -> let buffer = Buffer.create 256 in
          Hashtbl.add streamed_texts.reasoning_buffers key buffer; buffer in
    Buffer.add_string buffer delta;
    if delta <> "" then Runtime_codex_turn.emit_stream_event on_stream_event (Runtime_codex_turn.Thinking_delta {item_id; part; delta});
    continue ()
  | Runtime_codex_wire.Notification { method_ = "item/plan/delta" as method_; params } ->
    let* (_ : string) = item_delta_notification ~method_ ~thread_id ~turn_id params in
    await_turn_terminal
      io ~terminal_tools_closed
      ~tools
      ~tool_call_count ~tool_effect_attempted ~model_context_window
      ~thread_id
      ~turn_id
      ~model
      ~seen_final
      ~seen_fallback
      ~seen_usage
      ~streamed_texts ~on_stream_event
  | Runtime_codex_wire.Notification {method_="item/commandExecution/outputDelta" as method_; params} ->
    let* delta = item_delta_notification ~method_ ~thread_id ~turn_id params in
    (match notification_item_id params with
     | Some item_id when Hashtbl.find_opt streamed_texts.native_items item_id = Some Runtime_codex_item.Command_execution
                         && delta <> "" ->
         Runtime_codex_turn.emit_stream_event on_stream_event (Runtime_codex_turn.Native_tool_progress
           {item_id; progress=Runtime_native_tools.Output_observed {byte_count=String.length delta}})
     | Some _ | None -> ());
    continue ()
  | Runtime_codex_wire.Notification {method_="item/mcpToolCall/progress" as method_; params} ->
    let* fields = assoc_at method_ params in
    let* notification_thread = required_string method_ "threadId" fields in
    let* notification_turn = required_string method_ "turnId" fields in
    let* message = Runtime_codex_error.required_string_any method_ "message" fields in
    let* () = if notification_thread <> thread_id || notification_turn <> turn_id
      then Runtime_codex_error.protocol_error method_ "MCP progress identity does not match the active turn" else Ok () in
    (match notification_item_id params with
     | Some item_id when Hashtbl.find_opt streamed_texts.native_items item_id = Some Runtime_codex_item.Mcp_tool_call ->
         Runtime_codex_turn.emit_stream_event on_stream_event (Runtime_codex_turn.Native_tool_progress
           {item_id; progress=Runtime_native_tools.Message_reported {message}})
     | Some _ | None -> ());
    continue ()
  | Runtime_codex_wire.Notification {method_="item/fileChange/outputDelta" as method_; params} ->
    let* (_ : string) = item_delta_notification ~method_ ~thread_id ~turn_id params in
    continue ()
  | Runtime_codex_wire.Notification { method_ = "item/started"; params } ->
    let stage = "item/started" in
    let* item = Runtime_codex_item.active_turn_item ~stage ~thread_id ~turn_id params in
    let* tool_item = Runtime_codex_item.tool_item_of_item ~stage item in
    let* kind = Runtime_codex_item.item_kind_of_item ~stage item in
    let* message = Runtime_codex_item.agent_message_phase_of_item ~stage item in
    (match message with
     | Some (Some item_id, Some phase) ->
       Hashtbl.replace streamed_texts.declared_phases item_id phase
     | Some (Some _, None) | Some (None, (Some _ | None)) | None -> ());
    (match tool_item with
     | None -> ()
     | Some { Runtime_codex_item.call_id; observation } ->
       if not (Hashtbl.mem streamed_texts.native_items call_id) then
         Hashtbl.add streamed_texts.native_items call_id kind;
       Option.iter
         (fun observation ->
            tool_effect_attempted := true;
            Runtime_codex_turn.emit_stream_event on_stream_event (Runtime_codex_turn.Native_tool_started observation))
         observation);
    await_turn_terminal
      io ~terminal_tools_closed ~tools ~tool_call_count ~tool_effect_attempted ~model_context_window ~thread_id ~turn_id ~model ~seen_final ~seen_fallback
      ~seen_usage ~streamed_texts ~on_stream_event
  | Runtime_codex_wire.Notification { method_ = "item/completed"; params } ->
    let stage = "item/completed" in
    let* item = Runtime_codex_item.active_turn_item ~stage ~thread_id ~turn_id params in
    let* kind = Runtime_codex_item.item_kind_of_item ~stage item in
    let* () = match kind with
     | Runtime_codex_item.Compaction_item -> Runtime_codex_turn.emit_stream_event on_stream_event Runtime_codex_turn.Compaction_observed; Ok ()
     | Runtime_codex_item.Reasoning_item -> complete_reasoning_item ~stage ~on_stream_event streamed_texts item
     | Runtime_codex_item.Image_generation_item ->
       let has_explicit_id =
         match item with
         | `Assoc fields ->
           (match List.assoc_opt "id" fields with
            | Some (`String s) when String.trim s <> "" -> true
            | _ -> false)
         | _ -> false
       in
       let fallback_idx = streamed_texts.next_synth_media_idx in
       (match Runtime_codex_item.decode_image_generation_item ~fallback_idx item with
        | Some media ->
          if not has_explicit_id
          then streamed_texts.next_synth_media_idx <- fallback_idx + 1;
          record_media_output ~on_stream_event streamed_texts media
        | None -> ());
       Ok ()
     | Runtime_codex_item.Command_execution | Runtime_codex_item.File_change | Runtime_codex_item.Mcp_tool_call | Runtime_codex_item.Sleep | Runtime_codex_item.Model_item
     | Runtime_codex_item.Dynamic_tool_item | Runtime_codex_item.Unclassified_item _ -> Ok () in
    let* tool_item = Runtime_codex_item.tool_item_of_item ~stage item in
    let* completion = Runtime_codex_item.native_completion_of_item ~stage ~kind item in
    (match tool_item with
     | None -> ()
     | Some { Runtime_codex_item.call_id; observation } ->
       Hashtbl.remove streamed_texts.native_items call_id;
       Option.iter
         (fun observation ->
            tool_effect_attempted := true;
            Runtime_codex_turn.emit_stream_event on_stream_event (Runtime_codex_turn.Native_tool_finished {observation; completion}))
         observation);
    (* Blank messages still close their stream identity, even though they
       cannot become the turn's final/fallback answer. *)
    let* message = Runtime_codex_item.agent_message_content_of_item ~stage item in
    let* () = match message with
      | None -> Ok ()
      | Some { Runtime_codex_item.message_id = item_id; message_text = text; declared_phase = _ } ->
          let key = match item_id with Some _ -> item_id | None -> streamed_texts.current_item in
          let prefix, source = match Hashtbl.find_opt streamed_texts.buffers key with
            | Some buffer -> Buffer.contents buffer, Runtime_codex_turn.Item_content
            | None ->
                (* A wire delta may omit itemId; the completed item supplies
                   it. Consume that unnamed prefix once at this boundary. *)
                (match Hashtbl.find_opt streamed_texts.buffers None with
                 | Some buffer ->
                     Hashtbl.remove streamed_texts.buffers None;
                     Buffer.contents buffer, Runtime_codex_turn.Adopted_anonymous_content
                 | None -> "", Runtime_codex_turn.Item_content) in
          if String.starts_with ~prefix text then begin
            let delta = String.sub text (String.length prefix)
                (String.length text - String.length prefix) in
            let already_completed = match key with
              | Some id -> Hashtbl.mem streamed_texts.completed_texts id
              | None -> false in
            let* () = if already_completed && delta <> "" then
              Runtime_codex_error.protocol_error stage "completed text changed after its content boundary"
              else Ok () in
            if delta <> "" then Runtime_codex_turn.emit_stream_event on_stream_event (Runtime_codex_turn.Text_delta {item_id; delta});
            if not already_completed then begin
              Option.iter (fun id -> Hashtbl.replace streamed_texts.completed_texts id ()) key;
              Runtime_codex_turn.emit_stream_event on_stream_event (Runtime_codex_turn.Text_completed {item_id=key; source})
            end;
            if streamed_texts.current_item = key then streamed_texts.current_item <- None;
            (match key with
             | None -> Hashtbl.remove streamed_texts.buffers None
             | Some _ ->
                 let buffer = Buffer.create (String.length text) in
                 Buffer.add_string buffer text;
                 Hashtbl.replace streamed_texts.buffers key buffer);
            Ok ()
          end else Runtime_codex_error.protocol_error stage "completed agent message conflicts with streamed text"
    in
    (* A completed blank message is valid transport evidence, not visible
       progress. Keep it separate from deltas and final-answer selection so
       ordinary Keeper acceptance rejects the turn without discarding its
       resumable provider session. *)
    if Option.is_some message then begin
      streamed_texts.assistant_message_completed <- true;
      streamed_texts.unfinished_messages <- []
    end;
    let message = match message with
      | Some { Runtime_codex_item.message_text; _ } when String.trim message_text = "" -> None
      | _ -> message in
    let seen_final, seen_fallback =
      match message with
      | Some { declared_phase; message_text; Runtime_codex_item.message_id = _ } ->
        (match Runtime_codex_item.reply_candidacy declared_phase with
         | Runtime_codex_item.Final_reply -> Some message_text, seen_fallback
         | Runtime_codex_item.Fallback_reply -> seen_final, Some message_text
         | Runtime_codex_item.Not_a_reply -> seen_final, seen_fallback)
      | None -> seen_final, seen_fallback
    in
    await_turn_terminal
      io ~terminal_tools_closed
      ~tools
      ~tool_call_count ~tool_effect_attempted ~model_context_window
      ~thread_id
      ~turn_id
      ~model
      ~seen_final
      ~seen_fallback
      ~seen_usage
      ~streamed_texts ~on_stream_event
  | Runtime_codex_wire.Notification { method_ = "error"; params } ->
    (* willRetry:true is a progress signal — the app-server itself is retrying
       upstream, so the turn is alive. Counting these and failing the turn at a
       cap, under one upstream degradation window, drove three keepers into
       Recovery_required twice in two hours. Codex owns its reconnects;
       willRetry:false carries the provider's terminal error. *)
    let stage = "error notification" in
    let* fields = assoc_at stage params in
    let* will_retry = required_bool stage "willRetry" fields in
    if will_retry
    then
      await_turn_terminal
        io ~terminal_tools_closed
        ~tools
        ~tool_call_count ~tool_effect_attempted ~model_context_window
        ~thread_id
        ~turn_id
        ~model
        ~seen_final
        ~seen_fallback
        ~seen_usage
        ~streamed_texts ~on_stream_event
    else
      let* error_json = required_member stage "error" fields in
      let* error_fields = assoc_at stage error_json in
      let* message = required_string stage "message" error_fields in
      Error
        (turn_error_of_fields
           ~tool_effect_attempted:!tool_effect_attempted
           ~response_emitted:(response_emitted_of ~seen_final streamed_texts)
           ~message
           error_fields)
  | Runtime_codex_wire.Notification { method_ = "turn/completed"; params } ->
    let* text =
      terminal_result
        ~thread_id
        ~turn_id
        ~seen_final
        ~seen_fallback
        ~streamed_texts
        ~on_stream_event
        ~tool_calls_observed:(!tool_call_count > 0)
        ~tool_effect_attempted:!tool_effect_attempted
        params
    in
    Ok (text, seen_usage)
  | Runtime_codex_wire.Notification { method_ = "thread/tokenUsage/updated"; params } ->
    let* frame = token_usage_notification ~thread_id ~turn_id params in
    (* A frame is not one response. Codex core sends it after a response and
       again on a rate-limit update, a usage-limit refusal, a compaction or a
       retried request, carrying the unchanged [last] (rust-v0.156.1;
       measured 2026-09-25: 211 repeats in 11,815 Keeper frames). [total] is
       the thread's running count, so a repeat reports the same count and
       adds nothing to a spend resolved from it. That count is reported
       here, where it is read, so a turn that later fails still leaves what
       it spent. [seen_usage] folds the turn's frames: the newest [last]
       for the turn result's context occupancy, [total] for its spend. *)
    let frame =
      Option.map
        (fun (last, thread_total, window) ->
           Option.iter (fun window -> model_context_window := Some window) window;
           Runtime_codex_turn.frame_usage_of_breakdowns ~last ~thread_total)
        frame
    in
    Option.iter
      (fun frame ->
         Runtime_codex_turn.emit_stream_event on_stream_event (Runtime_codex_turn.Usage_reported { thread_id; turn_id; model; frame }))
      frame;
    let seen_usage =
      match frame with
      | Some frame -> Some (Runtime_codex_turn.fold_turn_usage seen_usage frame)
      | None -> seen_usage
    in
    await_turn_terminal
      io ~terminal_tools_closed
      ~tools
      ~tool_call_count ~tool_effect_attempted ~model_context_window
      ~thread_id
      ~turn_id
      ~model
      ~seen_final
      ~seen_fallback
      ~seen_usage
      ~streamed_texts ~on_stream_event
  (* Account-wide usage windows, for the operator projection only. An update
     this client cannot read is logged and does not fail the turn. *)
  | Runtime_codex_wire.Notification { method_ = "account/rateLimits/updated"; params } ->
    (match Runtime_provider_usage_window.decode_codex_rate_limits_updated params with
     | Ok { Runtime_provider_usage_window.windows = []; _ } -> ()
     | Ok report -> Runtime_codex_turn.emit_stream_event on_stream_event (Runtime_codex_turn.Usage_windows_reported report)
     | Error error ->
       Log.Runtime_agent.warn
         "Codex app-server rate-limit update not read: %s"
         (Runtime_provider_usage_window.decode_error_to_string error));
    await_turn_terminal
      io ~terminal_tools_closed
      ~tools
      ~tool_call_count ~tool_effect_attempted ~model_context_window
      ~thread_id
      ~turn_id
      ~model
      ~seen_final
      ~seen_fallback
      ~seen_usage
      ~streamed_texts ~on_stream_event
  (* App-server progress and account notifications are observational. Protocol
     evolution must not turn them into a computation failure. *)
  | Runtime_codex_wire.Notification _ ->
    await_turn_terminal
      io ~terminal_tools_closed
      ~tools
      ~tool_call_count ~tool_effect_attempted ~model_context_window
      ~thread_id
      ~turn_id
      ~model
      ~seen_final
      ~seen_fallback
      ~seen_usage
      ~streamed_texts ~on_stream_event
;;
