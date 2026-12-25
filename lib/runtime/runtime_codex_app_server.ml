open Runtime_codex_error.Shared_json
open Result.Syntax

(** Native Codex app-server single-turn execution.

    The official CLI owns credential selection and provider routing. MASC
    preserves supported authentication inputs and parses the reported auth mode
    before starting a thread; configured provider auth is verified by the turn. *)
let approval_policy = "never"

(* [thread/start]'s request and response both have this field. In a request it
   asks for a thread that holds the caller's dynamic tools and nothing else:
   no built-in tool, MCP server, hook, skill or AGENTS.md. The response has it
   as [true] only when Codex applied that. codex-cli 0.179.0 is the first with
   it, and an older one ignores the field in the request, so the response is
   what says the tools are off. *)
let isolated_thread_field = "isolatedDynamicTools"

let parse_thread_response ~stage ~isolated result =
  let* fields = assoc_at stage result in
  let* () =
    match isolated, List.assoc_opt isolated_thread_field fields with
    | false, _ | true, Some (`Bool true) -> Ok ()
    | true, (Some _ | None) -> Error Runtime_codex_error.Thread_not_isolated
  in
  let* thread_json = required_member stage "thread" fields in
  let* thread_fields = assoc_at stage thread_json in
  let* thread_id = required_string stage "id" thread_fields in
  let* model = required_string stage "model" fields in
  Ok (thread_id, model)
;;

let parse_turn_start result =
  let stage = "turn/start" in
  let* fields = assoc_at stage result in
  let* turn_json = required_member stage "turn" fields in
  let* turn_fields = assoc_at stage turn_json in
  required_string stage "id" turn_fields
;;

(* The app-server README is explicit: the [image] input variant takes an inline
   data URL and rejects remote HTTP(S) URLs, so the payload is inlined here
   rather than handed over as a link the server would refuse. *)
let image_input_item (image : Runtime_codex_turn.image_input) =
  `Assoc
    [ "type", `String "image"
    ; ( "url"
      , `String
          (Printf.sprintf "data:%s;base64,%s" image.Runtime_codex_turn.media_type image.Runtime_codex_turn.base64_data) )
    ]
;;

let optional_field name = function
  | None -> []
  | Some value -> [ name, `String value ]
;;

let history_item (message : Runtime_codex_turn.history_message) =
  let role, content_type =
    match message.Runtime_codex_turn.role with
    | Runtime_codex_turn.User -> "user", "input_text"
    | Runtime_codex_turn.Assistant -> "assistant", "output_text"
    | Runtime_codex_turn.Developer -> "developer", "input_text"
  in
  `Assoc
    [ "type", `String "message"
    ; "role", `String role
    ; ( "content"
      , `List
          [ `Assoc
              [ "type", `String content_type
              ; "text", `String message.Runtime_codex_turn.text
              ]
          ] )
    ]
;;

type model_refusal = Selection_unavailable | Turn_rerouted

(* Notifications can precede the response that assigns the turn ID.
   Track only IDs on this thread. A turn without an acknowledgement cannot
   disprove that an observed reroute was its own. Never forward the reason,
   the alternate model or the answer as a vote. *)
let await_selected_turn io ~thread_id ~turn_request_id ~on_model_refusal =
  let start io =
    let* turn = Runtime_codex_wire.await_response io ~id:turn_request_id ~method_:"turn/start" in
    parse_turn_start turn
  in
  match on_model_refusal with
  | None ->
    let* turn_id = start io in
    Ok (turn_id, io)
  | Some notify ->
    let module Ids = Set.Make (String) in
    let pending = ref Ids.empty in
    let refused = ref false in
    let refuse () =
      if not !refused then (refused := true; notify Turn_rerouted)
    in
    let rerouted () =
      refuse ();
      Runtime_codex_error.protocol_error "model/rerouted" "the selected turn cannot supply this review"
    in
    let watch observe =
      let receive () =
        let* message = match io.Runtime_codex_wire.receive () with
          | Error (Runtime_codex_error.Protocol_error { stage = "model/rerouted"; _ }) -> rerouted ()
          | (Ok _ | Error
             ( Runtime_codex_error.Invalid_config _ | Runtime_codex_error.Spawn_refused _ | Runtime_codex_error.Reasoning_effort_admission_failed _
             | Runtime_codex_error.Thread_not_isolated | Runtime_codex_error.Turn_input_write_failed _ | Runtime_codex_error.Protocol_error _
             | Runtime_codex_error.Rpc_error _ | Runtime_codex_error.Account_read_failed _ | Runtime_codex_error.Subscription_required _
             | Runtime_codex_error.Unsupported_server_request _ | Runtime_codex_error.Context_window_exceeded _ | Runtime_codex_error.Turn_failed _
             | Runtime_codex_error.Stopped_by_host _ | Runtime_codex_error.Turn_interrupted | Runtime_codex_error.Runtime_shutting_down
             | Runtime_codex_error.Process_exited _ | Runtime_codex_error.Timeout _ )) as result -> result
        in
        match message with
        | Runtime_codex_wire.Notification {method_ = "model/rerouted" as stage; params} ->
          let target =
            let* fields = assoc_at stage params in
            let* thread = required_string stage "threadId" fields in
            if not (String.equal thread thread_id) then Ok None
            else Result.map Option.some (required_string stage "turnId" fields)
          in
          (match target with
           | Ok None -> Ok message
           | Ok (Some id) -> let* () = observe id in Ok message
           | Error _ -> rerouted ())
        | Runtime_codex_wire.Response _ | Runtime_codex_wire.Response_error _ | Runtime_codex_wire.Server_request _ | Runtime_codex_wire.Notification _ -> Ok message
      in
      {io with Runtime_codex_wire.receive}
    in
    Fun.protect
      ~finally:(fun () -> if not (Ids.is_empty !pending) then refuse ())
      (fun () ->
        let remember id = pending := Ids.add id !pending; Ok () in
        let* turn_id = start (watch remember) in
        let matched = Ids.mem turn_id !pending in
        pending := Ids.empty;
        if matched then rerouted ()
        else
          let check id = if String.equal id turn_id then rerouted () else Ok () in
          Ok (turn_id, watch check))
