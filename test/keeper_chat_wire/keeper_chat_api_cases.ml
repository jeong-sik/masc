(* Inputs to the current producers. The checked-in fixture records their
   output before the server switches to the ATD codecs. *)

open Masc

module Events = Keeper_chat_events
module Operation_id = Keeper_owner.Chat_operation.Operation_id

let or_fail = function
  | Ok value -> value
  | Error detail -> failwith detail
;;

let write path contents =
  Fs_compat.mkdir_p (Filename.dirname path);
  Out_channel.with_open_bin path (fun oc -> output_string oc contents)
;;

let keeper_name = "wire-fixture"
let timestamp = Agui_frame_cases.timestamp

let history_pages config attachment =
  let chat_dir = Filename.concat
      (Common.masc_dir_from_base_path ~base_path:config.Workspace.base_path)
      "keeper_chat"
  in
  let attachment_url = Attachment_store.url_of_id attachment.Attachment_store.id in
  let rows =
    [ `Assoc
        [ "id", `String "history-user"
        ; "role", `String "user"
        ; "content", `String "차트를 보여 줘"
        ; "ts", `Float timestamp
        ; "speaker_id", `String "speaker-1"
        ; "speaker_name", `String "민지"
        ; "speaker_authority", `String "external"
        ; "surface", `Assoc [ "kind", `String "gate"; "label", `String "copilot"; "address", `Assoc [] ]
        ; "conversation_id", `String "conversation-1"
        ; "external_message_id", `String "message-1"
        ; "workspace_id", `String "workspace-1"
        ; "delivery_key", `Assoc [ "kind", `String "operation"; "operation_id", `String "request-1" ]
        ; "transcript_slot", `Assoc [ "kind", `String "accepted_user" ]
        ]
    ; `Assoc
        [ "id", `String "history-assistant"
        ; "role", `String "assistant"
        ; "content", `String ("Here is the chart: " ^ attachment_url)
        ; "ts", `Float (timestamp +. 1.)
        ; "blocks",
          Keeper_chat_blocks.blocks_to_yojson
            [ Text { html = "Here is the chart." }
            ; Image { src = attachment_url; cap = None; mime_type = None }
            ]
        ; "turn_ref", `String "trace-wire-fixture#1"
        ]
    ; `Assoc
        [ "id", `String "history-failure"
        ; "role", `String "request_failure"
        ; "content", `String "The request did not start."
        ; "ts", `Float (timestamp +. 2.)
        ; "failure_kind", `String "not_started"
        ]
    ]
  in
  let write_rows name rows =
    let path = Filename.concat chat_dir (name ^ ".jsonl") in
    write path (String.concat "\n" (List.map Yojson.Safe.to_string rows) ^ "\n")
  in
  write_rows keeper_name rows;
  let page ?max_total name cursor =
    Server_dashboard_http_keeper_chat_history.keeper_chat_history_page_json
      ~broadcasts:Server_dashboard_http_keeper_chat_history.Broadcasts_shown
      ?max_total config name ~cursor
    |> Result.map_error Keeper_chat_history_page.error_to_string
    |> or_fail
  in
  let with_more = page ~max_total:1 keeper_name None |> Yojson.Safe.Util.to_assoc in
  let cursor =
    List.assoc "next_cursor" with_more
    |> Yojson.Safe.Util.to_string
    |> Keeper_chat_history_page.cursor_of_string
    |> Result.map_error Keeper_chat_history_page.error_to_string
    |> or_fail
  in
  let terminal = page ~max_total:2 keeper_name (Some cursor) in
  (* The cursor embeds filesystem identity. Read it back before freezing
     the rest of the page with a stable opaque value for clients. *)
  let with_more =
    List.map
      (fun (key, value) ->
        key, (if String.equal key "next_cursor" then `String "opaque-cursor" else value))
      with_more
  in
  let details_name = "wire-history-details" in
  write_rows details_name
    [ `Assoc
        [ "id", `String "history-tool"
        ; "role", `String "tool"
        ; "content", `String "{}"
        ; "ts", `Float timestamp
        ; "tool_call_id", `String "tool-call-1"
        ; "tool_call_name", `String "Read"
        ; "execution_id", `String "exec-1"
        ]
    ; `Assoc
        [ "id", `String "history-voice"
        ; "role", `String "assistant"
        ; "content", `String "A spoken response."
        ; "ts", `Float (timestamp +. 1.)
        ; "audio",
          `Assoc
            [ "token", `String "voice-token"
            ; "mime", `String "audio/mpeg"
            ; "message_text", `String "A spoken response."
            ; "duration_sec", `Float 1.25
            ]
        ]
    ; `Assoc
        [ "id", `String "history-approval"
        ; "role", `String "system"
        ; "content", `String "Tool use approved."
        ; "ts", `Float (timestamp +. 2.)
        ; "approval_lifecycle",
          `Assoc
            [ "approval_id", `String "appr-fixture"
            ; "phase", `String "resolved_approved"
            ; "tool_name", `String "Read"
            ]
        ]
    ];
  `Assoc
    [ "terminal", terminal
    ; "with_more", `Assoc with_more
    ; "complete", page keeper_name None
    ; "message_details", page details_name None
    ]
;;

let attachment store ?filename ~origin bytes =
  Attachment_store.put ~now:timestamp ?filename ~origin ~created_by:"fixture"
    ~retention:Durable store ~bytes
  |> Result.map_error Attachment_store.put_error_to_string
  |> or_fail
;;

let fixture_image store =
  let png = Rgb_png.encode ~width:2 ~height:2 ~rgb:(String.make 12 '\x80') |> or_fail in
  attachment store ~filename:"chart.png" ~origin:User_upload png
;;

let with_fixture_base f =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  Custom_name_cases.with_base_path (f env)
;;

let custom_value ~base_path name event =
  let values =
    Custom_name_cases.project ~base_path (Custom_name_cases.in_turn [ event ])
    |> List.filter_map Custom_name_cases.custom_of
    |> List.filter_map (fun custom ->
         if custom.Keeper_chat_wire.Keeper_chat_wire_t.name = name
         then Some custom.value
         else None)
  in
  match values with
  | [ value ] -> value
  | _ -> failwith "expected one CUSTOM value from the journal projection"
;;

let roster_rows ~sw ~clock config =
  let base_path = config.Workspace.base_path in
  let runtime_id = "wire_fixture_provider.wire_fixture_model" in
  let runtime_path = Filename.concat base_path "runtime.toml" in
  write runtime_path
    {|
[runtime]
default = "main"

[providers.wire_fixture_provider]
display-name = "Fixture Provider"
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:1"
max-concurrent = 1

[runtime.orders.main]
steps = [{ service = "wire_fixture_provider", model = "wire_fixture_model" }]

[runtime.services.wire_fixture_provider.models.wire_fixture_model]
max-context = 8192
tools-support = true
streaming = true
|};
  or_fail (Runtime.init_default ~config_path:runtime_path);
  let profile_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  write (Filename.concat profile_dir (keeper_name ^ ".toml"))
    {|[keeper]
sandbox_profile = "docker"
sandbox_image = "base"
activation_mode = "on_demand"
instructions = "Wire fixture"
|};
  let meta =
    Masc_test_deps.meta_of_json_fixture (`Assoc [ "name", `String keeper_name ]) |> or_fail
  in
  Keeper_meta_store.replace_snapshot config meta |> or_fail;
  let row () =
    Keeper_tool_surface_ops.keeper_list_row_json_of_shape
      ~shape:Roster_row ~runtime_class:"keeper" config keeper_name
    |> Option.get
  in
  let serving = row () in
  let scope = Runtime.quota_scope_of_runtime_id runtime_id |> Option.get in
  (* A stated release time is kept as-is by the roster producer. *)
  Runtime_quota_window.note_exhausted ~scope ~source:Provider_quota_refused
    ~resets_at:4_102_444_800.;
  let resting = row () in
  let broken_name = "wire-broken" in
  let broken_meta =
    Masc_test_deps.meta_of_json_fixture (`Assoc [ "name", `String broken_name ]) |> or_fail
  in
  Keeper_meta_store.replace_snapshot config broken_meta |> or_fail;
  write (Filename.concat profile_dir (broken_name ^ ".toml"))
    "[keeper]\nname = \"does-not-match-file\"\n";
  let context : _ Keeper_tool_surface.context =
    { config
    ; agent_name = "wire-fixture-reader"
    ; sw
    ; clock
    ; proc_mgr = None
    ; net = None
    ; publication_recovery_provider = Keeper_publication_recovery_availability.non_runtime_provider
    }
  in
  let items =
    match Keeper_tool_surface.dispatch ~keeper_caller:Keeper_access.Operator_keeper_turn context ~name:"masc_keeper_list"
            ~args:(`Assoc [ "detailed", `Bool false ]) with
    | Some (Tool_result.Completed { data; _ }) -> Yojson.Safe.Util.member "items" data
    | Some (Tool_result.Deferred _ | Tool_result.Failed _) | None ->
      failwith "expected the non-detailed Keeper roster"
  in
  (* Diagnostics keep the path of the broken profile. Replace only the
     temporary workspace root so subsequent captures are comparable. *)
  let rec normalize_path = function
    | `String value -> `String (String_util.replace_substring ~needle:base_path ~by:"<workspace>" value)
    | `Assoc fields -> `Assoc (List.map (fun (key, value) -> key, normalize_path value) fields)
    | `List values -> `List (List.map normalize_path values)
    | value -> value
  in
  `Assoc [ "serving", serving; "resting", resting ], normalize_path items
;;

let responses () =
  with_fixture_base (fun env base_path ->
    Eio.Switch.run @@ fun sw ->
    let config = Workspace.default_config base_path in
    let store = Attachment_store.create ~base_path in
    let image = fixture_image store in
    let audio =
      attachment store ~origin:User_upload "RIFF\x24\x00\x00\x00WAVEfmt \x10\x00\x00\x00"
    in
    let absent_id = Attachment_store.id_prefix ^ String.make 64 'a' in
    let stored =
      custom_value ~base_path Keeper_attachment
        (Events.Attachment_emitted
           { attachment_id = image.sha256
           ; role = Attachment_tool None
           ; tool_call_id = Some "tool-call-1"
           ; caption = Some "Chart"
           })
    in
    let fallback =
      custom_value ~base_path Keeper_attachment
        (Events.Agent_core_media_delta
           { index = 2
           ; media_type = "image/png"
           ; source_type = Agent_core.Types.Base64_kind
           ; media_ref = Attachment_store.url_of_id absent_id
           ; response = { response_generation = 1; response_scope = 3 }
           })
    in
    let failure =
      custom_value ~base_path Keeper_turn_failed
        (Events.event_error "provider refused")
    in
    let roster_rows, roster_mixed_items = roster_rows ~sw ~clock:(Eio.Stdenv.clock env) config in
    [ "history_pages", history_pages config image
    ; "attachment_meta",
      `Assoc [ "image", Attachment_store.meta_to_wire_json image
             ; "audio", Attachment_store.meta_to_wire_json audio
             ]
    ; "keeper_roster_rows", roster_rows
    ; "keeper_roster_mixed_items", roster_mixed_items
    ; "keeper_attachment", `Assoc [ "stored", stored; "fallback", fallback ]
    ; "keeper_turn_failed", `Assoc [ "error", failure ]
    ])
;;

let admission_json : Server_keeper_chat_request.admission_intent -> Yojson.Safe.t = function
  | Queue_only -> `Null
  | Interactive { control_token; target } ->
    let turn, operation =
      match target with
      | None -> `Null, `Null
      | Some (Keeper_owner_registry.Observed_turn_token token) ->
        `String (Keeper_interrupt_token.to_string token), `Null
      | Some (Keeper_owner_registry.Direct_operation_id id) ->
        `Null, `String (Operation_id.to_string id)
    in
    `Assoc
      [ "control_token", `String control_token
      ; "interrupt_token", turn
      ; "operation_id", operation
      ]
;;

let parse_request ~base_path ~media_store body : Yojson.Safe.t =
  match
    Server_keeper_chat_request.parse_keeper_chat_stream_request
      ~stored_files:{ Server_keeper_chat_request.base_path; readers = [] }
      ~media_store
      body
  with
  | Error detail -> `Assoc [ "error", `String detail ]
  | Ok payload ->
    let since_seq =
      match payload.since_seq with
      | Whole_turn -> `Null
      | From_seq seq -> `Int seq
    in
    let string_field name value = name, `String value in
    let optional_string name value = name, Option.map (fun s -> `String s) value in
    let optional_nonempty name value =
      optional_string name (if String.equal value "" then None else Some value)
    in
    let guidance =
      match payload.guidance with
      | Keeper_chat_operation_payload.Ordinary text -> optional_string "turn_instructions" text
      | Side_question -> optional_string "reply_mode" (Some "side_question")
    in
    let optional_fields =
      [ guidance
      ; "surface_context", payload.surface_context
      ; optional_nonempty "channel" payload.channel
      ; optional_nonempty "channel_user_id" payload.channel_user_id
      ; optional_nonempty "channel_user_name" payload.channel_user_name
      ; optional_nonempty "channel_workspace_id" payload.channel_workspace_id
      ]
      |> List.filter_map (fun (name, value) -> Option.map (fun json -> name, json) value)
    in
    `Assoc
      [ "accepted",
        `Assoc
          ([ string_field "request_id" (Operation_id.to_string payload.request_id)
           ; string_field "name" payload.name
           ; string_field "message" payload.message
           ; "admission_intent", admission_json payload.admission_intent
           ; "since_seq", since_seq
           ; "user_blocks", Keeper_multimodal_input.user_blocks_to_yojson payload.user_blocks
           ; "attachments", Keeper_multimodal_input.attachments_to_yojson payload.attachments
           ]
           @ optional_fields)
      ]
;;

let with_request_parser f =
  with_fixture_base (fun _env base_path ->
    let store = Attachment_store.create ~base_path in
    ignore (fixture_image store : Attachment_store.meta);
    let media_store = Tool_blob_media_store.of_base_path ~base_path in
    f (parse_request ~base_path ~media_store))
;;