;;

let run_protocol io (config : Runtime_codex_config.config) ~on_undelivered_tool_result ~on_tool_response_confirmed ~protocol_cwd ~dynamic_tools ~reasoning_effort
    ~thread ~history ~developer_context ~prompt ~images ~on_thread_ready ~on_turn_starting ~on_turn_dispatched ~on_prompt_sent
    ~on_terminal_http_failure
    ~on_turn_started ~on_stream_event ~on_reasoning_effort_resolved ~on_model_refusal =
  Runtime_codex_wire.send_control_request io ~id:1 ~method_:"initialize"
    ~params:
      (`Assoc
         [ ( "clientInfo"
           , `Assoc
               [ "name", `String (Env_config_runtime.Official_clients.client_name ())
               ; "title", `String (Env_config_runtime.Official_clients.client_title ())
               ; "version", `String Runtime_codex_wire.client_version
               ] )
         ; "capabilities", `Assoc [ "experimentalApi", `Bool true ]
         ]);
  let* initialize = Runtime_codex_wire.await_response io ~id:1 ~method_:"initialize" in
  let* user_agent = Runtime_codex_wire.parse_initialize initialize in
  Runtime_codex_wire.send_notification io "initialized";
  Runtime_codex_wire.send_control_request io ~id:2 ~method_:"account/read"
    ~params:(`Assoc [ "refreshToken", `Bool false ]);
  let* account =
    (* Exhaustive by name, not by a catch-all: a future error variant has
       to say here whether it already means this stage. *)
    Result.map_error
      (function
        | Runtime_codex_error.Rpc_error { code; message; data } ->
            Runtime_codex_error.Account_read_failed { code; message; data }
        | ( Runtime_codex_error.Invalid_config _ | Runtime_codex_error.Spawn_refused _
          | Runtime_codex_error.Reasoning_effort_admission_failed _ | Runtime_codex_error.Account_read_failed _
          | Runtime_codex_error.Thread_not_isolated
          | Runtime_codex_error.Turn_input_write_failed _ | Runtime_codex_error.Protocol_error _
          | Runtime_codex_error.Subscription_required _ | Runtime_codex_error.Unsupported_server_request _
          | Runtime_codex_error.Context_window_exceeded _ | Runtime_codex_error.Turn_failed _
          | Runtime_codex_error.Stopped_by_host _ | Runtime_codex_error.Turn_interrupted | Runtime_codex_error.Runtime_shutting_down
          | Runtime_codex_error.Process_exited _ | Runtime_codex_error.Timeout _ ) as other -> other)
      (Runtime_codex_wire.await_response io ~id:2 ~method_:"account/read")
  in
  let* subscription = Runtime_codex_account_probe.parse_subscription account in
  let* permissions_profile =
    Runtime_codex_sandbox.permissions_profile_of_posture ~full_shell_boundary:config.Runtime_codex_config.full_shell_boundary
      config.Runtime_codex_config.native
  in
  let first_free_request_id = 4 in
  let requested = reasoning_effort in
  let admission ~model f =
    (try
       f ()
     with Idle_timeout seconds ->
       Error (Runtime_codex_error.Timeout (Runtime_timeout_payload.of_codex ~seconds ~turn_accepted:false)))
    |> Result.map_error (function
      | (Runtime_codex_error.Runtime_shutting_down | Runtime_codex_error.Turn_interrupted | Runtime_codex_error.Stopped_by_host _) as stop -> stop
      | (Runtime_codex_error.Invalid_config _ | Runtime_codex_error.Spawn_refused _ | Runtime_codex_error.Reasoning_effort_admission_failed _ | Runtime_codex_error.Thread_not_isolated | Runtime_codex_error.Turn_input_write_failed _ | Runtime_codex_error.Protocol_error _ | Runtime_codex_error.Rpc_error _ | Runtime_codex_error.Account_read_failed _ | Runtime_codex_error.Subscription_required _ | Runtime_codex_error.Unsupported_server_request _ | Runtime_codex_error.Context_window_exceeded _ | Runtime_codex_error.Turn_failed _ | Runtime_codex_error.Process_exited _ | Runtime_codex_error.Timeout _) as error -> Runtime_codex_error.Reasoning_effort_admission_failed {model;detail=Runtime_codex_error.error_to_string error}) in
  (* Guarded votes have a fixed API model. The advertised row's [id] can
     name a different [model], and without an effort request the thread
     reply is our first observation of what the client selected. *)
  let require_model stage observed =
    match on_model_refusal, config.Runtime_codex_config.model, observed with
    | None, _, _ -> Ok ()
    | Some _, Some expected, Some actual when String.equal expected actual -> Ok ()
    | Some notify, _, _ ->
      notify Selection_unavailable;
      Runtime_codex_error.protocol_error stage "the client did not select the required model"
  in
  (* New persistent threads are created only after explicit effort is admitted.
     Pin the advertised default when no model was configured, so thread/start
     and the admitted account metadata name the same model. Resume creates no
     new thread and still admits against the model returned by thread/resume. *)
  let* start_admission = match thread, requested with
    | (Runtime_codex_config.Ephemeral | Runtime_codex_config.Persistent Runtime_codex_config.Start), Some effort ->
        admission ~model:(Option.value ~default:"<account default>" config.Runtime_codex_config.model) (fun () ->
          let* rows, next_request_id =
            Runtime_codex_account_probe.read_model_pages io ~request_id:first_free_request_id in
          let selected = List.filter (fun row -> match config.Runtime_codex_config.model with
            | Some model -> String.equal row.Runtime_codex_account_probe.model model || String.equal row.Runtime_codex_account_probe.id model
            | None -> row.Runtime_codex_account_probe.is_default) rows in
          let* row = match selected with
            | [row] ->
              let* () = require_model "model/list" (Some row.Runtime_codex_account_probe.model) in
              Ok row
            | [] ->
              let* () = require_model "model/list" None in
              Runtime_codex_error.protocol_error "model/list" "selected model has no unique advertised reasoning metadata"
            | _ :: _ -> Runtime_codex_error.protocol_error "model/list" "selected model has no unique advertised reasoning metadata" in
          let* effective = Runtime_codex_account_probe.resolve_reasoning_effort row effort in
          Ok (Some (row.Runtime_codex_account_probe.model, effective, next_request_id)))
    | (Runtime_codex_config.Ephemeral | Runtime_codex_config.Persistent Runtime_codex_config.Start), None | Runtime_codex_config.Persistent (Runtime_codex_config.Resume _), _ -> Ok None in
  let selected_model = match start_admission with
    | Some (model,_,_) -> Some model | None -> config.Runtime_codex_config.model in
  let isolated =
    match config.Runtime_codex_config.native with
    | Runtime_native_tools.Native_none -> true
    | Runtime_native_tools.Native_read | Runtime_native_tools.Native_full -> false
  in
  let instruction_fields =
    if isolated
    then
      (* Codex refuses an isolated thread that does not state both. The base
         instructions are the ones Codex would otherwise write itself. *)
      [ "baseInstructions", `String (Option.value ~default:"" config.Runtime_codex_config.developer_instructions)
      ; "developerInstructions", `String ""
      ]
    else optional_field "developerInstructions" config.Runtime_codex_config.developer_instructions
  in
  let tool_fields =
    match dynamic_tools with
    | [] -> []
    | tools -> [ "dynamicTools", `List (List.map (Runtime_codex_tool_calls.dynamic_tool_spec ~isolated) tools) ]
  in
  let thread_request, thread_fields, resumed =
    match thread with
    | Runtime_codex_config.Ephemeral | Runtime_codex_config.Persistent Runtime_codex_config.Start ->
      ( Runtime_codex_wire.Start_thread
      , ([ "cwd", `String protocol_cwd
         ; "approvalPolicy", `String approval_policy
         ; "permissions", `String permissions_profile
         ; "ephemeral", `Bool (Runtime_codex_config.thread_is_ephemeral thread)
         ]
         (* No execution environment: an isolated thread is refused with one. *)
         @ (if isolated
            then [ isolated_thread_field, `Bool true; "environments", `List [] ]
            else [])
         @ optional_field "model" selected_model
         @ instruction_fields
         @ tool_fields)
      , false )
    | Runtime_codex_config.Persistent (Runtime_codex_config.Resume { thread_id }) ->
      ( Runtime_codex_wire.Resume_thread
      (* [excludeTurns]: the reply is read for the thread id and the model only
         (parse_thread_response). Without it Codex returns every past turn in
         [thread.turns], and a long thread's reply outgrew the 8 MiB line limit
         (masc-pro-builder, 2026-09-20 13:11Z: Buffer_limit_exceeded on
         resume); the next turn started a fresh thread. The flag changes the
         reply, not the history the model sees. *)
      , [ "threadId", `String thread_id
        ; "cwd", `String protocol_cwd
        ; "approvalPolicy", `String approval_policy
        ; "permissions", `String permissions_profile
        ; "excludeTurns", `Bool true
        ]
        @ optional_field "model" selected_model
        @ instruction_fields
        @ tool_fields
      , true )
  in
  let thread_method = Runtime_codex_wire.context_submission_method_label (Runtime_codex_wire.context_request_method thread_request) in
  Runtime_codex_wire.send_context_request io thread_request ~id:3 ~params:(`Assoc thread_fields);
  let* thread_reply = Runtime_codex_wire.await_response io ~id:3 ~method_:thread_method in
  let* thread_id, model = parse_thread_response ~stage:thread_method ~isolated thread_reply in
  let* () =
    match thread with
    | Runtime_codex_config.Ephemeral | Runtime_codex_config.Persistent Runtime_codex_config.Start -> Ok ()
    | Runtime_codex_config.Persistent (Runtime_codex_config.Resume { thread_id = expected }) when String.equal expected thread_id -> Ok ()
    | Runtime_codex_config.Persistent (Runtime_codex_config.Resume { thread_id = expected }) ->
      Runtime_codex_error.protocol_error
        thread_method
        (Printf.sprintf
           "resumed thread id mismatch: requested %S but server returned %S"
           expected
           thread_id)
  in
  (* Record the returned thread before checking server adherence to the
     admitted model or injecting history. Unexpected post-create failures
     must leave a thread identity for protocol recovery. *)
  let* () =
    invoke_state_callback ~stage:"thread ready callback" (fun () ->
      on_thread_ready ~thread_id)
  in
  let* () = require_model thread_method (Some model) in
  let* reasoning_effort, next_request_id = match start_admission with
    | Some (admitted_model,effective,next_request_id) when String.equal admitted_model model ->
        Ok (Some effective,next_request_id)
    | Some _ -> Runtime_codex_error.protocol_error thread_method "created thread model differs from admitted account model"
    | None ->
      admission ~model (fun () ->
        Runtime_codex_account_probe.admit_reasoning_effort io ~model ~requested ~request_id:first_free_request_id) in
  let* () = invoke_state_callback ~stage:"reasoning effort callback" (fun () ->
    on_reasoning_effort_resolved ~model ~requested ~effective:reasoning_effort;
    Ok ()) in
  let messages_to_inject =
    (match thread with Runtime_codex_config.Ephemeral | Runtime_codex_config.Persistent Runtime_codex_config.Start -> history | Runtime_codex_config.Persistent (Runtime_codex_config.Resume _) -> [])
    @ List.map (fun text -> { Runtime_codex_turn.role = Runtime_codex_turn.Developer; text }) developer_context
  in
  let turn_request_id =
    match messages_to_inject with
    | [] -> Ok next_request_id
    | messages ->
      Runtime_codex_wire.send_context_request io Runtime_codex_wire.Inject_items ~id:next_request_id
        ~params:
          (`Assoc
             [ "threadId", `String thread_id
             ; "items", `List (List.map history_item messages)
             ]);
      let* _ = Runtime_codex_wire.await_response io ~id:next_request_id ~method_:"thread/inject_items" in
      Ok (next_request_id + 1)
  in
  let* turn_request_id = turn_request_id in
  let* () =
    invoke_state_callback ~stage:"turn starting callback" (fun () ->
      on_turn_starting ~thread_id)
  in
  let writing = ref false in
  let* () =
    try
      Runtime_codex_wire.send_context_request io Runtime_codex_wire.Start_turn ~id:turn_request_id
        ~on_write_start:(fun () -> writing := true)
        ~params:
          (`Assoc
             ([ "threadId", `String thread_id
              ; ( "input"
                , `List
                    (List.map image_input_item images
                     @ [ `Assoc [ "type", `String "text"; "text", `String prompt ] ]) )
              ]
              @ optional_field
                  "effort"
                  (Option.map Llm_provider.Reasoning_effort.to_string reasoning_effort)
              @ (match config.Runtime_codex_config.output_schema with
                 | None -> []
                 (* v2 TurnStartParams.outputSchema: "Optional JSON Schema used to
                    constrain the final assistant message for this turn." There is
                    no second field to read -- the schema
                    binds the message itself, so the existing text path already
                    carries the constrained answer. *)
                 | Some schema -> [ "outputSchema", schema ])));
      Ok ()
    with
    | exn when Keeper_operator_interrupt.is_operator_interrupt exn -> raise exn
    | Eio.Cancel.Cancelled _ as exn -> raise exn
    (* The admission bound ran out in the wait for a worker, before any byte
       was written: the client has no turn. After the write starts its
       delivery is unknown, so the same bound ending it is a failed write. *)
    | Idle_timeout _ as exn when not !writing -> raise exn
    | Eio.Time.Timeout as exn -> raise exn
    | exn ->
      Llm_provider.Reserved_exn.reraise_if_reserved exn;
      Error (Runtime_codex_error.Turn_input_write_failed (Printexc.to_string exn))
  in
  on_turn_dispatched ();
  let* () = invoke_state_callback ~stage:"prompt sent callback" (fun () ->
    on_prompt_sent (); Ok ()) in
  (* The complete request is now outside this process, so admission ends
     here. No read after it waits under a window, the [turn/start] reply
     included. *)
  io.Runtime_codex_wire.set_receive_phase Runtime_codex_config.Turn_dispatched;
  let* turn_id, io = await_selected_turn io ~thread_id ~turn_request_id ~on_model_refusal in
  let* () =
    invoke_state_callback ~stage:"turn started callback" (fun () ->
      on_turn_started ~thread_id ~turn_id)
  in
  Runtime_codex_turn.emit_stream_event on_stream_event (Runtime_codex_turn.Turn_started { turn_id; model });
  let tool_call_count = ref 0 in
  let tool_effect_attempted = ref false in
  let model_context_window = ref None in
  let terminal_tools_closed = ref false in
  let streamed_texts =
    { Runtime_codex_turn_stream.buffers = Hashtbl.create 8
    ; reasoning_buffers = Hashtbl.create 8
    ; completed_texts = Hashtbl.create 8
    ; completed_reasoning = Hashtbl.create 8
    ; completed_reasoning_items = Hashtbl.create 8
    ; native_items = Hashtbl.create 8
    ; declared_phases = Hashtbl.create 8
    ; current_item = None
    ; unfinished_messages = []
    ; assistant_message_completed = false
    ; seen_media_item_ids = Hashtbl.create 4
    ; next_synth_media_idx = 0
    ; media_outputs_rev = []
    }
  in
  let* text, turn_usage =
    Runtime_codex_tool_calls.with_turn_dispatch io ~terminal_tools_closed
      ~tools:dynamic_tools ~tool_call_count ~tool_effect_attempted ~on_stream_event
      ~on_undelivered_tool_result ~on_tool_response_confirmed ~on_terminal_http_failure
      ~thread_id ~turn_id (fun io ->
    Runtime_codex_turn_stream.await_turn_terminal
      io ~terminal_tools_closed
      ~tools:dynamic_tools
      ~tool_call_count ~tool_effect_attempted ~model_context_window
      ~thread_id
      ~turn_id
      ~model
      ~seen_final:None
      ~seen_fallback:None
      ~seen_usage:None
      ~streamed_texts
      ~on_stream_event)
  in
  let media_outputs = List.rev streamed_texts.Runtime_codex_turn_stream.media_outputs_rev in
  Runtime_codex_turn.emit_stream_event on_stream_event (Runtime_codex_turn.Turn_finished { text });
  Ok
    { thread_id
    ; turn_id
    ; model
    ; text
    ; media_outputs
    ; Runtime_codex_turn.dynamic_tool_calls = !tool_call_count
    ; subscription
    ; user_agent
    ; resumed
    ; Runtime_codex_turn.usage = turn_usage
    ; Runtime_codex_turn.model_context_window = !model_context_window
    }
;;

let run_spawned ~on_protocol_result ~mgr ~clock ~cwd ~account ~protocol_cwd config ~on_undelivered_tool_result ~on_tool_response_confirmed ~dynamic_tools ~on_context_submission
    ~reasoning_effort ~thread ~history ~developer_context ~prompt ~images ~on_thread_ready
    ~on_turn_starting ~on_turn_dispatched ~on_prompt_sent ~on_terminal_http_failure
    ~on_turn_started ~on_stream_event
    ~on_reasoning_effort_resolved ~on_model_refusal =
  Runtime_codex_process.with_spawned_client ~on_context_submission
    ~mgr
    ~clock
    ~cwd
    ~account
    config
    (fun io ->
    let with_admission_timeout callback =
      with_idle_timeout clock config.Runtime_codex_config.admission_timeout_s callback
    in
    run_protocol
      io
      config
      ~on_undelivered_tool_result
      ~on_tool_response_confirmed
      ~protocol_cwd
      ~dynamic_tools
      ~reasoning_effort
      ~on_reasoning_effort_resolved
      ~on_model_refusal
      ~thread
      ~history
      ~developer_context
      ~prompt
      ~images
      ~on_thread_ready:(fun ~thread_id ->
        with_admission_timeout (fun () -> on_thread_ready ~thread_id))
      ~on_turn_starting:(fun ~thread_id ->
        with_admission_timeout (fun () -> on_turn_starting ~thread_id))
      ~on_turn_dispatched
      ~on_prompt_sent
      ~on_terminal_http_failure
      ~on_turn_started:(fun ~thread_id ~turn_id ->
        with_admission_timeout (fun () -> on_turn_started ~thread_id ~turn_id))
      ~on_stream_event
    |> fun result ->
      on_protocol_result result;
      result)
;;

let validate_config config ~cwd ~thread ~prompt =
  let* () = Runtime_codex_process.validate_process_config config in
  if String.trim prompt = ""
  then Error (Runtime_codex_error.Invalid_config "prompt must not be empty")
  else
    let* cwd = Runtime_codex_process.native_cwd cwd in
    match thread, config.Runtime_codex_config.native with
    | ( Runtime_codex_config.Persistent (Runtime_codex_config.Resume { thread_id })
      , ( Runtime_native_tools.Native_none | Runtime_native_tools.Native_read
        | Runtime_native_tools.Native_full ) )
      when String.equal (String.trim thread_id) "" ->
      Error (Runtime_codex_error.Invalid_config "resume thread_id must not be empty")
    (* Codex isolates a new ephemeral thread and no other. *)
    | Runtime_codex_config.Persistent (Runtime_codex_config.Start | Runtime_codex_config.Resume _), Runtime_native_tools.Native_none ->
      Error (Runtime_codex_error.Invalid_config "Codex keeps native none on an ephemeral thread only")
    | Runtime_codex_config.Ephemeral, ( Runtime_native_tools.Native_none | Runtime_native_tools.Native_read
                 | Runtime_native_tools.Native_full )
    | Runtime_codex_config.Persistent (Runtime_codex_config.Start | Runtime_codex_config.Resume _), (Runtime_native_tools.Native_read | Runtime_native_tools.Native_full)
      -> Ok cwd
;;

let validate_dynamic_tools tools =
  let seen = Hashtbl.create (List.length tools) in
  let rec loop = function
    | [] -> Ok ()
    | (tool : Runtime_codex_turn.dynamic_tool) :: rest ->
      let name = String.trim tool.Runtime_codex_turn.name in
      if name = ""
      then Error (Runtime_codex_error.Invalid_config "dynamic tool name must not be empty")
      else if Hashtbl.mem seen name
      then Error (Runtime_codex_error.Invalid_config (Printf.sprintf "duplicate dynamic tool name %S" name))
      else (
        Hashtbl.add seen name ();
        loop rest)
  in
  loop tools
;;

let validate_turn_input ~dynamic_tools ~thread ~cwd config ~prompt ~images =
  match Runtime_official_client_tool.validate_image_inputs images with
  | Error detail -> Error (Runtime_codex_error.Invalid_config detail)
  | Ok () ->
  match validate_config config ~cwd ~thread ~prompt with
  | Error _ as error -> error
  | Ok protocol_cwd ->
    (match validate_dynamic_tools dynamic_tools with
     | Error _ as error -> error
     | Ok () -> Ok protocol_cwd)
;;

let validate_turn ?(dynamic_tools = []) ~thread ~cwd config ~prompt ~images =
  validate_turn_input ~dynamic_tools ~thread ~cwd config ~prompt ~images
  |> Result.map (fun _ -> ())
;;

(* The windows belong to the account the turn runs on, whoever asked for the
   turn. *)
let recording_usage ~account on_stream_event =
  let scope =
    Runtime_quota_window.scope_of_codex_home
      (Some (Runtime_official_account.home (Runtime_account_access.account account)))
  in
  Some
    (fun event ->
      (match event with
       | Runtime_codex_turn.Usage_windows_reported report ->
         Runtime_provider_usage_window.record ~scope ~observed_at:(Time_compat.now ()) report
       | Turn_started _ | Text_delta _ | Thinking_delta _ | Text_completed _
       | Thinking_completed _ | Media_output _ | Dynamic_tool_started _
       | Dynamic_tool_finished _ | Tool_delivery_closed _ | Native_tool_started _
       | Native_tool_finished _ | Native_tool_progress _ | Compaction_observed
       | Elicitation_cancelled _ | Usage_reported _ | Turn_finished _ -> ());
      Option.iter (fun observe -> observe event) on_stream_event)
;;

let run_turn ?(on_protocol_result = ignore) ?(dynamic_tools = []) ?(on_undelivered_tool_result = fun _ -> Error "No durable owner is configured for the undelivered tool result") ?(on_tool_response_confirmed = fun ~call_id:_ -> ()) ?reasoning_effort ~thread ~mgr ~clock ~cwd
    ?(history = [])
    ?(developer_context = [])
    ?(on_context_submission = fun _ -> ())
    ?(on_prompt_sent = fun () -> ())
    ?(on_terminal_http_failure = fun ~status:_ ~received_at:_ -> ())
    ?(on_reasoning_effort_resolved = fun ~model:_ ~requested:_ ~effective:_ -> ())
    ?on_model_refusal
    ?(on_thread_ready = fun ~thread_id:_ -> Ok ())
    ?(on_turn_starting = fun ~thread_id:_ -> Ok ())
    ?(on_turn_started = fun ~thread_id:_ ~turn_id:_ -> Ok ()) ?on_stream_event
    ~account config ~prompt ~images =
  let on_stream_event = recording_usage ~account on_stream_event in
  (* A complete [turn/start] write already makes a later timeout ambiguous:
     the upstream may accept and execute it without returning an acknowledgement.
     The legacy [turn_accepted] flag is this conservative dispatch fence, not
     proof of server acceptance. Set it before any post-write observer; the
     separate [on_turn_started] callback witnesses the server's acceptance. *)
  let turn_accepted = ref false in
  let on_context_submission method_ =
    (match method_ with Runtime_codex_wire.Turn_start -> turn_accepted := true
     | Runtime_codex_wire.Thread_start | Runtime_codex_wire.Thread_resume | Runtime_codex_wire.Thread_inject_items | Runtime_codex_wire.Dynamic_tool_response -> ());
    on_context_submission method_ in
  let on_turn_started ~thread_id ~turn_id =
    turn_accepted := true;
    on_turn_started ~thread_id ~turn_id
  in
  (* Raw protocol errors cannot know whether the last complete write
     was turn/start. Both observers must apply the same replay fence. *)
  let with_dispatch = function
    | Error (Runtime_codex_error.Timeout { seconds; turn_accepted = maybe_ambiguous; _ }) ->
      (* Codex producers always set [Some]; [None] is unreachable and
         maps to [false] to keep the match total. *)
      Error
        (Runtime_codex_error.Timeout
           (Runtime_timeout_payload.of_codex
              ~seconds
              ~turn_accepted:(Option.value ~default:false maybe_ambiguous || !turn_accepted)))
    (* A client that dies during initialize, account/read or thread/start
       submitted no turn, so the next candidate may still be tried. Only
       the entry point knows which of the two happened. *)
    | Error (Runtime_codex_error.Process_exited { detail; turn_accepted = dispatch_ambiguous }) ->
      Error
        (Runtime_codex_error.Process_exited
           { detail
           ; turn_accepted = dispatch_ambiguous || !turn_accepted
           })
    | (Error (Runtime_codex_error.Turn_interrupted | (Runtime_codex_error.Runtime_shutting_down | (Runtime_codex_error.Invalid_config _ | (Runtime_codex_error.Spawn_refused _ | (Runtime_codex_error.Reasoning_effort_admission_failed _ | (Runtime_codex_error.Thread_not_isolated | (Runtime_codex_error.Account_read_failed _ | (Runtime_codex_error.Turn_input_write_failed _ | (Runtime_codex_error.Protocol_error _ | (Runtime_codex_error.Rpc_error _ | (Runtime_codex_error.Subscription_required _ | (Runtime_codex_error.Unsupported_server_request _ | (Runtime_codex_error.Context_window_exceeded _ | (Runtime_codex_error.Turn_failed _ | Runtime_codex_error.Stopped_by_host _)))))))))))))) | Ok _) as other -> other
  in
  let on_protocol_result result = on_protocol_result (with_dispatch result) in
  let result =
    (* The native tools of a turn reach what the user of
       the server process can read, and a multi-account process allows none
       (plan D3c). Judged before anything starts. The look for a person's
       folder waits for a free worker, so it has the admission bound, which
       the checks of the input found usable. *)
    match validate_turn_input ~dynamic_tools ~thread ~cwd config ~prompt ~images with
    | Error _ as error -> error
    | Ok protocol_cwd ->
    match
      with_idle_timeout clock config.Runtime_codex_config.admission_timeout_s (fun () ->
        Runtime_account_access.authorize_native_for_account account config.Runtime_codex_config.native)
    with
    | exception Idle_timeout seconds ->
      Error (Runtime_codex_error.Timeout (Runtime_timeout_payload.of_codex ~seconds ~turn_accepted:false))
    | Error refusal ->
      Error (Runtime_codex_error.Invalid_config (Runtime_account_access.native_refusal_to_string refusal))
    | Ok () ->
      (* Eight keepers starting a turn in the same second produced eight
         identical lines with nothing to tell them apart (2026-08-22
         01:36:25Z, seven within one second). The thread is the only identity
         this entry point holds before [on_thread_ready] fires. *)
      Log.Runtime_agent.info
        "Codex app-server subscription turn starting thread=%s model=%s"
        (match thread with
         | Runtime_codex_config.Ephemeral -> "ephemeral"
         | Runtime_codex_config.Persistent Runtime_codex_config.Start -> "new"
         | Runtime_codex_config.Persistent (Runtime_codex_config.Resume { thread_id }) -> thread_id)
        (match config.Runtime_codex_config.model with
         | Some model -> model
         | None -> "-");
      with_dispatch
         (try
            run_spawned
              ~on_protocol_result
              ~mgr
              ~clock
              ~cwd
              ~account
              ~protocol_cwd
              config
              ~on_undelivered_tool_result
              ~on_tool_response_confirmed
              ~dynamic_tools
              ~on_context_submission
              ~reasoning_effort
              ~on_reasoning_effort_resolved
              ~on_model_refusal
              ~thread
              ~history
              ~developer_context
              ~prompt
              ~images
              ~on_thread_ready
              ~on_turn_starting
              ~on_turn_dispatched:(fun () -> turn_accepted := true)
              ~on_prompt_sent
              ~on_terminal_http_failure
              ~on_turn_started
              ~on_stream_event
          with
          | exn when Keeper_operator_interrupt.is_operator_interrupt exn -> raise exn
          | Eio.Cancel.Cancelled _ as exn -> raise exn
          | Idle_timeout seconds ->
            Error
              (Runtime_codex_error.Timeout
                 (Runtime_timeout_payload.of_codex ~seconds ~turn_accepted:!turn_accepted))
          | Eio.Time.Timeout as exn -> raise exn
          | exn ->
            Llm_provider.Reserved_exn.reraise_if_reserved exn;
            (* Not a spawn refusal: [with_spawned_client] returns those as
               [Spawn_refused]. This exception came from a running client,
               possibly after turn/start was accepted (#28072). *)
            Error (Runtime_codex_error.Protocol_error { stage = "runtime boundary"; detail = Printexc.to_string exn }))
  in
  (match result with
   | Ok turn ->
     Log.Runtime_agent.info
       "Codex app-server subscription turn completed (thread_id=%s turn_id=%s model=%s)"
       turn.Runtime_codex_turn.thread_id
       turn.Runtime_codex_turn.turn_id
       turn.Runtime_codex_turn.model
   | Error (Runtime_codex_error.Stopped_by_host stop as stopped)
     when not (Runtime_official_client_tool.host_stop_failed stop) ->
     (* The Keeper settles this stop as a completed or yielded turn
        ({!Keeper_official_client_host}). Logged as a failure it made 123
        WARN lines on 2026-09-29 for turns that ended as designed. *)
     Log.Runtime_agent.info
       "Codex app-server turn stopped by host: %s"
       (Runtime_codex_error.error_to_string stopped)
   | Error
       (( Runtime_codex_error.Invalid_config _ | Runtime_codex_error.Spawn_refused _ | Runtime_codex_error.Reasoning_effort_admission_failed _
        | Runtime_codex_error.Thread_not_isolated
        | Runtime_codex_error.Account_read_failed _
        | Runtime_codex_error.Turn_input_write_failed _ | Runtime_codex_error.Protocol_error _ | Runtime_codex_error.Rpc_error _
        | Runtime_codex_error.Subscription_required _ | Runtime_codex_error.Unsupported_server_request _
        | Runtime_codex_error.Context_window_exceeded _ | Runtime_codex_error.Turn_failed _ | Runtime_codex_error.Stopped_by_host _
        | Runtime_codex_error.Turn_interrupted | Runtime_codex_error.Runtime_shutting_down | Runtime_codex_error.Process_exited _ | Runtime_codex_error.Timeout _ ) as error) ->
     Log.Runtime_agent.warn
       "Codex app-server subscription turn failed (kind=%s): %s"
       (Runtime_codex_error.error_kind error)
       (Runtime_codex_error.error_to_string error));
  result
;;
