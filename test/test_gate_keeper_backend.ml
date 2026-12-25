open Alcotest
open Masc

module K = Keeper_chat_store
module KT = Keeper_turn

(* History in these fixtures holds media by reference; every agent, runtime
   config and projector here reads the bytes back from this store. *)
let test_media_store = Agent_core.History.Memory_store.create ()

let stored_source ~media_type raw =
  match test_media_store.put ~media_type ~raw with
  | Ok stored -> Agent_core.Types.Stored stored
  | Error error -> failwith (Agent_core.Error.to_string (Agent_core.Error.Media error))

let stream_payload_exn
      ?(user_blocks = [])
      ?(attachments = [])
      ?turn_instructions
      ?surface_context
      ?(channel = "")
      ?(channel_user_id = "")
      ?(channel_user_name = "")
      ?(channel_workspace_id = "")
      ?(sender = Server_keeper_chat_request.Route_speaker)
      ~name
      ~message
      ()
  =
  let direct_message =
    match
      Keeper_invocation_contract.direct_message ~media_store:test_media_store
        ~keeper_name:name
        ~prompt:message
        ~direct_reply:true
        ?turn_instructions
        ?surface_context
        ~channel
        ~user_blocks
        ~attachments
        ()
    with
    | Ok message -> message
    | Error error ->
      fail (Keeper_invocation_contract.request_error_to_string error)
  in
  { Server_keeper_chat_request.name = name
  ; request_id =
      (match Keeper_owner.Chat_operation.Operation_id.of_string "kmsg-gate-test" with
       | Ok operation_id -> operation_id
       | Error detail -> fail detail)
  ; message
  ; user_blocks
  ; turn_instructions
  ; surface_context
  ; channel
  ; channel_user_id
  ; channel_user_name
  ; channel_workspace_id
  ; sender
  ; attachments
  ; direct_message
  ; admission_intent = Server_keeper_chat_request.Queue_only
  ; since_seq = Server_keeper_chat_replay.Whole_turn
  }

let rec remove_tree path =
  if Sys.file_exists path then
    if Sys.is_directory path then begin
      Sys.readdir path
      |> Array.iter (fun name -> remove_tree (Filename.concat path name));
      Unix.rmdir path
    end else
      Sys.remove path

let temp_base_path prefix =
  Filename.concat (Filename.get_temp_dir_name ())
    (Printf.sprintf "%s-%d-%d" prefix (Unix.getpid ()) (Random.bits ()))

let string_contains haystack needle =
  let haystack_len = String.length haystack in
  let needle_len = String.length needle in
  if needle_len = 0 then true
  else if needle_len > haystack_len then false
  else
    let rec loop index =
      if index + needle_len > haystack_len then false
      else if String.sub haystack index needle_len = needle then true
      else loop (index + 1)
    in
    loop 0

let json_string_field key = function
  | Some (`Assoc fields) ->
    (match List.assoc_opt key fields with
     | Some (`String value) -> value
     | _ -> "")
  | Some _ | None -> ""

let read_file path =
  In_channel.with_open_bin path In_channel.input_all

let with_env key value f =
  let previous = Sys.getenv_opt key in
  Fun.protect
    ~finally:(fun () ->
      match previous with
      | Some previous -> Unix.putenv key previous
      | None -> Unix.putenv key "")
    (fun () ->
      Unix.putenv key value;
      f ())

let translate_agent_core_stream ?base_dir events =
  let redact_text text = text in
  (* [translate] persists model-generated media under [base_dir]; the
     unique temp dir keeps generated media from leaking across test runs. *)
  let cleanup, base_dir =
    match base_dir with
    | Some base_dir -> (Fun.id, base_dir)
    | None ->
        let base_dir = temp_base_path "gate-keeper-stream-bridge" in
        ((fun () -> try remove_tree base_dir with _ -> ()), base_dir)
  in
  Fun.protect ~finally:cleanup (fun () ->
    let occurrence_tracker = Keeper_stream_tool_accum.create () in
    let rec loop bridge_state acc = function
      | [] -> List.rev acc, bridge_state
      | event :: rest ->
          Keeper_stream_tool_accum.on_event occurrence_tracker event;
          let stream_scope =
            Keeper_stream_tool_accum.current_stream_scope occurrence_tracker
          in
          let translated =
            Keeper_chat_agent_core_stream_bridge.translate ~redact_text ~base_dir
              ~stream_scope bridge_state event
          in
          loop translated.bridge_state
            (List.rev_append translated.chat_events acc) rest
    in
    loop (Keeper_chat_agent_core_stream_bridge.empty_state ()) [] events)

let translate_agent_core_stream_events ?base_dir events =
  fst (translate_agent_core_stream ?base_dir events)

let has_stream_protocol_error events =
  List.exists
    (function
      | Keeper_chat_events.Agent_core_stream_protocol_error _ -> true
      | _ -> false)
    events

let stream_protocol_error_kinds events =
  List.filter_map
    (function
      | Keeper_chat_events.Agent_core_stream_protocol_error { kind; _ } ->
        Some (Keeper_chat_events.stream_protocol_error_kind_to_string kind)
      | _ -> None)
    events

let test_agent_name_for_channel_actor () =
  let agent_name =
    Gate_keeper_backend.agent_name_for_channel_actor
      ~channel:"  discord  " ~channel_workspace_id:" thread-9 "
      ~channel_user_id:" user-42 "
  in
  check string "stable external actor session key"
    "gate:discord:thread-9:user-42" agent_name

let test_agent_name_for_channel_actor_separates_workspaces () =
  let left =
    Gate_keeper_backend.agent_name_for_channel_actor
      ~channel:"discord" ~channel_workspace_id:"workspace-a" ~channel_user_id:"user-42"
  in
  let right =
    Gate_keeper_backend.agent_name_for_channel_actor
      ~channel:"discord" ~channel_workspace_id:"workspace-b" ~channel_user_id:"user-42"
  in
  check bool "different external workspaces should not share keeper session"
    true (left <> right)

(* The delivery paragraph is prose an operator may rewrite, so the envelope
   tests read it from config/prompts/keeper.md instead of copying it. *)
let reply_delivery () =
  match
    Prompt_registry.render_prompt_template
      Prompt_names.keeper_context_reply_delivery []
  with
  | Ok text -> String.trim text
  | Error detail -> failwith ("context.reply_delivery did not render: " ^ detail)

let discord_delivery () =
  let drawing =
    match Prompt_registry.render_prompt_template Prompt_names.keeper_context_discord_drawing [] with
    | Ok text -> String.trim text
    | Error detail -> failwith detail
  in
  reply_delivery () ^ "\n\n" ^ drawing

let slack_drawing () =
  match
    Prompt_registry.render_prompt_template
      Prompt_names.keeper_context_slack_drawing []
  with
  | Ok text -> String.trim text
  | Error detail -> failwith ("context.slack_drawing did not render: " ^ detail)

(* A Slack turn hears what Slack draws right after the delivery paragraph;
   the Discord envelope above shows the other surfaces do not. *)
let test_contextualize_message_slack_hears_what_slack_draws () =
  let rendered =
    Gate_keeper_backend.contextualize_message
      ~channel:"slack"
      ~channel_user_id:"U42"
      ~channel_user_name:"Alice"
      ~channel_workspace_id:"T9"
      ~metadata:[]
      ~quoted:[]
      ~content:"표로 정리해 줘"
  in
  check string "slack envelope"
    ({|[External channel context]
channel: slack
workspace_id: T9
user_id: U42
user_name: Alice

|} ^ reply_delivery () ^ {|

|} ^ slack_drawing () ^ {|

[User message]
표로 정리해 줘|})
    rendered

let test_contextualize_message_includes_external_metadata () =
  let rendered =
    Gate_keeper_backend.contextualize_message
      ~channel:"discord"
      ~channel_user_id:"user-42"
      ~channel_user_name:"Alice"
      ~channel_workspace_id:"workspace-9"
      ~metadata:[]
      ~quoted:[]
      ~content:"hello keeper"
  in
  check string "message envelope"
    ({|[External channel context]
channel: discord
workspace_id: workspace-9
user_id: user-42
user_name: Alice

|} ^ discord_delivery () ^ {|

[User message]
hello keeper|})
    rendered

let test_contextualize_message_sanitizes_context_lines () =
  let rendered =
    Gate_keeper_backend.contextualize_message
      ~channel:"discord\nbot"
      ~channel_user_id:"user-42"
      ~channel_user_name:"Alice\tOps"
      ~channel_workspace_id:"workspace-9\rthread"
      ~metadata:[]
      ~quoted:[]
      ~content:"hello keeper"
  in
  check string "sanitized context"
    ({|[External channel context]
channel: discord bot
workspace_id: workspace-9 thread
user_id: user-42
user_name: Alice Ops

|} ^ reply_delivery () ^ {|

[User message]
hello keeper|})
    rendered

let test_contextualize_message_includes_channel_metadata () =
  let rendered =
    Gate_keeper_backend.contextualize_message
      ~channel:"discord"
      ~channel_user_id:"user-42"
      ~channel_user_name:"Alice"
      ~channel_workspace_id:"thread-9"
      ~quoted:[]
      ~metadata:
        [
          ("discord.guild_id", "guild-1");
          ("discord.bound_channel_id", "parent-1");
          ("discord.binding_via_parent", "true");
        ]
      ~content:"hello from a thread"
  in
  check string "metadata envelope"
    ({|[External channel context]
channel: discord
workspace_id: thread-9
user_id: user-42
user_name: Alice

[External channel metadata]
discord.guild_id: guild-1
discord.bound_channel_id: parent-1
discord.binding_via_parent: true

|} ^ discord_delivery () ^ {|

[User message]
hello from a thread|})
    rendered

let test_contextualize_message_preserves_content () =
  let content = "    첫 줄\n    둘째 줄  \n\n" in
  let rendered =
    Gate_keeper_backend.contextualize_message
      ~channel:"discord" ~channel_user_id:"user-42" ~channel_user_name:"Alice"
      ~channel_workspace_id:"thread-9" ~metadata:[] ~quoted:[] ~content
  in
  check string "context remains separate from verbatim message"
    ("[External channel context]\nchannel: discord\nworkspace_id: thread-9\n"
     ^ "user_id: user-42\nuser_name: Alice\n\n" ^ discord_delivery ()
     ^ "\n\n[User message]\n" ^ content)
    rendered

(* The rule sits after everything the connector supplied, so it is the last
   thing the Keeper reads before the person's own words. *)
let test_contextualize_message_states_reply_delivery_before_the_message () =
  let rendered =
    Gate_keeper_backend.contextualize_message
      ~channel:"discord" ~channel_user_id:"user-42" ~channel_user_name:"Alice"
      ~channel_workspace_id:"thread-9" ~metadata:[ ("discord.guild_id", "guild-1") ]
      ~quoted:[ "> earlier line" ] ~content:"hello"
  in
  let delivery = discord_delivery () in
  check bool "the section opens with its heading" true
    (String.starts_with ~prefix:"[Reply delivery]\n" delivery);
  check bool "the rule comes after the quote and right before the message" true
    (String.ends_with
       ~suffix:("> earlier line\n\n" ^ delivery ^ "\n\n[User message]\nhello")
       rendered)

let test_parse_keeper_chat_stream_request_accepts_connector_context () =
  let body =
    {|{"request_id":"kmsg-connector","name":"luna","message":"hello","channel":"discord","channel_user_id":"user-42","channel_user_name":"Alice","channel_workspace_id":"workspace-9"}|}
  in
  match Server_keeper_chat_request.parse_keeper_chat_stream_request ~media_store:test_media_store body with
  | Ok payload ->
      check string "channel" "discord" payload.channel;
      check string "user id" "user-42" payload.channel_user_id;
      check string "user name" "Alice" payload.channel_user_name;
      check string "workspace id" "workspace-9" payload.channel_workspace_id
  | Error err -> fail ("expected connector context to parse: " ^ err)


(* The tests read a conversion failure as its sentence. *)
let to_agent_core_blocks ~media_store ~attachments blocks =
  Keeper_multimodal_input.to_agent_core_blocks ~media_store ~attachments blocks
  |> Result.map_error Keeper_multimodal_input.input_error_to_string

let test_chat_input_preserves_text_whitespace () =
  let text = "    첫 줄\n    둘째 줄  \n\n" in
  let blocks = [ Keeper_multimodal_input.User_text text ] in
  let request ~message ~user_blocks =
    Yojson.Safe.to_string
      (`Assoc
         [ "request_id", `String "kmsg-whitespace"
         ; "name", `String "luna"
         ; "message", `String message
         ; "user_blocks", Keeper_multimodal_input.user_blocks_to_yojson user_blocks
         ])
  in
  List.iter
    (fun body ->
       match Server_keeper_chat_request.parse_keeper_chat_stream_request ~media_store:test_media_store body with
       | Error detail -> fail detail
       | Ok payload ->
           check string "chat message retained" text payload.message;
           check string "invocation prompt retained" text
             (Keeper_invocation_contract.direct_message_prompt payload.direct_message))
    [ request ~message:text ~user_blocks:[]
    ; request ~message:" \n " ~user_blocks:blocks ];
  let input =
    Keeper_chat_operation_payload.input_to_json ~message:text ~user_blocks:blocks
      ~turn_instructions:None ~surface_context:None ~attachments:[]
  in
  match Keeper_chat_operation_payload.input_of_json input with
  | Error detail -> fail detail
  | Ok decoded ->
      check string "durable message retained" text decoded.message;
      check bool "durable block retained" true (decoded.user_blocks = blocks);
      (match to_agent_core_blocks ~media_store:test_media_store ~attachments:[] decoded.user_blocks with
       | Ok [ Agent_core.Types.Text actual ] ->
           check string "model input retained" text actual
       | Ok _ -> fail "expected one text block"
       | Error detail -> fail detail)

let test_blank_chat_input_still_rejected () =
  let body = {|{"request_id":"kmsg-blank","name":"luna","message":"  \n\t "}|} in
  (match Server_keeper_chat_request.parse_keeper_chat_stream_request ~media_store:test_media_store body with
   | Error _ -> ()
   | Ok _ -> fail "blank message without media should be rejected");
  match Keeper_multimodal_input.parse_user_blocks
      (`Assoc [ "user_blocks", `List [ `Assoc [ "type", `String "text"; "text", `String " \n\t " ] ] ]) with
  | Error _ -> ()
  | Ok _ -> fail "blank text block should be rejected"

let test_parse_keeper_chat_stream_request_rejects_unknown_field () =
  let body = {|{"request_id":"kmsg-unknown","name":"luna","message":"hello","unexpected":true}|} in
  match Server_keeper_chat_request.parse_keeper_chat_stream_request ~media_store:test_media_store body with
  | Ok _ -> fail "expected an undeclared field to be rejected"
  | Error err ->
    check bool "unknown field is named" true (string_contains err "unexpected")
;;

let test_parse_keeper_chat_stream_request_requires_request_id () =
  let body = {|{"name":"luna","message":"hello"}|} in
  match Server_keeper_chat_request.parse_keeper_chat_stream_request ~media_store:test_media_store body with
  | Ok _ -> fail "expected request_id to be required"
  | Error err -> check string "missing id error" "request_id is required" err
;;

let test_parse_keeper_chat_stream_request_rejects_duplicate_field () =
  let body = {|{"request_id":"kmsg-duplicate","name":"luna","name":"other","message":"hello"}|} in
  match Server_keeper_chat_request.parse_keeper_chat_stream_request ~media_store:test_media_store body with
  | Ok _ -> fail "expected duplicate fields to be rejected"
  | Error err ->
    check string "duplicate field error"
      "request body must contain unique fields" err
;;

let test_parse_keeper_chat_stream_request_rejects_wrong_field_type () =
  let body = {|{"request_id":"kmsg-type","name":"luna","message":"hello","channel":42}|} in
  match Server_keeper_chat_request.parse_keeper_chat_stream_request ~media_store:test_media_store body with
  | Ok _ -> fail "expected wrong field type to be rejected"
  | Error err -> check string "wrong type error" "channel must be a string" err
;;

let test_parse_keeper_chat_stream_request_rejects_partial_connector_context () =
  let body =
    {|{"request_id":"kmsg-partial","name":"luna","message":"hello","channel":"discord"}|}
  in
  match Server_keeper_chat_request.parse_keeper_chat_stream_request ~media_store:test_media_store body with
  | Ok _ -> fail "expected partial connector context to be rejected"
  | Error err ->
      check string "validation message"
        "channel and channel_workspace_id are required when connector context is supplied"
        err

let test_parse_keeper_chat_stream_request_accepts_copilot_context () =
  let body =
    {|{"request_id":"kmsg-copilot","name":"luna","message":"hello","channel":"copilot","channel_workspace_id":"session-7","turn_instructions":"focus on overview"}|}
  in
  match Server_keeper_chat_request.parse_keeper_chat_stream_request ~media_store:test_media_store body with
  | Ok payload ->
      check string "channel" "copilot" payload.channel;
      check string "workspace id" "session-7" payload.channel_workspace_id;
      check string "user id optional" "" payload.channel_user_id;
      check (option string) "turn instructions" (Some "focus on overview") payload.turn_instructions;
      check bool "surface context absent" true (Option.is_none payload.surface_context)
  | Error err -> fail ("expected copilot context to parse: " ^ err)

let test_parse_keeper_chat_stream_request_formats_surface_context () =
  let body =
    {|{"request_id":"kmsg-surface","name":"luna","message":"hello","channel":"copilot","channel_workspace_id":"session-7","surface_context":{"label":"Overview","route":"/overview","scene":"fleet view","fields":[{"k":"run","v":"2/5"},{"k":"alert","v":"1"}]}}|}
  in
  match Server_keeper_chat_request.parse_keeper_chat_stream_request ~media_store:test_media_store body with
  | Ok payload ->
      check string "channel" "copilot" payload.channel;
      check (option string) "turn instructions" None payload.turn_instructions;
      check bool "surface context present" true (Option.is_some payload.surface_context)
  | Error err -> fail ("expected surface context to parse: " ^ err)

let test_parse_keeper_chat_stream_request_accepts_attachment_only_user_blocks () =
  let body =
    {|{"request_id":"kmsg-attachment","name":"luna","message":"","attachments":[{"id":"att-img","type":"image","name":"screen.png","size":1024,"mime_type":"image/png","data":"data:image/png;base64,YWJjMTIz"}],"user_blocks":[{"type":"image","attachment_id":"att-img","name":"screen.png","mime_type":"image/png","size":1024}]}|}
  in
  match Server_keeper_chat_request.parse_keeper_chat_stream_request ~media_store:test_media_store body with
  | Ok payload -> (
      check string "fallback message" "[image attached: screen.png]" payload.message;
      check int "attachment preserved" 1 (List.length payload.attachments);
      match payload.user_blocks with
      | [ Server_keeper_chat_request.User_image (Attached media) ] ->
          check string "attachment id" "att-img" media.attachment_id;
          check string "mime type" "image/png" media.mime_type;
          check (option int) "size" (Some 1024) media.size
      | _ -> fail "expected one image user block")
  | Error err -> fail ("expected attachment-only user_blocks to parse: " ^ err)

let test_parse_keeper_chat_stream_request_rejects_unknown_user_block_type () =
  let body =
    {|{"request_id":"kmsg-block","name":"luna","message":"hello","user_blocks":[{"type":"tool_result","text":"nope"}]}|}
  in
  match Server_keeper_chat_request.parse_keeper_chat_stream_request ~media_store:test_media_store body with
  | Ok _ -> fail "expected unknown user block type to be rejected"
  | Error err ->
      check string "validation message"
        {|unsupported user_blocks type "tool_result": expected text, image, document, audio, or attachment|}
        err

(* #32984: two attachments sharing an id both parse, but a user_blocks
   reference reaches only the first -- the other is silently shadowed, the
   same silent-drop class as an unreferenced attachment. Reject the duplicate
   at the parse boundary, fail closed like the orphan check, naming the id. *)
let test_parse_keeper_chat_stream_request_rejects_duplicate_attachment_id () =
  let body =
    {|{"request_id":"kmsg-dup-id","name":"luna","message":"compare these","attachments":[{"id":"att-img","type":"image","name":"one.png","size":1,"mime_type":"image/png","data":"abc"},{"id":"att-img","type":"image","name":"two.png","size":1,"mime_type":"image/png","data":"def"}],"user_blocks":[{"type":"image","attachment_id":"att-img","name":"one.png","mime_type":"image/png","size":1}]}|}
  in
  match Server_keeper_chat_request.parse_keeper_chat_stream_request ~media_store:test_media_store body with
  | Ok _ -> fail "expected a duplicate attachment id to be rejected"
  | Error err ->
      check bool "duplicated id is named" true
        (string_contains err {|"att-img"|})

(* Attachments not explicitly referenced in user_blocks are synthesized as
   trailing media blocks so callers never lose uploaded attachments or hit
   HTTP 400 when omitting redundant user_blocks wrappers. *)
let test_parse_keeper_chat_stream_request_rejects_orphan_attachment () =
  let body =
    {|{"request_id":"kmsg-orphan","name":"luna","message":"look at this","attachments":[{"id":"att-img","type":"image","name":"screen.png","size":1024,"mime_type":"image/png","data":"data:image/png;base64,YWJjMTIz"}]}|}
  in
  match Server_keeper_chat_request.parse_keeper_chat_stream_request ~media_store:test_media_store body with
  | Error err -> fail ("expected unreferenced attachment to synthesize media block: " ^ err)
  | Ok payload -> (
      match payload.user_blocks with
      | [ Server_keeper_chat_request.User_image (Attached media) ] ->
          check string "synthesized attachment id" "att-img" media.attachment_id;
          check string "synthesized mime type" "image/png" media.mime_type
      | _ -> fail "expected one synthesized image user block")

let test_parse_keeper_chat_stream_request_rejects_orphan_attachment_with_empty_user_blocks
    () =
  let body =
    {|{"request_id":"kmsg-orphan-empty","name":"luna","message":"look at this","attachments":[{"id":"att-img","type":"image","name":"screen.png","size":1024,"mime_type":"image/png","data":"data:image/png;base64,YWJjMTIz"}],"user_blocks":[{"type":"text","text":"look at this"}]}|}
  in
  match Server_keeper_chat_request.parse_keeper_chat_stream_request ~media_store:test_media_store body with
  | Error err -> fail ("expected unreferenced attachment alongside text block to synthesize: " ^ err)
  | Ok payload -> (
      match payload.user_blocks with
      | [ Server_keeper_chat_request.User_text "look at this"
        ; Server_keeper_chat_request.User_image (Attached media) ] ->
          check string "synthesized attachment id" "att-img" media.attachment_id
      | _ -> fail "expected text block followed by synthesized image block")

let test_parse_keeper_chat_stream_request_names_every_orphan_attachment () =
  let body =
    {|{"request_id":"kmsg-orphans","name":"luna","message":"hello","attachments":[{"id":"att-one","type":"image","name":"one.png","size":1,"mime_type":"image/png","data":"YWJj"},{"id":"att-two","type":"image","name":"two.png","size":1,"mime_type":"image/png","data":"ZGVm"}],"user_blocks":[{"type":"image","attachment_id":"att-two","name":"two.png","mime_type":"image/png","size":1}]}|}
  in
  match Server_keeper_chat_request.parse_keeper_chat_stream_request ~media_store:test_media_store body with
  | Error err -> fail ("expected missing attachment to be appended without duplicating referenced one: " ^ err)
  | Ok payload -> (
      match payload.user_blocks with
      | [ Server_keeper_chat_request.User_image (Attached first)
        ; Server_keeper_chat_request.User_image (Attached second) ] ->
          check string "explicitly referenced block stays first" "att-two" first.attachment_id;
          check string "unreferenced attachment synthesized after" "att-one" second.attachment_id
      | _ -> fail "expected two image blocks in order [att-two; att-one]")

let test_parse_keeper_chat_stream_request_accepts_duplicate_attachment_reference () =
  let body =
    {|{"request_id":"kmsg-dup-ref","name":"luna","message":"compare these","attachments":[{"id":"att-img","type":"image","name":"screen.png","size":1024,"mime_type":"image/png","data":"data:image/png;base64,YWJjMTIz"}],"user_blocks":[{"type":"image","attachment_id":"att-img","name":"screen.png","mime_type":"image/png","size":1024},{"type":"image","attachment_id":"att-img","name":"screen.png","mime_type":"image/png","size":1024}]}|}
  in
  match Server_keeper_chat_request.parse_keeper_chat_stream_request ~media_store:test_media_store body with
  | Ok payload ->
      check int "attachment preserved" 1 (List.length payload.attachments);
      check int "both references kept" 2 (List.length payload.user_blocks)
  | Error err -> fail ("expected a duplicate reference to parse: " ^ err)

let test_parse_keeper_chat_stream_request_accepts_request_without_attachments () =
  let body =
    {|{"request_id":"kmsg-plain","name":"luna","message":"hello"}|}
  in
  match Server_keeper_chat_request.parse_keeper_chat_stream_request ~media_store:test_media_store body with
  | Ok payload ->
      check int "no attachments" 0 (List.length payload.attachments);
      check int "no user blocks" 0 (List.length payload.user_blocks)
  | Error err -> fail ("expected a plain request to parse: " ^ err)

let test_keeper_chat_operation_input_rejects_orphan_attachment () =
  let attachments =
    [
      {
        K.id = "att-img";
        att_type = Attachment_store.Image;
        name = "screen.png";
        size = 1024;
        mime_type = "image/png";
        data = "data:image/png;base64,YWJjMTIz";
        width = None;
        height = None;
      };
    ]
  in
  let input =
    Keeper_chat_operation_payload.input_to_json ~message:"look at this"
      ~user_blocks:[] ~turn_instructions:None ~surface_context:None ~attachments
  in
  match Keeper_chat_operation_payload.input_of_json input with
  | Error err -> fail ("expected stored operation input to synthesize media block: " ^ err)
  | Ok decoded -> (
      match decoded.user_blocks with
      | [ Keeper_multimodal_input.User_image (Attached media) ] ->
          check string "synthesized operation attachment id" "att-img" media.attachment_id
      | _ -> fail "expected one synthesized image block in operation payload")

let test_keeper_chat_operation_input_accepts_referenced_attachment () =
  let attachments =
    [
      {
        K.id = "att-img";
        att_type = Attachment_store.Image;
        name = "screen.png";
        size = 1024;
        mime_type = "image/png";
        data = "data:image/png;base64,YWJjMTIz";
        width = None;
        height = None;
      };
    ]
  in
  let user_blocks =
    [
      Keeper_multimodal_input.User_image
        (Attached
           {
             Keeper_multimodal_input.attachment_id = "att-img";
             name = "screen.png";
             mime_type = "image/png";
             size = Some 1024;
           });
    ]
  in
  let input =
    Keeper_chat_operation_payload.input_to_json ~message:"describe this"
      ~user_blocks ~turn_instructions:None ~surface_context:None ~attachments
  in
  match Keeper_chat_operation_payload.input_of_json input with
  | Ok decoded ->
      check int "attachment preserved" 1 (List.length decoded.attachments);
      check int "user block preserved" 1 (List.length decoded.user_blocks)
  | Error err -> fail ("expected a referenced attachment to decode: " ^ err)

(* A payload that does not decode is the sender's error; a store that cannot
   keep a valid payload is the store's, so the two arrive as different
   errors and the operation fails as a store failure, not as bad input. *)
let test_keeper_multimodal_input_separates_bad_payloads_from_store_failures () =
  let attachment data =
    { K.id = "att-img"; att_type = Attachment_store.Image; name = "screen.png"; size = 1024
    ; mime_type = "image/png"; data; width = None; height = None }
  in
  let media =
    { Keeper_multimodal_input.attachment_id = "att-img"; name = "screen.png"
    ; mime_type = "image/png"; size = Some 1024 }
  in
  let failing_store : Agent_core.History.media_store =
    { put = (fun ~media_type:_ ~raw:_ ->
        Error (Agent_core.History.Store_failed { detail = "disk full" }))
    ; get = (fun stored -> Error (Agent_core.History.Missing_bytes stored)) }
  in
  let convert ~media_store data =
    Keeper_multimodal_input.to_agent_core_blocks ~media_store
      ~attachments:[ attachment data ]
      [ Keeper_multimodal_input.User_image (Attached media) ]
  in
  (match convert ~media_store:failing_store "data:image/png;base64,YWJjMTIz" with
   | Error (Keeper_multimodal_input.Media_store_unavailable (Agent_core.History.Store_failed _)) -> ()
   | Error (Keeper_multimodal_input.Invalid_input detail) ->
     fail ("a store failure must not read as bad input: " ^ detail)
   | Error (Keeper_multimodal_input.Media_store_unavailable _) | Ok _ ->
     fail "a store that cannot put must fail as the store");
  match convert ~media_store:(Agent_core.History.Memory_store.create ()) "data:image/png;base64,abc" with
  | Error (Keeper_multimodal_input.Invalid_input _) -> ()
  | Error (Keeper_multimodal_input.Media_store_unavailable _) | Ok _ ->
    fail "base64 that does not decode must be the sender's error"

let test_keeper_multimodal_input_converts_user_blocks_to_agent_core_blocks () =
  let attachments =
    [
      {
        K.id = "att-img";
        att_type = Attachment_store.Image;
        name = "screen.png";
        size = 1024;
        mime_type = "image/png";
        data = "data:image/png;base64,YWJjMTIz";
      width = None;
        height = None;
      };
    ]
  in
  let media =
    {
      Keeper_multimodal_input.attachment_id = "att-img";
      name = "screen.png";
      mime_type = "image/png";
      size = Some 1024;
    }
  in
  let media_store = Agent_core.History.Memory_store.create () in
  match
    to_agent_core_blocks ~media_store ~attachments
      [
        Keeper_multimodal_input.User_image (Attached media);
        Keeper_multimodal_input.User_text "describe this";
      ]
  with
  | Ok
      [
        Agent_core.Types.Image { media_type; source = Agent_core.Types.Stored stored };
        Agent_core.Types.Text text;
      ] ->
      check string "media type" "image/png" media_type;
      check bool "the store holds the decoded attachment" true
        (media_store.get stored = Ok "abc123");
      check string "text" "describe this" text
  | Ok _ -> fail "expected image then text AGENT_CORE blocks"
  | Error err -> fail ("expected AGENT_CORE block conversion: " ^ err)

(* Each media kind string must select its own constructor. The parser used
   to pick the constructor by re-matching a string behind an unreachable
   arm; a wildcard rewrite there could have silently mapped a new kind onto
   the wrong constructor, which is exactly what this pins. *)
let test_keeper_multimodal_parse_maps_each_kind_to_its_constructor () =
  let block kind =
    `Assoc
      [
        ("type", `String kind);
        ("attachment_id", `String ("att-" ^ kind));
        ("name", `String (kind ^ ".bin"));
        ("mime_type", `String ("application/" ^ kind));
      ]
  in
  let request =
    `Assoc [ ("user_blocks", `List [ block "image"; block "document"; block "audio" ]) ]
  in
  match Keeper_multimodal_input.parse_user_blocks request with
  | Ok
      [
        Keeper_multimodal_input.User_image (Attached image);
        Keeper_multimodal_input.User_document document;
        Keeper_multimodal_input.User_audio audio;
      ] ->
      check string "image attachment" "att-image" image.Keeper_multimodal_input.attachment_id;
      check string "document attachment" "att-document"
        document.Keeper_multimodal_input.attachment_id;
      check string "audio attachment" "att-audio" audio.Keeper_multimodal_input.attachment_id
  | Ok _ -> fail "expected image, document, audio constructors in order"
  | Error err -> fail ("expected media blocks to parse: " ^ err)

let test_keeper_multimodal_parse_rejects_unknown_kind () =
  let request =
    `Assoc
      [
        ("user_blocks", `List [ `Assoc [ ("type", `String "video") ] ]);
      ]
  in
  match Keeper_multimodal_input.parse_user_blocks request with
  | Ok _ -> fail "unknown media kind must not parse"
  | Error err ->
      check bool "error names the unsupported kind" true
        (String_util.contains_substring err "video")

(* #33728: an image block may name a reference carrier instead of an
   attachment. The reference crosses into AGENT_CORE in its native form so
   the serializers (#33669) emit it as-is; nothing is fetched here. *)
let test_keeper_multimodal_parse_accepts_image_reference_carriers () =
  let parse blocks =
    Keeper_multimodal_input.parse_user_blocks
      (`Assoc [ ("user_blocks", `List blocks) ])
  in
  (match
     parse
       [ `Assoc
           [ ("type", `String "image")
           ; ("url", `String "https://example.test/a.png")
           ; ("mime_type", `String "image/png")
           ]
       ]
   with
   | Ok
       [ Keeper_multimodal_input.User_image
           (Keeper_multimodal_input.Url_ref reference)
       ] ->
     check string "url value" "https://example.test/a.png" reference.value;
     check (option string) "url advisory mime" (Some "image/png")
       reference.mime_type
   | Ok _ -> fail "expected one url reference image block"
   | Error err -> fail ("url reference must parse: " ^ err));
  (match
     parse
       [ `Assoc
           [ ("type", `String "image"); ("file_id", `String "file-abc123") ]
       ]
   with
   | Ok
       [ Keeper_multimodal_input.User_image
           (Keeper_multimodal_input.File_id_ref reference)
       ] ->
     check string "file_id value" "file-abc123" reference.value;
     check (option string) "file_id advisory mime" None reference.mime_type
   | Ok _ -> fail "expected one file_id reference image block"
   | Error err -> fail ("file_id reference must parse: " ^ err))

(* The three carriers are mutually exclusive at the parse boundary — zero or
   several at once are request errors — and a url carrier must be http(s):
   the provider fetches it, and no other scheme is a fetchable image
   location. *)
let test_keeper_multimodal_parse_rejects_ambiguous_image_carriers () =
  let expect_error ~needle blocks =
    match
      Keeper_multimodal_input.parse_user_blocks
        (`Assoc [ ("user_blocks", `List blocks) ])
    with
    | Ok _ -> fail ("expected rejection: " ^ needle)
    | Error err ->
        check bool ("error mentions: " ^ needle) true
          (String_util.contains_substring err needle)
  in
  expect_error ~needle:"exactly one"
    [ `Assoc [ ("type", `String "image") ] ];
  expect_error ~needle:"only one"
    [ `Assoc
        [ ("type", `String "image")
        ; ("url", `String "https://example.test/a.png")
        ; ("file_id", `String "file-abc123")
        ]
    ];
  expect_error ~needle:"only one"
    [ `Assoc
        [ ("type", `String "image")
        ; ("attachment_id", `String "att-img")
        ; ("url", `String "https://example.test/a.png")
        ]
    ];
  expect_error ~needle:"http or https"
    [ `Assoc
        [ ("type", `String "image"); ("url", `String "ftp://example.test/a.png") ]
    ];
  expect_error ~needle:"non-empty"
    [ `Assoc [ ("type", `String "image"); ("file_id", `String " ") ] ]

let test_keeper_multimodal_reference_crosses_in_native_form () =
  match
    to_agent_core_blocks ~media_store:test_media_store ~attachments:[]
      [ Keeper_multimodal_input.User_image
          (Keeper_multimodal_input.Url_ref
             { value = "https://example.test/a.png"; mime_type = Some "image/png" })
      ; Keeper_multimodal_input.User_image
          (Keeper_multimodal_input.File_id_ref
             { value = "file-abc123"; mime_type = None })
      ]
  with
  | Ok
      [ Agent_core.Types.Image
          { media_type = url_mime; source = Agent_core.Types.Url url }
      ; Agent_core.Types.Image
          { media_type = default_mime
          ; source = Agent_core.Types.File_id file_id
          }
      ] ->
      check string "url rides as the data" "https://example.test/a.png" url;
      check string "url advisory mime rides along" "image/png" url_mime;
      check string "file_id rides as the data" "file-abc123" file_id;
      check string "absent mime falls to the generic unknown"
        "application/octet-stream" default_mime
  | Ok _ -> fail "expected two reference image AGENT_CORE blocks"
  | Error err -> fail ("reference images must convert: " ^ err)

(* The durable replay path round-trips user_blocks through yojson; a
   reference block that survives the write but not the read would drop the
   image from a replayed turn. *)
let test_keeper_multimodal_reference_round_trips_through_yojson () =
  let blocks =
    [ Keeper_multimodal_input.User_text "compare these two"
    ; Keeper_multimodal_input.User_image
        (Keeper_multimodal_input.Url_ref
           { value = "https://example.test/a.png"; mime_type = Some "image/png" })
    ; Keeper_multimodal_input.User_image
        (Keeper_multimodal_input.File_id_ref
           { value = "file-abc123"; mime_type = None })
    ]
  in
  match
    Keeper_multimodal_input.parse_user_blocks
      (`Assoc
         [ ("user_blocks", Keeper_multimodal_input.user_blocks_to_yojson blocks) ])
  with
  | Ok parsed -> check bool "round trip preserves reference blocks" true (parsed = blocks)
  | Error err -> fail ("round-tripped reference blocks must parse: " ^ err)

let test_keeper_multimodal_reference_falls_back_to_a_text_line () =
  check string "url label" "[image: https://example.test/a.png]"
    (Keeper_multimodal_input.fallback_message ~attachments:[]
       [ Keeper_multimodal_input.User_image
           (Keeper_multimodal_input.Url_ref
              { value = "https://example.test/a.png"; mime_type = None })
       ]);
  check string "file_id label" "[image: file_id file-abc123]"
    (Keeper_multimodal_input.fallback_message ~attachments:[]
       [ Keeper_multimodal_input.User_image
           (Keeper_multimodal_input.File_id_ref
              { value = "file-abc123"; mime_type = None })
       ])

(* A reference names no attachment: it resolves at the provider, so it must
   not satisfy the orphan check — an attachment shipped alongside only a
   reference would otherwise be silently dropped. *)
let test_keeper_multimodal_reference_does_not_satisfy_attachment_referencing () =
  let attachment =
    { K.id = "att-img"
    ; att_type = Attachment_store.Image
    ; name = "screen.png"
    ; size = 1024
    ; mime_type = "image/png"
    ; data = "data:image/png;base64,YWJjMTIz"
    ; width = None
    ; height = None
    }
  in
  (match
     Keeper_multimodal_input.validate_attachment_references
       ~attachments:[ attachment ]
       [ Keeper_multimodal_input.User_image
           (Keeper_multimodal_input.Url_ref
              { value = "https://example.test/a.png"; mime_type = None })
       ]
   with
   | Ok _ -> fail "a reference block must not satisfy attachment referencing"
   | Error err ->
       check bool "error names the orphan" true
         (String_util.contains_substring err "not referenced"));
  (match
     Keeper_multimodal_input.validate_attachment_references ~attachments:[]
       [ Keeper_multimodal_input.User_image
           (Keeper_multimodal_input.File_id_ref
              { value = "file-abc123"; mime_type = None })
       ]
   with
   | Ok () -> ()
   | Error err -> fail ("reference with no attachments must validate: " ^ err))

let document_input ~mime_type ~payload =
  let attachment_id = "att-doc" in
  let name = "notes.md" in
  let attachments =
    [
      {
        K.id = attachment_id;
        att_type = Attachment_store.Document;
        name;
        size = String.length payload;
        mime_type;
        data = Printf.sprintf "data:%s;base64,%s" mime_type payload;
      width = None;
        height = None;
      };
    ]
  in
  let media =
    {
      Keeper_multimodal_input.attachment_id;
      name;
      mime_type;
      size = Some (String.length payload);
    }
  in
  attachments, media

let test_keeper_multimodal_input_names_text_documents_for_the_reader () =
  let cases =
    [ "text/plain", "plain body"
    ; "text/markdown", "# heading"
    ; "application/json", {|{"ok":true}|}
    ; "text/csv", "name,value\nalpha,1"
    ]
  in
  List.iter
    (fun (mime_type, body) ->
       let attachments, media =
         document_input ~mime_type ~payload:(Base64.encode_string body)
       in
       let media_store = Agent_core.History.Memory_store.create () in
       match
         to_agent_core_blocks ~media_store ~attachments
           [ Keeper_multimodal_input.User_document media ]
       with
       | Ok
           [ Agent_core.Types.Text naming
           ; Agent_core.Types.Document
               { media_type; source = Agent_core.Types.Stored stored }
           ] ->
           let metadata =
             Yojson.Safe.to_string
               (`Assoc
                 [ "kind", `String "user_attachment"
                 ; "name", `String "notes.md"
                 ; "attachment_id", `String "att-doc"
                 ; "media_type", `String mime_type
                 ; "bytes", `Int (String.length body)
                 ])
           in
           check string (mime_type ^ " naming block")
             ("User-provided attachment metadata: " ^ metadata)
             naming;
           check string (mime_type ^ " stays a document") mime_type media_type;
           check bool (mime_type ^ " the store holds the text") true
             (media_store.get stored = Ok body)
       | Ok _ -> fail (mime_type ^ " should be a naming block and a document block")
       | Error err -> fail (mime_type ^ " projection failed: " ^ err))
    cases

let test_keeper_multimodal_input_preserves_binary_document () =
  let payload = Base64.encode_string "%PDF-1.7" in
  let attachments, media = document_input ~mime_type:"application/pdf" ~payload in
  let media_store = Agent_core.History.Memory_store.create () in
  match
    to_agent_core_blocks ~media_store ~attachments
      [ Keeper_multimodal_input.User_document media ]
  with
  | Ok [ Agent_core.Types.Document { media_type; source = Agent_core.Types.Stored stored } ] ->
      check string "media type" "application/pdf" media_type;
      check bool "the store holds the document bytes" true (media_store.get stored = Ok "%PDF-1.7")
  | Ok _ -> fail "PDF should remain one AGENT_CORE document block"
  | Error err -> fail ("PDF document projection failed: " ^ err)

(* [text/html] is no attachment type: before 5a it was inlined as text; now a
   provider document input would receive markup it refuses, so intake refuses
   it and names the type. *)
let test_keeper_multimodal_input_refuses_an_unnamed_document_type () =
  let attachments, media =
    document_input ~mime_type:"text/html"
      ~payload:(Base64.encode_string "<h1>heading</h1>")
  in
  match
    to_agent_core_blocks ~media_store:test_media_store ~attachments
      [ Keeper_multimodal_input.User_document media ]
  with
  | Ok _ -> fail "text/html should not reach the provider as a document"
  | Error err ->
      check bool "the refusal names the media type" true
        (string_contains err "text/html")

let test_keeper_multimodal_input_rejects_invalid_text_document_payload () =
  let attachments, media =
    document_input ~mime_type:"text/markdown" ~payload:"%%%"
  in
  (match
     to_agent_core_blocks ~media_store:test_media_store ~attachments
       [ Keeper_multimodal_input.User_document media ]
   with
   | Ok _ -> fail "invalid textual document base64 should be rejected"
   | Error err ->
       check bool "base64 error is explicit" true
         (string_contains err "invalid base64 payload"));
  let invalid_utf8 = String.make 1 (Char.chr 0xff) |> Base64.encode_string in
  let attachments, media =
    document_input ~mime_type:"text/markdown" ~payload:invalid_utf8
  in
  match
    to_agent_core_blocks ~media_store:test_media_store ~attachments
      [ Keeper_multimodal_input.User_document media ]
  with
  | Ok _ -> fail "invalid UTF-8 textual document should be rejected"
  | Error err ->
      check bool "UTF-8 error is explicit" true
        (string_contains err "not valid UTF-8 text");
      let unsupported_control = Base64.encode_string "before\x00after" in
      let attachments, media =
        document_input ~mime_type:"text/plain" ~payload:unsupported_control
      in
      match
        to_agent_core_blocks ~media_store:test_media_store ~attachments
          [ Keeper_multimodal_input.User_document media ]
      with
      | Ok _ -> fail "text control characters should not be silently repaired"
      | Error control_err ->
          check bool "control character error is explicit" true
            (string_contains control_err "unsupported control characters")

let test_keeper_multimodal_input_accepts_mixed_case_data_url () =
  let attachments =
    [
      {
        K.id = "att-img";
        att_type = Attachment_store.Image;
        name = "screen.png";
        size = 1024;
        mime_type = "image/png";
        data = "DATA:IMAGE/PNG;BASE64,YWJjMTIz";
      width = None;
        height = None;
      };
    ]
  in
  let media =
    {
      Keeper_multimodal_input.attachment_id = "att-img";
      name = "screen.png";
      mime_type = "image/png";
      size = Some 1024;
    }
  in
  let media_store = Agent_core.History.Memory_store.create () in
  match
    to_agent_core_blocks ~media_store ~attachments
      [ Keeper_multimodal_input.User_image (Attached media) ]
  with
  | Ok [ Agent_core.Types.Image { media_type; source = Agent_core.Types.Stored stored } ] ->
      check string "media type" "image/png" media_type;
      check bool "the store holds the decoded attachment" true
        (media_store.get stored = Ok "abc123")
  | Ok _ -> fail "expected image AGENT_CORE block"
  | Error err -> fail ("expected mixed-case data URL conversion: " ^ err)

let test_keeper_multimodal_input_normalizes_inferred_data_url_mime () =
  let attachments =
    [
      {
        K.id = "att-img";
        att_type = Attachment_store.Image;
        name = "screen.png";
        size = 1024;
        mime_type = "";
        data = "DATA:IMAGE/PNG;BASE64,YWJjMTIz";
      width = None;
        height = None;
      };
    ]
  in
  let media =
    {
      Keeper_multimodal_input.attachment_id = "att-img";
      name = "screen.png";
      mime_type = "";
      size = Some 1024;
    }
  in
  let media_store = Agent_core.History.Memory_store.create () in
  match
    to_agent_core_blocks ~media_store ~attachments
      [ Keeper_multimodal_input.User_image (Attached media) ]
  with
  | Ok [ Agent_core.Types.Image { media_type; source = Agent_core.Types.Stored stored } ] ->
      check string "media type" "image/png" media_type;
      check bool "the store holds the decoded attachment" true
        (media_store.get stored = Ok "abc123")
  | Ok _ -> fail "expected image AGENT_CORE block"
  | Error err -> fail ("expected inferred data URL MIME conversion: " ^ err)

let test_keeper_multimodal_input_rejects_mismatched_data_url_mime () =
  let attachments =
    [
      {
        K.id = "att-img";
        att_type = Attachment_store.Image;
        name = "screen.png";
        size = 1024;
        mime_type = "image/png";
        data = "data:image/png;base64,YWJjMTIz";
      width = None;
        height = None;
      };
    ]
  in
  let media =
    {
      Keeper_multimodal_input.attachment_id = "att-img";
      name = "screen.png";
      mime_type = "image/jpeg";
      size = Some 1024;
    }
  in
  match
    to_agent_core_blocks ~media_store:test_media_store ~attachments
      [ Keeper_multimodal_input.User_image (Attached media) ]
  with
  | Ok _ -> fail "expected mismatched data URL MIME to be rejected"
  | Error err ->
      check string "validation message"
        {|attachment MIME mismatch for image user block "att-img": declared image/jpeg but data URL is image/png|}
        err

let test_keeper_multimodal_input_rejects_malformed_data_url () =
  let attachments =
    [
      {
        K.id = "att-img";
        att_type = Attachment_store.Image;
        name = "screen.png";
        size = 1024;
        mime_type = "image/png";
        data = "data:image/png,abc123";
      width = None;
        height = None;
      };
    ]
  in
  let media =
    {
      Keeper_multimodal_input.attachment_id = "att-img";
      name = "screen.png";
      mime_type = "image/png";
      size = Some 1024;
    }
  in
  match
    to_agent_core_blocks ~media_store:test_media_store ~attachments
      [ Keeper_multimodal_input.User_image (Attached media) ]
  with
  | Ok _ -> fail "expected malformed data URL to be rejected"
  | Error err ->
      check string "validation message"
        {|malformed data URL for image user block "att-img": expected data:<mime>;base64,<payload>|}
        err

let test_keeper_stream_args_preserve_user_blocks () =
  let media =
    {
      Keeper_multimodal_input.attachment_id = "att-img";
      name = "screen.png";
      mime_type = "image/png";
      size = Some 1024;
    }
  in
  let user_blocks =
    [ Keeper_multimodal_input.User_text "describe this"
    ; Keeper_multimodal_input.User_image (Attached media)
    ]
  in
  let attachments =
    [ { K.id = "att-img"
      ; att_type = Attachment_store.Image
      ; name = "screen.png"
      ; size = 1024
      ; mime_type = "image/png"
      ; data = "data:image/png;base64,YWJjMTIz"
      ; width = None; height = None}
    ]
  in
  let payload =
    stream_payload_exn ~name:"luna" ~message:"describe this" ~user_blocks
      ~attachments ()
  in
  let direct_message =
    Server_routes_http_keeper_stream.For_testing.direct_message_of_request payload
  in
  check int "user blocks" 2
    (List.length
       (Keeper_invocation_contract.direct_message_user_blocks direct_message));
  check int "attachments" 1
    (List.length
       (Keeper_invocation_contract.direct_message_attachments direct_message));
  check int "AGENT_CORE blocks validated at boundary" 2
    (Keeper_invocation_contract.direct_message_user_agent_core_blocks direct_message
     |> Option.map List.length
     |> Option.value ~default:0)

let test_keeper_stream_bridge_preserves_interleaved_thinking_and_tool () =
  let open Agent_core.Types in
  let events =
    translate_agent_core_stream_events
      [
        ContentBlockDelta { index = 0; delta = ThinkingDelta "think A" };
        ContentBlockStart
          { index = 1;
            content_type = "tool_use";
            tool_id = Some "tc-1";
            tool_name = Some "masc_board_list" };
        ContentBlockDelta { index = 1; delta = InputJsonDelta "{\"limit\":" };
        ContentBlockDelta { index = 1; delta = InputJsonSnapshot "{\"limit\":1}" };
        ContentBlockStop { index = 1 };
        ContentBlockDelta { index = 2; delta = ThinkingDelta "think B" };
      ]
  in
  match events with
  | [ Keeper_chat_events.Agent_core_thinking_delta {response=_; index = first_index; delta = first };
      Keeper_chat_events.Model_content_activity
        {content_index=0; channel=Model_thinking; state=Content_observed; _};
      Keeper_chat_events.Agent_core_content_block_start
        { index = tool_index;
          content_type;
          tool_call_id = Some block_tool_id;
          tool_call_name = Some block_tool_name };
      Keeper_chat_events.Tool_call_start { tool_call_id; tool_call_name; _ };
      Keeper_chat_events.Tool_call_args { tool_call_id = args_id_a; delta = args_a; _ };
      Keeper_chat_events.Tool_call_args_snapshot
        { tool_call_id = snapshot_id; snapshot; _ };
      Keeper_chat_events.Agent_core_content_block_stop { index = stop_index };
      Keeper_chat_events.Tool_call_end { tool_call_id = end_id; _ };
      Keeper_chat_events.Agent_core_thinking_delta {response=_; index = last_index; delta = last };
      Keeper_chat_events.Model_content_activity
        {content_index=2; channel=Model_thinking; state=Content_observed; _} ] ->
      check int "first thinking index" 0 first_index;
      check string "first thinking" "think A" first;
      check int "tool block index" 1 tool_index;
      check string "content type" "tool_use" content_type;
      check string "block tool id" "tc-1" block_tool_id;
      check string "block tool name" "masc_board_list" block_tool_name;
      check (option string) "tool id" (Some "tc-1") tool_call_id;
      check string "tool name" "masc_board_list" tool_call_name;
      check (option string) "args id a" (Some "tc-1") args_id_a;
      check (option string) "snapshot id" (Some "tc-1") snapshot_id;
      check string "args a" "{\"limit\":" args_a;
      check string "snapshot" "{\"limit\":1}" snapshot;
      check int "tool stop index" 1 stop_index;
      check (option string) "end id" (Some "tc-1") end_id;
      check int "last thinking index" 2 last_index;
      check string "last thinking" "think B" last
  | _ ->
      failf "unexpected stream bridge events: %s"
        (String.concat ", "
           (List.map
              (function
                | Keeper_chat_events.Agent_core_content_block_start _ ->
                    "agent_core_block_start"
                | Keeper_chat_events.Agent_core_content_block_stop _ ->
                    "agent_core_block_stop"
                | (Keeper_chat_events.Agent_core_thinking_delta _ | Keeper_chat_events.Agent_core_thinking_snapshot _) -> "agent_core_thinking"
                | Keeper_chat_events.Tool_call_start _ -> "tool_start"
                | Keeper_chat_events.Tool_call_admitted _ -> "tool_admitted"
                | Keeper_chat_events.Tool_call_args _ -> "tool_args"
                | Keeper_chat_events.Tool_call_args_snapshot _ ->
                    "tool_args_snapshot"
                | Keeper_chat_events.Tool_call_end _ -> "tool_end"
                | Keeper_chat_events.Text_delta _ -> "text"
                | Keeper_chat_events.Event_error _ -> "error"
                | _ -> "other")
              events))

let test_keeper_stream_bridge_projects_reasoning_details_delta () =
  let open Agent_core.Types in
  let detail : reasoning_detail =
    { raw = `Assoc [ "text", `String "detail thinking" ]
    ; text = Some "detail thinking"
    }
  in
  let events =
    translate_agent_core_stream_events
      [ ContentBlockDelta
          { index = 0
          ; delta =
              ReasoningDetailsDelta
                { reasoning_content = None; details = [ detail ] }
          }
      ]
  in
  match events with
  | [ Keeper_chat_events.Agent_core_thinking_delta {response=_; index; delta };
      Keeper_chat_events.Model_content_activity
        {content_index=0; channel=Model_thinking; state=Content_observed; _} ] ->
      check int "reasoning details index" 0 index;
      check string "reasoning details thinking" "detail thinking" delta
  | _ ->
      failf "unexpected reasoning details events: %s"
        (String.concat ", "
           (List.map
              (function
                | (Keeper_chat_events.Agent_core_thinking_delta _ | Keeper_chat_events.Agent_core_thinking_snapshot _) -> "agent_core_thinking"
                | Keeper_chat_events.Text_delta _ -> "text"
                | Keeper_chat_events.Event_error _ -> "error"
                | _ -> "other")
              events))

(* The activity line is the unseen-to-active transition of a content block, so
   the later deltas of that block add none. An empty first delta does not
   start the block, and a stop ends it once. *)
let test_keeper_stream_bridge_observes_a_content_block_once () =
  let open Agent_core.Types in
  let events =
    translate_agent_core_stream_events
      [ ContentBlockDelta { index = 0; delta = ThinkingDelta "think A" }
      ; ContentBlockDelta { index = 0; delta = ThinkingDelta "think B" }
      ; ContentBlockDelta { index = 0; delta = ThinkingDelta "think C" }
      ; ContentBlockStop { index = 0 }
      ; ContentBlockDelta { index = 1; delta = TextDelta "" }
      ; ContentBlockDelta { index = 1; delta = TextDelta "text A" }
      ; ContentBlockDelta { index = 1; delta = TextDelta "text B" }
      ]
  in
  let activity =
    List.filter_map
      (function
        | Keeper_chat_events.Model_content_activity { content_index; channel; state; _ } ->
          Some
            (Printf.sprintf "%d:%s:%s" content_index
               (match channel with
                | Keeper_chat_events.Model_text -> "text"
                | Keeper_chat_events.Model_thinking -> "thinking")
               (match state with
                | Keeper_chat_events.Content_observed -> "observed"
                | Keeper_chat_events.Content_ended -> "ended"))
        | _ -> None)
      events
  in
  check (list string) "one observed per block, one ended per stop"
    [ "0:thinking:observed"; "0:thinking:ended"; "1:text:observed" ]
    activity;
  check (list string) "every text delta is still forwarded"
    [ ""; "text A"; "text B" ]
    (List.filter_map
       (function Keeper_chat_events.Text_delta { text; _ } -> Some text | _ -> None)
       events);
  check int "every thinking delta is still forwarded" 3
    (List.length
       (List.filter
          (function Keeper_chat_events.Agent_core_thinking_delta _ -> true | _ -> false)
          events))

let test_keeper_stream_bridge_preserves_tool_args_snapshot () =
  let open Agent_core.Types in
  let events =
    translate_agent_core_stream_events
      [
        ContentBlockDelta { index = 0; delta = ThinkingDelta "think A" };
        ContentBlockStart
          { index = 1;
            content_type = "tool_use";
            tool_id = Some "tc-snapshot";
            tool_name = Some "masc_board_list" };
        ContentBlockDelta
          { index = 1; delta = InputJsonSnapshot "{\"limit\":1}" };
        ContentBlockDelta
          { index = 1; delta = InputJsonSnapshot "{\"limit\":2}" };
        ContentBlockStop { index = 1 };
        ContentBlockDelta { index = 2; delta = ThinkingDelta "think B" };
      ]
  in
  match events with
  | [ Keeper_chat_events.Agent_core_thinking_delta {response=_; index = first_index; delta = first };
      Keeper_chat_events.Model_content_activity
        {content_index=0; channel=Model_thinking; state=Content_observed; _};
      Keeper_chat_events.Agent_core_content_block_start
        { index = tool_index;
          content_type;
          tool_call_id = Some block_tool_id;
          tool_call_name = Some block_tool_name };
      Keeper_chat_events.Tool_call_start { tool_call_id; tool_call_name; _ };
      Keeper_chat_events.Tool_call_args_snapshot
        { tool_call_id = snapshot_id_a; snapshot = snapshot_a; _ };
      Keeper_chat_events.Tool_call_args_snapshot
        { tool_call_id = snapshot_id_b; snapshot = snapshot_b; _ };
      Keeper_chat_events.Agent_core_content_block_stop { index = stop_index };
      Keeper_chat_events.Tool_call_end { tool_call_id = end_id; _ };
      Keeper_chat_events.Agent_core_thinking_delta {response=_; index = last_index; delta = last };
      Keeper_chat_events.Model_content_activity
        {content_index=2; channel=Model_thinking; state=Content_observed; _} ] ->
      check int "first thinking index" 0 first_index;
      check string "first thinking" "think A" first;
      check int "tool block index" 1 tool_index;
      check string "content type" "tool_use" content_type;
      check string "block tool id" "tc-snapshot" block_tool_id;
      check string "block tool name" "masc_board_list" block_tool_name;
      check (option string) "tool id" (Some "tc-snapshot") tool_call_id;
      check string "tool name" "masc_board_list" tool_call_name;
      check (option string) "snapshot id a" (Some "tc-snapshot") snapshot_id_a;
      check (option string) "snapshot id b" (Some "tc-snapshot") snapshot_id_b;
      check string "snapshot a" "{\"limit\":1}" snapshot_a;
      check string "snapshot b" "{\"limit\":2}" snapshot_b;
      check int "tool stop index" 1 stop_index;
      check (option string) "end id" (Some "tc-snapshot") end_id;
      check int "last thinking index" 2 last_index;
      check string "last thinking" "think B" last
  | _ ->
      failf "unexpected stream bridge snapshot events: %s"
        (String.concat ", "
           (List.map
              (function
                | Keeper_chat_events.Agent_core_content_block_start _ ->
                    "agent_core_block_start"
                | Keeper_chat_events.Agent_core_content_block_stop _ ->
                    "agent_core_block_stop"
                | (Keeper_chat_events.Agent_core_thinking_delta _ | Keeper_chat_events.Agent_core_thinking_snapshot _) -> "agent_core_thinking"
                | Keeper_chat_events.Tool_call_start _ -> "tool_start"
                | Keeper_chat_events.Tool_call_admitted _ -> "tool_admitted"
                | Keeper_chat_events.Tool_call_args _ -> "tool_args"
                | Keeper_chat_events.Tool_call_args_snapshot _ ->
                    "tool_args_snapshot"
                | Keeper_chat_events.Tool_call_end _ -> "tool_end"
                | Keeper_chat_events.Text_delta _ -> "text"
                | Keeper_chat_events.Event_error _ -> "error"
                | _ -> "other")
              events))

let provider_kind_label (call : Agent_core.Canonical_tool.provider_tool_call) =
  Option.map Llm_provider.Provider_config.string_of_provider_kind
    call.provider_kind

let check_visible_reasoning label expected_order expected_signature
    (block : Agent_core.Canonical_tool.provider_reasoning_block) =
  check int (label ^ " order") expected_order block.order_index;
  check (option string) (label ^ " signature") expected_signature
    block.signature;
  match block.kind with
  | Agent_core.Canonical_tool.Visible_thinking -> ()
  | Agent_core.Canonical_tool.Redacted_thinking ->
      fail (label ^ " expected visible thinking")

let check_redacted_reasoning label expected_order
    (block : Agent_core.Canonical_tool.provider_reasoning_block) =
  check int (label ^ " order") expected_order block.order_index;
  check (option string) (label ^ " signature") None block.signature;
  match block.kind with
  | Agent_core.Canonical_tool.Redacted_thinking -> ()
  | Agent_core.Canonical_tool.Visible_thinking ->
      fail (label ^ " expected redacted thinking")

let agent_core_interleaving_event_label = function
  | Keeper_chat_events.Agent_core_thinking_delta { delta; _ } ->
      Some ("thinking:" ^ delta)
  | Keeper_chat_events.Agent_core_content_block_start { tool_call_name = Some name; _ } ->
      Some ("block_start:" ^ name)
  | Keeper_chat_events.Agent_core_content_block_stop { index } ->
      Some ("block_stop:" ^ string_of_int index)
  | Keeper_chat_events.Tool_call_start { tool_call_name; _ } ->
      Some ("tool_start:" ^ tool_call_name)
  | Keeper_chat_events.Tool_call_args_snapshot { tool_call_id; _ } ->
      Some ("tool_snapshot:" ^ Option.value ~default:"<provider-id-absent>" tool_call_id)
  | Keeper_chat_events.Tool_call_end { tool_call_id; _ } ->
      Some ("tool_end:" ^ Option.value ~default:"<provider-id-absent>" tool_call_id)
  | _ -> None

let trajectory_interleaving_label = function
  | Trajectory.Withheld_thinking _ -> "thinking:[withheld]"
  | Trajectory.Tool_call entry -> "tool:" ^ entry.Trajectory.tool_name

let receipt_detail_of_provider_call
    (call : Agent_core.Canonical_tool.provider_tool_call)
  : Keeper_agent_result.tool_call_detail =
  let provider =
    match provider_kind_label call with
    | Some provider -> provider
    | None -> "unknown"
  in
  { tool_name = call.name
  ; provider
  ; execution_outcome = Tool_result.Ok
  ; typed_outcome = Some Keeper_tool_outcome.Progress
  ; latency_ms = 1.0
  ; task_id = None
  ; route_evidence = None
  ; input_fingerprint = None
  ; output_fingerprint = None
  }

let trajectory_entry_of_provider_call ~ts ~turn ~round
    (call : Agent_core.Canonical_tool.provider_tool_call)
  : Trajectory.tool_call_entry =
  { ts
  ; ts_iso = Types_core.iso8601_of_unix_seconds ts
  ; turn
  ; round
  ; tool_name = call.name
  ; args_json = Yojson.Safe.to_string call.input
  ; gate_decision = Trajectory.Pass
  ; result = Some {|{"ok":true}|}
  ; duration_ms = 1
  ; error = None
  ; execution_id = Some ("exec-" ^ call.call_id)
  }

let test_agent_core_tool_call_projection_preserves_adjacent_reasoning_groups () =
  let open Agent_core.Types in
  let response : api_response =
    {
      id = "resp-interleaving";
      model = "runtime_lane";
      unreadable_tool_uses = [];
      stop_reason = StopToolUse;
      content =
        [
          Thinking { content = "think 1.1"; signature = None };
          RedactedThinking "sealed 1.2";
          ToolUse
            {
              id = "tc-1";
              name = "masc_board_list";
              input = `Assoc [ ("query", `String "alpha") ];
            };
          Text "visible answer breaks adjacency";
          Thinking { content = "orphan thinking"; signature = None };
          Text "intervening text";
          ToolUse
            {
              id = "tc-2";
              name = "masc_board_fake";
              input = `Assoc [ ("id", `String "post-2") ];
            };
          Thinking { content = "think 2.1"; signature = Some "sig-2.1" };
          ToolUse
            {
              id = "tc-3";
              name = "keeper_task_update";
              input = `Assoc [ ("id", `String "task-3") ];
            };
        ];
      usage = None;
      telemetry =
        Some
          {
            default_inference_telemetry with
            provider_kind = Some Llm_provider.Provider_config.OpenAI_compat;
          };
    }
  in
  let calls = Agent_core.Canonical_tool.tool_calls_of_response response in
  match calls with
  | [ first; second; third ] ->
      check string "first call id" "tc-1" first.call_id;
      check string "first name" "masc_board_list" first.name;
      check string "first input" {|{"query":"alpha"}|}
        (Yojson.Safe.to_string first.input);
      check int "first order" 0 first.order_index;
      check (option string) "first provider" (Some "openai_compat")
        (provider_kind_label first);
      (match first.adjacent_reasoning with
      | Agent_core.Canonical_tool.Adjacent_reasoning [ r0; r1 ] ->
          check_visible_reasoning "first reasoning 0" 0 None r0;
          check_redacted_reasoning "first reasoning 1" 1 r1
      | _ -> fail "first tool call should carry contiguous adjacent reasoning");
      check string "second call id" "tc-2" second.call_id;
      check int "second order" 1 second.order_index;
      (match second.adjacent_reasoning with
      | Agent_core.Canonical_tool.No_adjacent_reasoning -> ()
      | Agent_core.Canonical_tool.Adjacent_reasoning _ ->
          fail "intervening text must break reasoning adjacency");
      check string "third call id" "tc-3" third.call_id;
      check int "third order" 2 third.order_index;
      (match third.adjacent_reasoning with
      | Agent_core.Canonical_tool.Adjacent_reasoning [ r0 ] ->
          check_visible_reasoning "third reasoning" 7 (Some "sig-2.1") r0
      | _ -> fail "third tool call should carry only its adjacent thinking")
  | _ ->
      failf "expected three projected tool calls, got %d" (List.length calls)

let test_agent_core_interleaving_matches_masc_receipt_and_progress_facts () =
  let open Llm_provider.Types in
  let thinking_before_read =
    Thinking { content = "inspect board first"; signature = Some "sig-read" }
  in
  let read_tool =
    ToolUse
      { id = "tc-read"
      ; name = "masc_board_list"
      ; input = `Assoc [ "limit", `Int 1 ]
      }
  in
  let thinking_before_done =
    Thinking { content = "complete after evidence"; signature = Some "sig-done" }
  in
  let done_tool =
    ToolUse
      { id = "tc-done"
      ; name = "keeper_task_done"
      ; input =
          `Assoc
            [ "task_id", `String "task-1"
            ; "result", `String "evidence captured"
            ]
      }
  in
  let response : api_response =
    { id = "resp-agent_core-masc-interleaving"
    ; model = "runtime_lane"
    ; unreadable_tool_uses = []
    ; stop_reason = StopToolUse
    ; content = [ thinking_before_read; read_tool; thinking_before_done; done_tool ]
    ; usage = None
    ; telemetry =
        Some
          { default_inference_telemetry with
            provider_kind = Some Llm_provider.Provider_config.OpenAI_compat
          }
    }
  in
  let stream_events =
    translate_agent_core_stream_events
      [ ContentBlockDelta { index = 0; delta = ThinkingDelta "inspect board first" }
      ; ContentBlockStart
          { index = 1
          ; content_type = "tool_use"
          ; tool_id = Some "tc-read"
          ; tool_name = Some "masc_board_list"
          }
      ; ContentBlockDelta
          { index = 1; delta = InputJsonSnapshot {|{"limit":1}|} }
      ; ContentBlockStop { index = 1 }
      ; ContentBlockDelta
          { index = 2; delta = ThinkingDelta "complete after evidence" }
      ; ContentBlockStart
          { index = 3
          ; content_type = "tool_use"
          ; tool_id = Some "tc-done"
          ; tool_name = Some "keeper_task_done"
          }
      ; ContentBlockDelta
          { index = 3
          ; delta =
              InputJsonSnapshot
                {|{"task_id":"task-1","result":"evidence captured"}|}
          }
      ; ContentBlockStop { index = 3 }
      ]
  in
  check (list string) "stream bridge keeps Thinking -> ToolUse order"
    [ "thinking:inspect board first"
    ; "block_start:masc_board_list"
    ; "tool_start:masc_board_list"
    ; "tool_snapshot:tc-read"
    ; "block_stop:1"
    ; "tool_end:tc-read"
    ; "thinking:complete after evidence"
    ; "block_start:keeper_task_done"
    ; "tool_start:keeper_task_done"
    ; "tool_snapshot:tc-done"
    ; "block_stop:3"
    ; "tool_end:tc-done"
    ]
    (List.filter_map agent_core_interleaving_event_label stream_events);
  let calls = Agent_core.Canonical_tool.tool_calls_of_response response in
  match calls with
  | [ first; second ] ->
      check string "first canonical call" "masc_board_list" first.name;
      check int "first canonical order" 0 first.order_index;
      (match first.adjacent_reasoning with
       | Agent_core.Canonical_tool.Adjacent_reasoning [ r ] ->
           check_visible_reasoning "first adjacent thinking" 0
             (Some "sig-read") r
       | _ -> fail "first call should carry preceding thinking");
      check string "second canonical call" "keeper_task_done" second.name;
      check int "second canonical order" 1 second.order_index;
      (match second.adjacent_reasoning with
       | Agent_core.Canonical_tool.Adjacent_reasoning [ r ] ->
           check_visible_reasoning "second adjacent thinking" 2
             (Some "sig-done") r
       | _ -> fail "second call should carry preceding thinking");
      let receipt_details = List.map receipt_detail_of_provider_call calls in
      check (list string) "MASC receipt detail order matches AGENT_CORE canonical order"
        [ "masc_board_list"; "keeper_task_done" ]
        (Keeper_agent_result.tool_names_of_calls receipt_details);
      check (list string) "typed receipt outcome survives JSON projection"
        [ "Progress"; "Progress" ]
        (List.map
           (fun detail ->
              let open Yojson.Safe.Util in
              Keeper_agent_result.tool_call_detail_to_json detail
              |> member "typed_outcome"
              |> member "kind"
              |> to_string)
           receipt_details);
      let base_dir = temp_base_path "gate-keeper-agent_core-masc-interleaving" in
      Fun.protect
        ~finally:(fun () -> try remove_tree base_dir with _ -> ())
        (fun () ->
           let keeper_name = "interleave-keeper" in
           let trace_id = "trace-agent_core-masc-interleaving" in
           let turn = 7 in
           let acc =
             Trajectory.create_accumulator ~masc_root:base_dir ~keeper_name
               ~trace_id ()
           in
           Keeper_agent_run_thinking_trajectory.persist_response_content
             ~keeper_name ~trajectory_acc:(Some acc) ~turn
             [ thinking_before_read ];
           check bool "first entry accepted" true
             (Trajectory.record_entry acc
                (trajectory_entry_of_provider_call ~ts:1.1 ~turn ~round:1 first) = Trajectory.Recorded);
           (match Trajectory.flush_pending acc with
            | Trajectory_buffer.Flushed {rows=1; cleanup_failure=None} -> ()
            | state -> failf "interleaved tool append not acknowledged: %s"
                (Trajectory_buffer.outcome_label state));
           Keeper_agent_run_thinking_trajectory.persist_response_content
             ~keeper_name ~trajectory_acc:(Some acc) ~turn
             [ thinking_before_done ];
           check bool "second entry accepted" true
             (Trajectory.record_entry acc
                (trajectory_entry_of_provider_call ~ts:1.3 ~turn ~round:2 second) = Trajectory.Recorded);
           (match Trajectory.flush_pending acc with
            | Trajectory_buffer.Flushed {rows=1; cleanup_failure=None} -> ()
            | state -> failf "interleaved tool append not acknowledged: %s"
                (Trajectory_buffer.outcome_label state));
           check (list string) "MASC trajectory JSONL keeps interleaved facts"
             [ "thinking:[withheld]"
             ; "tool:masc_board_list"
             ; "thinking:[withheld]"
             ; "tool:keeper_task_done"
             ]
             (Trajectory.read_all_lines ~masc_root:base_dir ~keeper_name
                ~trace_id
              |> List.map trajectory_interleaving_label))
  | _ -> failf "expected two projected tool calls, got %d" (List.length calls)

let test_keeper_stream_bridge_ignores_replayed_tool_start () =
  let open Agent_core.Types in
  let events =
    translate_agent_core_stream_events
      [
        ContentBlockStart
          { index = 2;
            content_type = "tool_use";
            tool_id = Some "tc-repeat";
            tool_name = Some "keeper_memory_search" };
        ContentBlockStart
          { index = 2;
            content_type = "tool_use";
            tool_id = Some "tc-repeat";
            tool_name = Some "keeper_memory_search" };
        ContentBlockDelta { index = 2; delta = InputJsonDelta "{\"q\":\"loop\"}" };
        ContentBlockStop { index = 2 };
      ]
  in
  check bool "no protocol error for replayed start" false
    (has_stream_protocol_error events);
  match events with
  | [ Keeper_chat_events.Agent_core_content_block_start
        { index = first_index; tool_call_id = Some first_block_id; _ };
      Keeper_chat_events.Tool_call_start { tool_call_id; tool_call_name; _ };
      Keeper_chat_events.Agent_core_content_block_start
        { index = replay_index; tool_call_id = Some replay_block_id; _ };
      Keeper_chat_events.Tool_call_args { tool_call_id = args_id; delta; _ };
      Keeper_chat_events.Agent_core_content_block_stop { index = stop_index };
      Keeper_chat_events.Tool_call_end { tool_call_id = end_id; _ } ] ->
      check int "first block index" 2 first_index;
      check string "first block tool id" "tc-repeat" first_block_id;
      check (option string) "tool id" (Some "tc-repeat") tool_call_id;
      check string "tool name" "keeper_memory_search" tool_call_name;
      check int "replay block index" 2 replay_index;
      check string "replay block tool id" "tc-repeat" replay_block_id;
      check (option string) "args id" (Some "tc-repeat") args_id;
      check string "args" "{\"q\":\"loop\"}" delta;
      check int "stop index" 2 stop_index;
      check (option string) "end id" (Some "tc-repeat") end_id
  | _ ->
      fail
        "expected replayed block start, one tool start, one args delta, and one end"

let test_keeper_stream_bridge_quarantines_duplicate_start_after_payload () =
  let open Agent_core.Types in
  let events =
    translate_agent_core_stream_events
      [ ContentBlockStart
          { index = 2
          ; content_type = "tool_use"
          ; tool_id = Some "tc-ambiguous"
          ; tool_name = Some "Read"
          }
      ; ContentBlockDelta { index = 2; delta = InputJsonDelta "{\"path\":" }
      ; ContentBlockStart
          { index = 2
          ; content_type = "tool_use"
          ; tool_id = Some "tc-ambiguous"
          ; tool_name = Some "Read"
          }
      ]
  in
  match List.rev events with
  | Keeper_chat_events.Agent_core_stream_protocol_error error :: _ ->
    check string "typed ambiguous start" "tool_start_duplicate_index"
      (Keeper_chat_events.stream_protocol_error_kind_to_string error.kind);
    (match error.quarantined_occurrence with
     | Some occurrence ->
       check int "ambiguous start scope" 0 occurrence.stream_scope;
       check int "ambiguous start block" 2 occurrence.block_index
     | None -> fail "ambiguous repeated start did not quarantine its occurrence")
  | _ -> fail "ambiguous repeated start emitted no terminal protocol error"

let test_keeper_stream_bridge_quarantines_args_after_stop () =
  let open Agent_core.Types in
  let events =
    translate_agent_core_stream_events
      [ ContentBlockStart
          { index = 2
          ; content_type = "tool_use"
          ; tool_id = Some "tc-late"
          ; tool_name = Some "Read"
          }
      ; ContentBlockDelta { index = 2; delta = InputJsonSnapshot "{}" }
      ; ContentBlockStop { index = 2 }
      ; ContentBlockDelta
          { index = 2; delta = InputJsonSnapshot "{\"late\":true}" }
      ]
  in
  match List.rev events with
  | Keeper_chat_events.Agent_core_stream_protocol_error error :: _ ->
    check string "typed late args" "tool_args_without_start"
      (Keeper_chat_events.stream_protocol_error_kind_to_string error.kind);
    (match error.quarantined_occurrence with
     | Some occurrence ->
       check int "late args scope" 0 occurrence.stream_scope;
       check int "late args block" 2 occurrence.block_index
     | None -> fail "late args did not quarantine the closed occurrence")
  | _ -> fail "late args emitted no terminal protocol error"

let test_keeper_stream_bridge_terminalizes_superseded_attempt_tool () =
  let open Agent_core.Types in
  let base_dir = temp_base_path "gate-keeper-stream-attempt-boundary" in
  Fun.protect
    ~finally:(fun () -> try remove_tree base_dir with _ -> ())
    (fun () ->
       let redact_text text = text in
       let first =
         Keeper_chat_agent_core_stream_bridge.translate ~redact_text ~base_dir
           ~stream_scope:0
           (Keeper_chat_agent_core_stream_bridge.empty_state ())
           (ContentBlockStart
              { index = 0
              ; content_type = "tool_use"
              ; tool_id = Some "tc-first-attempt"
              ; tool_name = Some "Read"
              })
       in
       let superseded =
         Keeper_chat_agent_core_stream_bridge.start_runtime_attempt
           ~previous_scope:Keeper_chat_events.Abandon_previous_scope
           first.bridge_state
       in
       (match superseded.chat_events with
        | [ Keeper_chat_events.Agent_core_stream_protocol_error error
          ; Keeper_chat_events.Agent_core_runtime_attempt_started _
          ] ->
          check string "typed attempt terminal" "tool_attempt_superseded"
            (Keeper_chat_events.stream_protocol_error_kind_to_string error.kind);
          (match error.quarantined_occurrence with
           | Some occurrence ->
             check int "superseded scope" 0 occurrence.stream_scope;
             check int "superseded block" 0 occurrence.block_index
           | None -> fail "superseded attempt did not name its exact occurrence")
        | _ -> fail "attempt boundary did not terminalize the open tool");
       let fallback =
         Keeper_chat_agent_core_stream_bridge.translate ~redact_text ~base_dir
           ~stream_scope:1 superseded.bridge_state
           (ContentBlockStart
              { index = 0
              ; content_type = "tool_use"
              ; tool_id = Some "tc-fallback"
              ; tool_name = Some "Write"
              })
       in
       check bool "fallback scope opens an independent tool" true
         (List.exists
            (function
              | Keeper_chat_events.Tool_call_start
                  { occurrence; tool_call_id = Some "tc-fallback"; _ } ->
                occurrence.stream_scope = 1
              | _ -> false)
            fallback.chat_events))

let test_keeper_stream_bridge_preserves_authoritative_attempt_tool () =
  let open Agent_core.Types in
  let base_dir = temp_base_path "gate-keeper-stream-sealed-attempt-boundary" in
  Fun.protect
    ~finally:(fun () -> try remove_tree base_dir with _ -> ())
    (fun () ->
       let redact_text text = text in
       let translate state event =
         Keeper_chat_agent_core_stream_bridge.translate ~redact_text ~base_dir
           ~stream_scope:0 state event
       in
       let started =
         translate (Keeper_chat_agent_core_stream_bridge.empty_state ())
           (ContentBlockStart
              { index = 0
              ; content_type = "tool_use"
              ; tool_id = Some "tc-sealed-attempt"
              ; tool_name = Some "Read"
              })
       in
       let finalized =
         translate started.bridge_state (ContentBlockStop { index = 0 })
       in
       let preserved =
         Keeper_chat_agent_core_stream_bridge.start_runtime_attempt
           ~previous_scope:Keeper_chat_events.Preserve_previous_scope
           finalized.bridge_state
       in
       match preserved.chat_events with
       | [ Keeper_chat_events.Agent_core_runtime_attempt_started _ ] -> ()
       | _ -> fail "authoritative prior tool was quarantined at fallback boundary")

let test_keeper_stream_bridge_does_not_requarantine_failed_attempt_tool () =
  let open Agent_core.Types in
  let base_dir = temp_base_path "gate-keeper-stream-failed-attempt-boundary" in
  Fun.protect
    ~finally:(fun () -> try remove_tree base_dir with _ -> ())
    (fun () ->
       let redact_text text = text in
       let translate state event =
         Keeper_chat_agent_core_stream_bridge.translate ~redact_text ~base_dir
           ~stream_scope:0 state event
       in
       List.iter
         (fun (label, failure_event) ->
            let started =
              translate (Keeper_chat_agent_core_stream_bridge.empty_state ())
                (ContentBlockStart
                   { index = 0
                   ; content_type = "tool_use"
                   ; tool_id = Some ("tc-" ^ label)
                   ; tool_name = Some "Read"
                   })
            in
            let finalized =
              translate started.bridge_state (ContentBlockStop { index = 0 })
            in
            let failed = translate finalized.bridge_state failure_event in
            let quarantines =
              List.filter
                (function
                  | Keeper_chat_events.Agent_core_stream_protocol_error
                      { quarantined_occurrence = Some _; _ } -> true
                  | _ -> false)
                failed.chat_events
            in
            check int (label ^ " first quarantine count") 1
              (List.length quarantines);
            let fallback =
              Keeper_chat_agent_core_stream_bridge.start_runtime_attempt
                ~previous_scope:Keeper_chat_events.Abandon_previous_scope
                failed.bridge_state
            in
            match fallback.chat_events with
            | [ Keeper_chat_events.Agent_core_runtime_attempt_started _ ] -> ()
            | _ -> fail (label ^ " re-quarantined the same occurrence"))
         [ ( "sse-error"
           , SSEError
               { message = "provider failed"
               ; error_type = Some "server_error"
               ; provider_status = None
               ; report = Provider_stated
               ; raw = {|{"error":"provider failed"}|}
               } )
         ; "incomplete", StreamIncomplete { reason = "max_output_tokens" }
         ])

let test_keeper_stream_bridge_freezes_late_events_after_incomplete () =
  let open Agent_core.Types in
  let base_dir = temp_base_path "gate-keeper-stream-incomplete-late-events" in
  Fun.protect
    ~finally:(fun () -> try remove_tree base_dir with _ -> ())
    (fun () ->
       let redact_text text = text in
       let translate ~stream_scope state event =
         Keeper_chat_agent_core_stream_bridge.translate ~redact_text ~base_dir
           ~stream_scope state event
       in
       let started =
         translate ~stream_scope:0
           (Keeper_chat_agent_core_stream_bridge.empty_state ())
           (ContentBlockStart
              { index = 0
              ; content_type = "tool_use"
              ; tool_id = Some "tc-incomplete"
              ; tool_name = Some "Read"
              })
       in
       let finalized =
         translate ~stream_scope:0 started.bridge_state
           (ContentBlockStop { index = 0 })
       in
       let failed =
         translate ~stream_scope:0 finalized.bridge_state
           (StreamIncomplete { reason = "max_output_tokens" })
       in
       let first_quarantine =
         List.find_map
           (function
             | Keeper_chat_events.Agent_core_stream_protocol_error
                 ({ quarantined_occurrence = Some _; _ } as error) -> Some error
             | _ -> None)
           failed.chat_events
       in
       (match first_quarantine with
        | Some { kind = Keeper_chat_events.Sse_stream_incomplete; _ } -> ()
        | Some _ -> fail "incomplete stream recorded the wrong first quarantine kind"
        | None -> fail "incomplete stream did not quarantine the finalized tool");
       let terminalized =
         translate ~stream_scope:0 failed.bridge_state
           (MessageDelta { stop_reason = Some EndTurn; usage = None })
       in
       let late_events =
         [ ContentBlockDelta
             { index = 0; delta = InputJsonDelta {|{"late":true}|} }
         ; ContentBlockStart
             { index = 0
             ; content_type = "tool_use"
             ; tool_id = Some "tc-incomplete"
             ; tool_name = Some "Read"
             }
         ; ContentBlockDelta { index = 0; delta = TextDelta "late" }
         ; ContentBlockStop { index = 0 }
         ]
       in
       let after_late =
         List.fold_left
           (fun state event ->
              let rejected = translate ~stream_scope:0 state event in
              check int "late event is suppressed after first quarantine" 0
                (List.length rejected.chat_events);
              rejected.bridge_state)
           terminalized.bridge_state late_events
       in
       let fallback =
         Keeper_chat_agent_core_stream_bridge.start_runtime_attempt
           ~previous_scope:Keeper_chat_events.Abandon_previous_scope after_late
       in
       (match fallback.chat_events with
        | [ Keeper_chat_events.Agent_core_runtime_attempt_started _ ] -> ()
        | _ -> fail "fallback re-quarantined an already frozen occurrence");
       let fresh =
         translate ~stream_scope:1 fallback.bridge_state
           (ContentBlockStart
              { index = 0
              ; content_type = "tool_use"
              ; tool_id = Some "tc-fallback-fresh"
              ; tool_name = Some "Write"
              })
       in
       check bool "fallback scope reuses the index independently" true
         (List.exists
            (function
              | Keeper_chat_events.Tool_call_start
                  { occurrence; tool_call_id = Some "tc-fallback-fresh"; _ } ->
                occurrence.stream_scope = 1 && occurrence.block_index = 0
              | _ -> false)
            fresh.chat_events))

let test_keeper_stream_bridge_terminal_quarantine_is_write_once () =
  let open Agent_core.Types in
  let base_dir = temp_base_path "gate-keeper-stream-terminal-quarantine" in
  Fun.protect
    ~finally:(fun () -> try remove_tree base_dir with _ -> ())
    (fun () ->
       let redact_text text = text in
       let translate state event =
         Keeper_chat_agent_core_stream_bridge.translate ~redact_text ~base_dir
           ~stream_scope:0 state event
       in
       let started =
         translate (Keeper_chat_agent_core_stream_bridge.empty_state ())
           (ContentBlockStart
              { index = 0
              ; content_type = "tool_use"
              ; tool_id = Some "tc-terminal"
              ; tool_name = Some "Read"
              })
       in
       let finalized =
         translate started.bridge_state (ContentBlockStop { index = 0 })
       in
       let terminal =
         translate finalized.bridge_state
           (MessageDelta { stop_reason = Some EndTurn; usage = None })
       in
       let first_late =
         translate terminal.bridge_state
           (ContentBlockDelta
              { index = 0; delta = InputJsonDelta {|{"late":true}|} })
       in
       (match first_late.chat_events with
        | [ Keeper_chat_events.Agent_core_stream_protocol_error
                { kind = Keeper_chat_events.Stream_event_after_terminal
                ; quarantined_occurrence = Some occurrence
                ; _
                }
          ] ->
          check int "terminal quarantine scope" 0 occurrence.stream_scope;
          check int "terminal quarantine block" 0 occurrence.block_index
        | _ -> fail "first terminal violation did not quarantine exactly once");
       let second_late =
         translate first_late.bridge_state (ContentBlockStop { index = 0 })
       in
       check int "second terminal violation is frozen" 0
         (List.length second_late.chat_events))

let test_keeper_stream_bridge_quarantines_transport_failed_scope () =
  let open Agent_core.Types in
  let base_dir = temp_base_path "gate-keeper-stream-transport-failure" in
  Fun.protect
    ~finally:(fun () -> try remove_tree base_dir with _ -> ())
    (fun () ->
       let redact_text text = text in
       let run events =
         List.fold_left
           (fun state event ->
              (Keeper_chat_agent_core_stream_bridge.translate ~redact_text
                 ~base_dir ~stream_scope:0 state event).bridge_state)
           (Keeper_chat_agent_core_stream_bridge.empty_state ())
           events
       in
       List.iter
         (fun (label, events) ->
            let failed =
              Keeper_chat_agent_core_stream_bridge.fail_stream (run events)
                ~reason:"transport failed"
            in
            match failed.chat_events with
            | [ Keeper_chat_events.Agent_core_stream_protocol_error error ] ->
              check string (label ^ " kind") "sse_stream_incomplete"
                (Keeper_chat_events.stream_protocol_error_kind_to_string
                   error.kind);
              check bool (label ^ " exact occurrence") true
                (Option.exists
                   (fun
                     (occurrence : Keeper_chat_events.tool_stream_occurrence)
                     -> occurrence.block_index = 0)
                   error.quarantined_occurrence)
            | _ -> fail (label ^ " did not quarantine one exact occurrence"))
         [ ( "active"
           , [ ContentBlockStart
                 { index = 0
                 ; content_type = "tool_use"
                 ; tool_id = Some "active"
                 ; tool_name = Some "Read"
                 }
             ] )
         ; ( "finalized"
           , [ ContentBlockStart
                 { index = 0
                 ; content_type = "tool_use"
                 ; tool_id = Some "finalized"
                 ; tool_name = Some "Read"
                 }
             ; ContentBlockStop { index = 0 }
             ] )
         ; ( "finalized in a stopped message"
           , [ MessageStart { id = "message"; model = "m"; usage = None }
             ; ContentBlockStart
                 { index = 0
                 ; content_type = "tool_use"
                 ; tool_id = Some "stopped"
                 ; tool_name = Some "Read"
                 }
             ; ContentBlockStop { index = 0 }
             ; MessageDelta { stop_reason = Some StopToolUse; usage = None }
             ; MessageStop
             ] )
         ])

(* A turn also fails with no provider stream open: the provider refused the
   request before streaming, or the failure came after the last response had
   stopped. [fail_stream] then has no stream to call incomplete. A stream that
   opened and never stopped is still reported once. *)
let test_keeper_stream_bridge_reports_an_incomplete_stream_only_when_one_was_open () =
  let open Agent_core.Types in
  let base_dir = temp_base_path "gate-keeper-stream-none-open" in
  Fun.protect
    ~finally:(fun () -> try remove_tree base_dir with _ -> ())
    (fun () ->
       let redact_text text = text in
       let run events =
         List.fold_left
           (fun state event ->
              (Keeper_chat_agent_core_stream_bridge.translate ~redact_text
                 ~base_dir ~stream_scope:0 state event).bridge_state)
           (Keeper_chat_agent_core_stream_bridge.empty_state ())
           events
       in
       let stream_errors_of state =
         (Keeper_chat_agent_core_stream_bridge.fail_stream state ~reason:"turn failed").chat_events
         |> List.filter_map (function
           | Keeper_chat_events.Agent_core_stream_protocol_error error ->
             Some (Keeper_chat_events.stream_protocol_error_kind_to_string error.kind)
           | _ -> None)
       in
       let stream_errors events = stream_errors_of (run events) in
       let message_start = MessageStart { id = "message"; model = "m"; usage = None } in
       check (list string) "refused before any stream" [] (stream_errors []);
       check (list string) "failed after the last response stopped" []
         (stream_errors
            [ Connected
            ; message_start
            ; ContentBlockStart
                { index = 0; content_type = "text"; tool_id = None; tool_name = None }
            ; ContentBlockDelta { index = 0; delta = TextDelta "done" }
            ; ContentBlockStop { index = 0 }
            ; MessageDelta { stop_reason = Some EndTurn; usage = None }
            ; MessageStop
            ]);
       check (list string) "connected and never started" [ "sse_stream_incomplete" ]
         (stream_errors [ Connected ]);
       check (list string) "started and never stopped" [ "sse_stream_incomplete" ]
         (stream_errors [ Connected; message_start ]);
       (* The provider named its stop reason and the message never stopped:
          the bridge cannot tell this from a stream that was cut there. *)
       check (list string) "stop reason seen and never stopped" [ "sse_stream_incomplete" ]
         (stream_errors
            [ Connected
            ; message_start
            ; MessageDelta { stop_reason = Some EndTurn; usage = None }
            ]);
       (* The usual shape of a refusal on a later request: the response before
          it stopped and its tool has its result. *)
       let stopped_with_a_tool =
         run
           [ Connected
           ; message_start
           ; ContentBlockStart
               { index = 0
               ; content_type = "tool_use"
               ; tool_id = Some "committed"
               ; tool_name = Some "Read"
               }
           ; ContentBlockStop { index = 0 }
           ; MessageDelta { stop_reason = Some StopToolUse; usage = None }
           ; MessageStop
           ]
       in
       check (list string) "the response stopped and its tool has its result" []
         (stream_errors_of
            (Keeper_chat_agent_core_stream_bridge.record_tool_result
               stopped_with_a_tool
               { stream_scope = 0; provider_message_id = Some "message"; block_index = 0 }));
       (* A new runtime attempt starts with no stream of its own. *)
       check (list string) "a new attempt that was refused before any stream" []
         (stream_errors_of
            (Keeper_chat_agent_core_stream_bridge.start_runtime_attempt
               ~previous_scope:Keeper_chat_events.Abandon_previous_scope
               (run [ Connected; message_start ])).bridge_state))

let test_keeper_stream_bridge_reports_a_stream_left_open_at_an_attempt_boundary () =
  let open Agent_core.Types in
  let base_dir = temp_base_path "gate-keeper-stream-left-open" in
  Fun.protect
    ~finally:(fun () -> try remove_tree base_dir with _ -> ())
    (fun () ->
       let redact_text text = text in
       let run events =
         List.fold_left
           (fun state event ->
              (Keeper_chat_agent_core_stream_bridge.translate ~redact_text
                 ~base_dir ~stream_scope:0 state event).bridge_state)
           (Keeper_chat_agent_core_stream_bridge.empty_state ())
           events
       in
       (* What the boundary records before the new attempt starts: each stream
          error's kind and whether it names a tool occurrence. *)
       let boundary previous_scope state =
         let started =
           Keeper_chat_agent_core_stream_bridge.start_runtime_attempt ~previous_scope state
         in
         (match List.rev started.chat_events with
          | Keeper_chat_events.Agent_core_runtime_attempt_started _ :: _ -> ()
          | _ -> fail "the attempt start is not the last event of its boundary");
         List.filter_map
           (function
             | Keeper_chat_events.Agent_core_stream_protocol_error error ->
               Some
                 ( Keeper_chat_events.stream_protocol_error_kind_to_string error.kind
                 , Option.is_some error.quarantined_occurrence )
             | _ -> None)
           started.chat_events
       in
       let abandoned = boundary Keeper_chat_events.Abandon_previous_scope in
       let errors = list (pair string bool) in
       let message_start = MessageStart { id = "message"; model = "m"; usage = None } in
       let tool_block =
         [ ContentBlockStart
             { index = 0
             ; content_type = "tool_use"
             ; tool_id = Some "tool"
             ; tool_name = Some "Read"
             }
         ; ContentBlockStop { index = 0 }
         ]
       in
       let committed state =
         Keeper_chat_agent_core_stream_bridge.record_tool_result state
           { stream_scope = 0; provider_message_id = Some "message"; block_index = 0 }
       in
       check errors "a stream left open is reported, with no tool named"
         [ "sse_stream_incomplete", false ]
         (abandoned (run [ Connected; message_start ]));
       check errors "connected and never started" [ "sse_stream_incomplete", false ]
         (abandoned (run [ Connected ]));
       check errors "an attempt that opened no stream" [] (abandoned (run []));
       check errors "a response that stopped" []
         (abandoned
            (run
               [ Connected
               ; message_start
               ; MessageDelta { stop_reason = Some EndTurn; usage = None }
               ; MessageStop
               ]));
       (* The attempt reported its own failure: one diagnosis is enough. *)
       check errors "a stream that timed out" []
         (abandoned (run [ Connected; message_start; Timeout "no bytes" ]));
       check errors "a stream the provider declared incomplete" []
         (abandoned (run [ Connected; message_start; StreamIncomplete { reason = "cut" } ]));
       (* The accumulator sealed the scope: nothing of it is abandoned. *)
       check errors "a preserved scope" []
         (boundary Keeper_chat_events.Preserve_previous_scope (run [ Connected; message_start ]));
       (* A tool without a result is superseded and names its occurrence. *)
       check errors "an open stream with a tool that has no result"
         [ "tool_attempt_superseded", true ]
         (abandoned (run ([ Connected; message_start ] @ tool_block)));
       (* A tool that has its result stays: only the stream is reported. *)
       check errors "an open stream whose tool has its result"
         [ "sse_stream_incomplete", false ]
         (abandoned (committed (run ([ Connected; message_start ] @ tool_block))));
       check errors "a stopped response whose tool has its result" []
         (abandoned
            (committed
               (run
                  ([ Connected; message_start ]
                   @ tool_block
                   @ [ MessageDelta { stop_reason = Some StopToolUse; usage = None }
                     ; MessageStop
                     ]))));
       (* The provider named its stop reason and the message never stopped. *)
       check errors "a stop reason and no stop" [ "sse_stream_incomplete", false ]
         (abandoned
            (run
               [ Connected
               ; message_start
               ; MessageDelta { stop_reason = Some EndTurn; usage = None }
               ]));
       (* Two tools, the first with its result: only the second is superseded. *)
       let second_tool_block =
         [ ContentBlockStart
             { index = 1
             ; content_type = "tool_use"
             ; tool_id = Some "second"
             ; tool_name = Some "Read"
             }
         ; ContentBlockStop { index = 1 }
         ]
       in
       let mixed =
         Keeper_chat_agent_core_stream_bridge.start_runtime_attempt
           ~previous_scope:Keeper_chat_events.Abandon_previous_scope
           (committed (run ([ Connected; message_start ] @ tool_block @ second_tool_block)))
       in
       check (list int) "only the tool without a result is superseded" [ 1 ]
         (List.filter_map
            (function
              | Keeper_chat_events.Agent_core_stream_protocol_error
                  { kind = Keeper_chat_events.Tool_attempt_superseded
                  ; quarantined_occurrence = Some occurrence
                  ; _
                  } -> Some occurrence.block_index
              | _ -> None)
            mixed.chat_events);
       (* Text that was still streaming is ended before the next attempt
          starts, after the stream error. *)
       let left_open =
         Keeper_chat_agent_core_stream_bridge.start_runtime_attempt
           ~previous_scope:Keeper_chat_events.Abandon_previous_scope
           (run
              [ Connected
              ; message_start
              ; ContentBlockStart
                  { index = 0; content_type = "text"; tool_id = None; tool_name = None }
              ; ContentBlockDelta { index = 0; delta = TextDelta "partial" }
              ])
       in
       check (list string) "open text is ended between the error and the attempt start"
         [ "stream error"; "content ended"; "attempt started" ]
         (List.filter_map
            (function
              | Keeper_chat_events.Agent_core_stream_protocol_error _ -> Some "stream error"
              | Keeper_chat_events.Model_content_activity
                  { state = Keeper_chat_events.Content_ended; _ } -> Some "content ended"
              | Keeper_chat_events.Agent_core_runtime_attempt_started _ -> Some "attempt started"
              | _ -> None)
            left_open.chat_events);
       (* The accumulator, not the caller, decides that the scope is abandoned:
          its second attempt finds the first one's scope unsealed. *)
       let accum = Keeper_stream_tool_accum.create () in
       let first_disposition = Keeper_stream_tool_accum.start_runtime_attempt accum in
       let streamed =
         List.fold_left
           (fun state event ->
              Keeper_stream_tool_accum.on_event accum event;
              (Keeper_chat_agent_core_stream_bridge.translate ~redact_text ~base_dir
                 ~stream_scope:(Keeper_stream_tool_accum.current_stream_scope accum)
                 state event).bridge_state)
           (Keeper_chat_agent_core_stream_bridge.start_runtime_attempt
              ~previous_scope:first_disposition
              (Keeper_chat_agent_core_stream_bridge.empty_state ())).bridge_state
           [ Connected; message_start ]
       in
       check errors "the accumulator's own disposition for an unsealed open stream"
         [ "sse_stream_incomplete", false ]
         (boundary (Keeper_stream_tool_accum.start_runtime_attempt accum) streamed))

let test_keeper_stream_bridge_terminalizes_conflicting_message_tool () =
  let open Agent_core.Types in
  let events =
    translate_agent_core_stream_events
      [ MessageStart { id = "message-a"; model = "m"; usage = None }
      ; ContentBlockStart
          { index = 0
          ; content_type = "tool_use"
          ; tool_id = Some "tc-message"
          ; tool_name = Some "Read"
          }
      ; ContentBlockDelta { index = 0; delta = InputJsonDelta "{\"path\":" }
      ; MessageStart { id = "message-b"; model = "m"; usage = None }
      ]
  in
  let error =
    List.find_map
      (function
        | Keeper_chat_events.Agent_core_stream_protocol_error error
          when error.kind = Keeper_chat_events.Tool_message_start_conflict ->
          Some error.quarantined_occurrence
        | _ -> None)
      events
  in
  match error with
  | None -> fail "conflicting MessageStart left its open tool unterminated"
  | Some quarantined_occurrence ->
    (match quarantined_occurrence with
     | Some occurrence ->
       check int "message conflict scope" 0 occurrence.stream_scope;
       check int "message conflict block" 0 occurrence.block_index
     | None -> fail "message conflict did not name the exact tool occurrence")

let test_keeper_stream_bridge_rejects_replayed_tool_name_drift () =
  let open Agent_core.Types in
  let events =
    translate_agent_core_stream_events
      [
        ContentBlockStart
          { index = 2;
            content_type = "tool_use";
            tool_id = Some "tc-repeat";
            tool_name = Some "keeper_memory_search" };
        ContentBlockStart
          { index = 2;
            content_type = "tool_use";
            tool_id = Some "tc-repeat";
            tool_name = Some "masc_board_list" };
      ]
  in
  match events with
  | [ Keeper_chat_events.Agent_core_content_block_start
        { tool_call_id = Some first_block_id;
          tool_call_name = Some first_block_name;
          _ };
      Keeper_chat_events.Tool_call_start
        { tool_call_id = first_start_id; tool_call_name = first_start_name; _ };
      Keeper_chat_events.Agent_core_content_block_start
        { tool_call_id = Some replay_block_id;
          tool_call_name = Some replay_block_name;
          _ };
      Keeper_chat_events.Agent_core_stream_protocol_error
        { kind;
          index = Some index;
          tool_call_id = Some error_tool_id;
          reason = Some reason;
          _ } ] ->
      check string "first block id" "tc-repeat" first_block_id;
      check string "first block name" "keeper_memory_search" first_block_name;
      check (option string) "first start id" (Some "tc-repeat") first_start_id;
      check string "first start name" "keeper_memory_search" first_start_name;
      check string "replay block id" "tc-repeat" replay_block_id;
      check string "replay block name" "masc_board_list" replay_block_name;
      check string "kind" "tool_start_duplicate_index"
        (Keeper_chat_events.stream_protocol_error_kind_to_string kind);
      check int "index" 2 index;
      check string "error tool id" "tc-repeat" error_tool_id;
      check bool "reason names original tool" true
        (string_contains reason "existing tool tc-repeat/keeper_memory_search");
      check bool "reason names incoming tool" true
        (string_contains reason "incoming tool tc-repeat/masc_board_list")
  | _ ->
      fail
        "expected same-id different-name tool start replay to fail closed"

let test_keeper_stream_bridge_rejects_conflicting_tool_index_reuse () =
  let open Agent_core.Types in
  let events =
    translate_agent_core_stream_events
      [
        ContentBlockStart
          { index = 2;
            content_type = "tool_use";
            tool_id = Some "tc-first";
            tool_name = Some "keeper_memory_search" };
        ContentBlockDelta { index = 2; delta = InputJsonDelta "{\"q\":\"first\"}" };
        ContentBlockStart
          { index = 2;
            content_type = "tool_use";
            tool_id = Some "tc-second";
            tool_name = Some "keeper_memory_search" };
        ContentBlockDelta { index = 2; delta = InputJsonDelta "{\"q\":\"second\"}" };
        ContentBlockStop { index = 2 };
      ]
  in
  check bool "protocol error for conflicting reused index" true
    (has_stream_protocol_error events);
  match events with
  | [ Keeper_chat_events.Agent_core_content_block_start
        { index = first_block_index; tool_call_id = Some first_block_id; _ };
      Keeper_chat_events.Tool_call_start { tool_call_id = first_start; _ };
      Keeper_chat_events.Tool_call_args { tool_call_id = first_args; delta = args_a; _ };
      Keeper_chat_events.Agent_core_content_block_start
        { index = second_block_index; tool_call_id = Some second_block_id; _ };
      Keeper_chat_events.Agent_core_stream_protocol_error
        { kind = duplicate_kind;
          index = Some duplicate_index;
          tool_call_id = Some duplicate_tool_id;
          reason = Some duplicate_reason;
          _ } ] ->
      check int "first block index" 2 first_block_index;
      check string "first block id" "tc-first" first_block_id;
      check (option string) "first start" (Some "tc-first") first_start;
      check (option string) "first args id" (Some "tc-first") first_args;
      check string "first args" "{\"q\":\"first\"}" args_a;
      check int "second block index" 2 second_block_index;
      check string "second block id" "tc-second" second_block_id;
      check string "duplicate kind" "tool_start_duplicate_index"
        (Keeper_chat_events.stream_protocol_error_kind_to_string
           duplicate_kind);
      check int "duplicate index" 2 duplicate_index;
      check string "duplicate tool id" "tc-first" duplicate_tool_id;
      check bool "duplicate reason names incoming tool" true
        (string_contains duplicate_reason "incoming tool tc-second")
  | _ ->
      fail
        "expected conflicting reused-index tool start to fail closed without forged tool events"

let test_keeper_stream_bridge_isolates_tool_blocks_across_messages () =
  let open Agent_core.Types in
  (* Block indices may restart only after Agent Core successfully seals the
     provider call. [stream_scope = 1] below is that exact boundary; MessageStop
     alone does not mint it. *)
  let events =
    let base_dir = temp_base_path "gate-keeper-stream-scope" in
    Fun.protect ~finally:(fun () -> try remove_tree base_dir with _ -> ())
      (fun () ->
         let redact_text text = text in
         let scoped_events =
           [ 0, ContentBlockStart
          { index = 2;
            content_type = "tool_use";
            tool_id = Some "call_first";
            tool_name = Some "keeper_tasks_audit" }
           ; 0, ContentBlockDelta
               { index = 2; delta = InputJsonDelta "{\"a\":1}" }
           ; 0, MessageDelta { stop_reason = Some StopToolUse; usage = None }
           ; 0, MessageStop
           ; 1, ContentBlockStart
          { index = 2;
            content_type = "tool_use";
            tool_id = Some "call_second";
            tool_name = Some "keeper_tasks_audit" }
           ; 1, ContentBlockDelta
               { index = 2; delta = InputJsonDelta "{\"b\":2}" }
           ]
         in
         let _, reversed =
           List.fold_left
             (fun (state, reversed) (stream_scope, event) ->
                let translated =
                  Keeper_chat_agent_core_stream_bridge.translate ~redact_text
                    ~base_dir ~stream_scope state event
                in
                translated.bridge_state,
                List.rev_append translated.chat_events reversed)
             (Keeper_chat_agent_core_stream_bridge.empty_state (), [])
             scoped_events
         in
         List.rev reversed)
  in
  check bool "no protocol error across message boundary" false
    (has_stream_protocol_error events);
  let tool_starts =
    List.filter_map
      (function
        | Keeper_chat_events.Tool_call_start { tool_call_id; _ } -> tool_call_id
        | _ -> None)
      events
  in
  check (list string) "both messages start their tool cleanly"
    [ "call_first"; "call_second" ] tool_starts;
  let tool_ends =
    List.filter_map
      (function
        | Keeper_chat_events.Tool_call_end { tool_call_id; _ } -> tool_call_id
        | _ -> None)
      events
  in
  check bool "message-1 tool closed at MessageStop" true
    (List.mem "call_first" tool_ends);
  let second_args =
    List.filter_map
      (function
        | Keeper_chat_events.Tool_call_args
            { tool_call_id = Some "call_second"; delta; _ } ->
            Some delta
        | _ -> None)
      events
  in
  check (list string) "message-2 args routed to its own fresh block"
    [ "{\"b\":2}" ] second_args

let stream_text_deltas events =
  List.filter_map
    (function Keeper_chat_events.Text_delta {text=text; _} -> Some text | _ -> None)
    events

let resolve_canonical_agent_core_stream_events events =
  let acc = Agent_core.Llm_provider.Complete_stream_acc.create_stream_acc () in
  let canonical =
    List.filter_map
      (fun event ->
         match Agent_core.Llm_provider.Complete_stream_acc.resolve_event acc event with
         | Agent_core.Types.Stream_event_accepted event -> Some event
         | Agent_core.Types.Stream_event_suppressed -> None
         | Agent_core.Types.Stream_event_rejected _ ->
           fail "text fixture was rejected by canonical stream state")
      events
  in
  acc, canonical

let translate_canonical_agent_core_stream_events events =
  let _, canonical = resolve_canonical_agent_core_stream_events events in
  translate_agent_core_stream_events canonical

let test_keeper_stream_bridge_text_delta_passthrough_incremental () =
  let open Agent_core.Types in
  let events =
    translate_canonical_agent_core_stream_events
      [
        ContentBlockStart
          { index = 0; content_type = "text"; tool_id = None; tool_name = None };
        ContentBlockDelta { index = 0; delta = TextDelta "Hello" };
        ContentBlockDelta { index = 0; delta = TextDelta "" };
        ContentBlockDelta { index = 0; delta = TextDelta " world" };
        ContentBlockStart
          { index = 1; content_type = "text"; tool_id = None; tool_name = None };
        ContentBlockDelta { index = 1; delta = TextDelta "second block" };
      ]
  in
  check (list string) "incremental deltas pass through in order"
    [ "Hello"; ""; " world"; "second block" ]
    (stream_text_deltas events);
  check (list (option int)) "bridge stamps its allocated scope on every text chunk"
    [Some 0; Some 0; Some 0; Some 0]
    (List.filter_map (function Keeper_chat_events.Text_delta {response; _} ->
       Some (match response with Observed_response owner -> Some owner.response_scope | Server_text -> None) | _ -> None) events)

let test_keeper_stream_pipeline_reconciles_cumulative_snapshot_once () =
  let open Agent_core.Types in
  (* Canonical normalization happens before the bridge. The repeated suffix
     value intentionally equals the first accepted delta ("ha") so a second
     normalization would incorrectly drop it. *)
  let acc, canonical =
    resolve_canonical_agent_core_stream_events
      [ ContentBlockStart
          { index = 0; content_type = "text"; tool_id = None; tool_name = None }
      ; ContentBlockDelta { index = 0; delta = TextDelta "ha" }
      ; ContentBlockDelta { index = 0; delta = TextSnapshot "haha" }
      ]
  in
  let events = translate_agent_core_stream_events canonical in
  check (list string) "cumulative snapshots forward only the new suffix"
    [ "ha"; "ha" ]
    (stream_text_deltas events);
  Agent_core.Llm_provider.Complete_stream_acc.accumulate_event acc
    (MessageDelta { stop_reason = Some EndTurn; usage = None });
  (match Agent_core.Llm_provider.Complete_stream_acc.finalize_stream_acc acc with
   | Ok { content = [ Text "haha" ]; _ } -> ()
   | Ok _ -> fail "canonical final response did not retain both accepted suffixes"
   | Error _ -> fail "canonical cumulative stream failed to finalize")

let test_keeper_stream_pipeline_drops_text_retransmission () =
  let open Agent_core.Types in
  (* A producer explicitly labels reconnect snapshots. Older/equal snapshots
     are safe to suppress; ordinary repeated TextDelta values still append. *)
  let events =
    translate_canonical_agent_core_stream_events
      [
        ContentBlockStart
          { index = 0; content_type = "text"; tool_id = None; tool_name = None };
        ContentBlockDelta { index = 0; delta = TextDelta "Hello" };
        ContentBlockDelta { index = 0; delta = TextDelta " world" };
        ContentBlockDelta { index = 0; delta = TextSnapshot "Hello" };
        ContentBlockDelta { index = 0; delta = TextSnapshot "Hello world" };
        ContentBlockDelta { index = 0; delta = TextDelta " again" };
      ]
  in
  check (list string) "retransmitted prefixes drop, new text still flows"
    [ "Hello"; " world"; " again" ]
    (stream_text_deltas events)

let test_keeper_stream_text_normalization_resets_per_response () =
  let open Agent_core.Types in
  (* Every provider response owns a fresh canonical accumulator. Reusing block
     index 0 in the next response cannot alias the first response's text. *)
  let events =
    translate_canonical_agent_core_stream_events
      [ ContentBlockStart
          { index = 0; content_type = "text"; tool_id = None; tool_name = None }
      ; ContentBlockDelta { index = 0; delta = TextDelta "abcdef" }
      ]
    @ translate_canonical_agent_core_stream_events
        [ ContentBlockStart
            { index = 0; content_type = "text"; tool_id = None; tool_name = None }
        ; ContentBlockDelta { index = 0; delta = TextDelta "abc" }
        ]
  in
  check (list string) "normalization state is response-scoped"
    [ "abcdef"; "abc" ]
    (stream_text_deltas events)

let test_keeper_stream_bridge_text_delta_appends_unrelated_overlap () =
  let open Agent_core.Types in
  (* A delta that shares neither an exact-prefix relation with the accumulated
     text is new content by the deterministic rule and passes through — the
     canonical state never guesses at partial overlaps. *)
  let events =
    translate_canonical_agent_core_stream_events
      [
        ContentBlockStart
          { index = 0; content_type = "text"; tool_id = None; tool_name = None };
        ContentBlockDelta { index = 0; delta = TextDelta "abc" };
        ContentBlockDelta { index = 0; delta = TextDelta "bcd" };
      ]
  in
  check (list string) "non-prefix delta appends verbatim"
    [ "abc"; "bcd" ]
    (stream_text_deltas events)

let rec make_dirs path =
  if not (Sys.file_exists path) then begin
    make_dirs (Filename.dirname path);
    Sys.mkdir path 0o755
  end

(* Two Codex [item/agentMessage/delta] chunks, each carrying half of a
   secret. The request runs them through its stream redactor and the bridge
   onto a bus whose hook appends to the operation journal, as a chat request
   does. What the journal stores and what the bus publishes are both
   redacted, and the text around the secret arrives whole. *)
let test_keeper_stream_journal_and_bus_redact_a_secret_split_across_deltas () =
  let open Agent_core.Types in
  let base_dir = temp_base_path "gate-keeper-split-secret" in
  Fun.protect ~finally:(fun () -> try remove_tree base_dir with _ -> ()) (fun () ->
    Eio_main.run @@ fun _env ->
    Eio.Switch.run @@ fun sw ->
    let keeper_name = "split-secret-keeper" in
    let secret = "split-across-codex-deltas-4821" in
    let secret_file = Filename.concat base_dir "secret.txt" in
    make_dirs base_dir;
    Out_channel.with_open_bin secret_file (fun oc -> output_string oc (secret ^ "\n"));
    let redaction =
      Keeper_secret_redaction.snapshot_with_additional_secret_files
        ~redact_identity_scalars:true ~additional_secret_files:[ secret_file ]
        ~base_path:base_dir ~keeper_name
    in
    let first = "Use split-across-" and second = "codex-deltas-4821 for the push." in
    check string "the second half alone passes per-delta redaction" second
      (Keeper_secret_redaction.redact_text redaction second);
    let journal =
      Keeper_chat_event_log.open_journal ~base_dir ~keeper_name
        ~operation_id:"kmsg-split-secret" ()
    in
    let bus =
      Keeper_chat_events.create
        ~recorder:{ sw; record = Keeper_chat_event_log.append_batch journal }
        ()
    in
    let stream_text = Keeper_stream_text_redaction.Scoped.create redaction in
    let publish_stream_events =
      Server_routes_http_keeper_stream.For_testing.publish_stream_events
        ~redact_text:(Keeper_secret_redaction.redact_text redaction)
        ~base_dir ~publish:(Keeper_chat_events.publish bus)
    in
    let bridge_state =
      List.fold_left
        (fun bridge_state event ->
           publish_stream_events bridge_state
             (Keeper_stream_text_redaction.Scoped.on_event stream_text ~stream_scope:0
                event))
        (Keeper_chat_agent_core_stream_bridge.empty_state ())
        [ MessageStart { id = "turn-1"; model = "codex"; usage = None }
        ; ContentBlockDelta { index = 0; delta = TextDelta first }
        ; ContentBlockDelta { index = 0; delta = TextDelta second }
        ; MessageDelta { stop_reason = Some EndTurn; usage = None }
        ; MessageStop
        ]
    in
    let (_ : Server_keeper_chat_turn.keeper_stream_bridge_state) =
      publish_stream_events bridge_state
        (Keeper_stream_text_redaction.Scoped.flush stream_text)
    in
    Keeper_chat_events.close bus;
    let rec published acc =
      match Keeper_chat_events.subscribe bus with
      | Keeper_chat_events.Next event -> published (event :: acc)
      | Keeper_chat_events.Closed -> List.rev acc
    in
    let journaled =
      match Keeper_chat_event_log.read_journal journal with
      | Ok entries ->
        List.map (fun (entry : Keeper_chat_event_log.journaled_event) -> entry.event) entries
      | Error _ -> fail "the operation journal could not be read back"
    in
    let expected = "Use [REDACTED] for the push." in
    check string "the bus publishes the text redacted" expected
      (String.concat "" (stream_text_deltas (published [])));
    check string "the journal stores the text redacted" expected
      (String.concat "" (stream_text_deltas journaled));
    let journal_bytes =
      read_file
        (Keeper_chat_event_log.journal_path ~base_dir ~keeper_name
           ~operation_id:"kmsg-split-secret")
    in
    check bool "no byte of the journal file holds the secret's second half" false
      (string_contains journal_bytes "codex-deltas-4821"))

let test_keeper_stream_bridge_surfaces_agent_core_message_metadata () =
  let open Agent_core.Types in
  let usage_start =
    { input_tokens = 10;
      output_tokens = 1;
      cache_creation_input_tokens = 3;
      cache_read_input_tokens = 4;
      cost_usd = None }
  in
  let usage_delta =
    { usage_start with output_tokens = 2; cost_usd = Some 0.125 }
  in
  let events =
    translate_agent_core_stream_events
      [
        MessageStart
          { id = "msg-agent_core-1"; model = "gpt-5.5"; usage = Some usage_start };
        MessageDelta
          { stop_reason = Some EndTurn
          ; usage = Some (Agent_core.Types.delta_usage_of_api_usage usage_delta)
          };
        MessageStop;
        Ping;
      ]
  in
  match events with
  | [ Keeper_chat_events.Agent_core_stream_message_start
        { content_generation=0; stream_scope = 0; provider_message_id; model; usage = Some start_usage };
      Keeper_chat_events.Agent_core_stream_message_delta
        {content_generation=0; stream_scope = 0; stop_reason = Some stop_reason; usage = Some delta_usage };
      Keeper_chat_events.Agent_core_stream_message_stop {response_generation=0; response_scope=0};
      Keeper_chat_events.Agent_core_stream_ping ] ->
      check string "provider message id" "msg-agent_core-1" provider_message_id;
      check string "model" "gpt-5.5" model;
      check int "start input tokens" 10 start_usage.input_tokens;
      check int "start total tokens" 11
        (Agent_core.Types.total_tokens start_usage);
      check int "cache creation tokens" 3
        start_usage.cache_creation_input_tokens;
      check string "stop reason" "end_turn"
        (Agent_core.Types.stop_reason_to_string stop_reason);
      check (option int) "delta output tokens" (Some 2) delta_usage.output_tokens;
      check (option int) "delta input tokens" (Some 10) delta_usage.input_tokens;
      check (option int) "delta cache read tokens" (Some 4)
        delta_usage.cache_read_input_tokens
  | _ -> fail "expected AGENT_CORE message lifecycle metadata events"

let test_keeper_stream_bridge_terminal_text_state_is_message_scoped () =
  let open Agent_core.Types in
  let message_start id =
    MessageStart { id; model = "provider-model"; usage = None }
  in
  let text_start =
    ContentBlockStart
      { index = 0; content_type = "text"; tool_id = None; tool_name = None }
  in
  let terminal = MessageDelta { stop_reason = Some EndTurn; usage = None } in
  let translate_scoped scoped_events =
    let base_dir = temp_base_path "gate-keeper-terminal-text-scope" in
    Fun.protect ~finally:(fun () -> try remove_tree base_dir with _ -> ())
      (fun () ->
         List.fold_left
           (fun state (stream_scope, event) ->
              (Keeper_chat_agent_core_stream_bridge.translate ~redact_text:Fun.id
                 ~base_dir ~stream_scope state event).bridge_state)
           (Keeper_chat_agent_core_stream_bridge.empty_state ())
           scoped_events)
  in
  let no_final_text =
    translate_scoped
      [ 0, message_start "intermediate"
      ; 0, text_start
      ; 0, ContentBlockDelta { index = 0; delta = TextDelta "working" }
      ; 0, terminal
      ; 0, MessageStop
      ; 1, message_start "terminal"
      ; 1, terminal
      ; 1, MessageStop
      ]
  in
  check bool "intermediate narration is not terminal text" false
    (Keeper_chat_agent_core_stream_bridge.terminal_message_had_text no_final_text);
  check (option int) "no terminal text has no identified scope" None
    (Keeper_chat_agent_core_stream_bridge.terminal_text_scope no_final_text);
  let _, open_final_text =
    translate_agent_core_stream
      [ message_start "terminal-open"
      ; text_start
      ; ContentBlockDelta { index = 0; delta = TextDelta "approved" }
      ]
  in
  check bool "open terminal message text is observable" true
    (Keeper_chat_agent_core_stream_bridge.terminal_message_had_text open_final_text);
  check (option int) "the open terminal text carries its scope" (Some 0)
    (Keeper_chat_agent_core_stream_bridge.terminal_text_scope open_final_text);
  let open_final_without_text =
    translate_scoped
      [ 0, message_start "intermediate"
      ; 0, text_start
      ; 0, ContentBlockDelta { index = 0; delta = TextDelta "working" }
      ; 0, terminal
      ; 0, MessageStop
      ; 1, message_start "terminal-open-empty"
      ]
  in
  check bool "new open message resets prior text state" false
    (Keeper_chat_agent_core_stream_bridge.terminal_message_had_text
       open_final_without_text);
  let final_text =
    translate_scoped
      [ 0, message_start "reused-provider-id"
      ; 0, text_start
      ; 0, ContentBlockDelta { index = 0; delta = TextDelta "working" }
      ; 0, terminal
      ; 0, MessageStop
      ; 1, message_start "reused-provider-id"
      ; 1, text_start
      ; 1, ContentBlockDelta { index = 0; delta = TextDelta "approved" }
      ; 1, terminal
      ; 1, MessageStop
      ]
  in
  check bool "terminal message text suppresses terminal resend" true
    (Keeper_chat_agent_core_stream_bridge.terminal_message_had_text final_text);
  check (option int) "a reused provider ID does not reuse the terminal stream scope" (Some 1)
    (Keeper_chat_agent_core_stream_bridge.terminal_text_scope final_text)

let test_keeper_stream_bridge_preserves_typed_media_source () =
  let open Agent_core.Types in
  let raw_media = "\x89PNG\r\n\x1a\nraw image bytes" in
  let encoded_media = Base64.encode_string raw_media in
  (* Media chunks are accumulated and surfaced as a single
     [Agent_core_media_delta] carrying the persisted attachment URL at the block stop, not a
     per-chunk byte count. A lone [MediaDelta] therefore emits nothing until its
     [ContentBlockStop] closes the block. *)
  let events =
    translate_agent_core_stream_events
      [
        ContentBlockStart
          { index = 0;
            content_type = "image";
            tool_id = None;
            tool_name = None };
        ContentBlockDelta
          {
            index = 0;
            delta =
              MediaDelta
                {
                  media_type = "image/png";
                  source = Llm_provider.Types.Base64 encoded_media;
                };
          };
        ContentBlockStop { index = 0 };
      ]
  in
  let expected_ref =
    "/api/v1/attachments/att_"
    ^ Agent_core_sha256.(digest_string raw_media |> to_hex)
  in
  match events with
  | [
      Keeper_chat_events.Agent_core_content_block_start
        { index = start_index; content_type = "image"; _ };
      Keeper_chat_events.Agent_core_content_block_stop { index = stop_index };
      Keeper_chat_events.Agent_core_media_delta
        { index; media_type; source_type; media_ref; response };
    ] ->
      check int "block start index" 0 start_index;
      check int "block stop index" 0 stop_index;
      check int "block index" 0 index;
      check int "producer generation" 0 response.response_generation;
      check int "producer scope" 0 response.response_scope;
      check string "media type" "image/png" media_type;
      check bool "source type" true (source_type = Base64_kind);
      check string "media ref is the persisted URL" expected_ref media_ref
  | _ -> fail "expected typed AGENT_CORE media delta carrying the persisted URL"

let test_keeper_stream_bridge_rejects_media_delta_for_tool_block () =
  let open Agent_core.Types in
  let events =
    translate_agent_core_stream_events
      [
        ContentBlockStart
          { index = 2;
            content_type = "tool_use";
            tool_id = Some "tc-media-conflict";
            tool_name = Some "keeper_memory_search" };
        ContentBlockDelta
          {
            index = 2;
            delta =
              MediaDelta
                {
                  media_type = "image/png";
                  source = Llm_provider.Types.Base64 (Base64.encode_string "image");
                };
          };
        ContentBlockDelta { index = 2; delta = InputJsonDelta "{\"q\":\"ok\"}" };
        ContentBlockStop { index = 2 };
      ]
  in
  let errors =
    List.filter_map
      (function
        | Keeper_chat_events.Agent_core_stream_protocol_error error ->
          Some
            ( Keeper_chat_events.stream_protocol_error_kind_to_string error.kind
            , error.quarantined_occurrence )
        | _ -> None)
      events
  in
  check (list string) "tool occurrence remains invalid after media mismatch"
    [ "tool_delta_invalid_kind" ]
    (List.map fst errors);
  (match errors with
   | (_, quarantined_occurrence) :: _ ->
     (match quarantined_occurrence with
      | Some occurrence ->
        check int "media conflict scope" 0 occurrence.stream_scope;
        check int "media conflict block" 2 occurrence.block_index
      | None -> fail "media conflict did not quarantine the exact occurrence")
   | [] -> fail "media conflict emitted no protocol error");
  check bool "invalid tool emits no later args or end" false
    (List.exists
       (function
         | Keeper_chat_events.Tool_call_args _
         | Keeper_chat_events.Tool_call_args_snapshot _
         | Keeper_chat_events.Tool_call_end _ -> true
         | _ -> false)
       events)

let test_keeper_stream_bridge_surfaces_bad_media_base64 () =
  let open Agent_core.Types in
  let events =
    translate_agent_core_stream_events
      [
        ContentBlockDelta
          {
            index = 0;
            delta =
              MediaDelta
                { media_type = "image/png"; source = Llm_provider.Types.Base64 "not base64!" };
          };
        ContentBlockStop { index = 0 };
      ]
  in
  match events with
  | [ Keeper_chat_events.Agent_core_content_block_stop { index = stop_index };
      Keeper_chat_events.Agent_core_stream_protocol_error
        { kind; index = Some error_index; raw_bytes = Some raw_bytes; reason = Some reason; _ } ] ->
      check int "block stop index" 0 stop_index;
      check string "bad base64 kind" "media_decode_failed"
        (Keeper_chat_events.stream_protocol_error_kind_to_string kind);
      check int "bad base64 index" 0 error_index;
      check int "bad base64 bytes" (String.length "not base64!") raw_bytes;
      check bool "bad base64 reason" true
        (string_contains reason "invalid base64 media payload")
  | _ -> fail "expected bad media base64 to surface as a protocol error"

let test_keeper_stream_bridge_rejects_oversize_media_payload () =
  with_env "MASC_KEEPER_GENERATED_MEDIA_MAX_BYTES" "4" (fun () ->
    let open Agent_core.Types in
    let oversized = String.make (Keeper_chat_media_store.max_wire_bytes () + 1) 'A' in
    let events =
      translate_agent_core_stream_events
        [
          ContentBlockDelta
            {
              index = 0;
              delta =
                MediaDelta
                  {
                    media_type = "image/png";
                    source = Llm_provider.Types.Base64 oversized;
                  };
            };
          ContentBlockStop { index = 0 };
        ]
    in
    match events with
    | [ Keeper_chat_events.Agent_core_stream_protocol_error
          { kind; index = Some error_index; raw_bytes = Some raw_bytes; reason = Some reason; _ };
        Keeper_chat_events.Agent_core_content_block_stop { index = stop_index } ] ->
        check string "oversize media kind" "media_payload_too_large"
          (Keeper_chat_events.stream_protocol_error_kind_to_string kind);
        check int "oversize media index" 0 error_index;
        check int "oversize media bytes" (String.length oversized) raw_bytes;
        check bool "oversize media reason" true
          (string_contains reason "generated media payload too large");
        check int "block stop index" 0 stop_index
    | _ -> fail "expected oversize media payload to fail before accumulation")

let test_keeper_stream_bridge_suppresses_media_after_oversize () =
  with_env "MASC_KEEPER_GENERATED_MEDIA_MAX_BYTES" "4" (fun () ->
    let open Agent_core.Types in
    let oversized = String.make (Keeper_chat_media_store.max_wire_bytes () + 1) 'A' in
    let events =
      translate_agent_core_stream_events
        [
          ContentBlockDelta
            {
              index = 0;
              delta =
                MediaDelta
                  {
                    media_type = "image/png";
                    source = Llm_provider.Types.Base64 oversized;
                  };
            };
          ContentBlockDelta
            {
              index = 0;
              delta =
                MediaDelta
                  {
                    media_type = "image/png";
                    source = Llm_provider.Types.Base64 "QQ==";
                  };
            };
          ContentBlockStop { index = 0 };
        ]
    in
    let has_media_ref =
      List.exists
        (function
          | Keeper_chat_events.Agent_core_media_delta _ -> true
          | _ -> false)
        events
    in
    check bool "oversize block suppresses later media ref" false has_media_ref;
    match events with
    | [ Keeper_chat_events.Agent_core_stream_protocol_error
          { kind; index = Some error_index; raw_bytes = Some raw_bytes; reason = Some reason; _ };
        Keeper_chat_events.Agent_core_content_block_stop { index = stop_index } ] ->
        check string "oversize media kind" "media_payload_too_large"
          (Keeper_chat_events.stream_protocol_error_kind_to_string kind);
        check int "oversize media index" 0 error_index;
        check int "oversize media bytes" (String.length oversized) raw_bytes;
        check bool "oversize media reason" true
          (string_contains reason "generated media payload too large");
        check int "block stop index" 0 stop_index
    | _ -> fail "expected oversize media block to remain suppressed until stop")

let bridge_media_deltas ~index chunks =
  List.map
    (fun source ->
      Agent_core.Types.ContentBlockDelta
        { index
        ; delta = Agent_core.Types.MediaDelta { media_type = "image/png"; source }
        })
    chunks

let bridge_media_refs events =
  List.filter_map
    (function
      | Keeper_chat_events.Agent_core_media_delta { media_ref; _ } -> Some media_ref
      | _ -> None)
    events

let persisted_png_ref raw =
  "/api/v1/attachments/att_"
  ^ Agent_core_sha256.(digest_string raw |> to_hex)

let test_keeper_stream_bridge_joins_many_media_chunks_in_order () =
  let open Agent_core.Types in
  let raw_media = "\x89PNG\r\n\x1a\n" ^ String.init 760 (fun i -> Char.chr (i * 7 mod 256)) in
  let encoded = Base64.encode_string raw_media in
  let chunks = List.init (String.length encoded / 4) (fun i -> Llm_provider.Types.Base64 (String.sub encoded (i * 4) 4)) in
  let events =
    translate_agent_core_stream_events
      (bridge_media_deltas ~index:0 chunks @ [ ContentBlockStop { index = 0 } ])
  in
  check (list string) "no protocol error for chunks under one carrier" []
    (stream_protocol_error_kinds events);
  check (list string) "the persisted media is every chunk in arrival order"
    [ persisted_png_ref raw_media ] (bridge_media_refs events)

let test_keeper_stream_bridge_rejects_last_media_chunk_over_the_cap () =
  with_env "MASC_KEEPER_GENERATED_MEDIA_MAX_BYTES" "4" (fun () ->
    let open Agent_core.Types in
    let cap = Keeper_chat_media_store.max_wire_bytes () in
    let width = 8 in
    let at_cap = List.init (cap / width) (fun _ -> Llm_provider.Types.Base64 (String.make width 'A')) in
    let crossing = Llm_provider.Types.Base64 (String.make (cap mod width + 1) 'A') in
    let events =
      translate_agent_core_stream_events
        (bridge_media_deltas ~index:0 (at_cap @ [ crossing ])
         @ [ ContentBlockStop { index = 0 } ])
    in
    check (list string) "no media ref for the block that crossed the cap" []
      (bridge_media_refs events);
    match
      List.filter_map
        (function
          | Keeper_chat_events.Agent_core_stream_protocol_error
              { kind = Keeper_chat_events.Media_payload_too_large; raw_bytes; _ } ->
              Some raw_bytes
          | _ -> None)
        events
    with
    | [ raw_bytes ] ->
        check (option int) "the error counts every chunk up to the crossing one"
          (Some (cap + 1)) raw_bytes
    | _ -> fail "expected one payload-too-large error for the crossing chunk")

let test_keeper_stream_bridge_rejects_media_carrier_change () =
  let open Agent_core.Types in
  let raw_media = "\x89PNG\r\n\x1a\nfirst carrier" in
  let events =
    translate_agent_core_stream_events
      (bridge_media_deltas ~index:0
         [ Base64 (Base64.encode_string raw_media); Url "https://example.invalid/drift.png" ]
       @ [ ContentBlockStop { index = 0 } ])
  in
  check (list string) "a carrier change is a protocol error"
    [ "media_delta_invalid_block" ] (stream_protocol_error_kinds events);
  check (list string) "the chunk under another carrier is not joined"
    [ persisted_png_ref raw_media ] (bridge_media_refs events)

let test_keeper_stream_bridge_rejects_unsupported_media_source () =
  let open Agent_core.Types in
  let events =
    translate_agent_core_stream_events
      [
        ContentBlockDelta
          {
            index = 0;
            delta =
              MediaDelta
                {
                  media_type = "image/png";
                  source = Url "https://example.invalid/image.png";
                };
          };
        ContentBlockStop { index = 0 };
      ]
  in
  match events with
  | [ Keeper_chat_events.Agent_core_content_block_stop { index = stop_index };
      Keeper_chat_events.Agent_core_stream_protocol_error
        { kind; index = Some error_index; reason = Some reason; _ } ] ->
      check int "block stop index" 0 stop_index;
      check string "unsupported media source kind" "media_source_unsupported"
        (Keeper_chat_events.stream_protocol_error_kind_to_string kind);
      check int "unsupported media source index" 0 error_index;
      check bool "unsupported media source reason" true
        (string_contains reason "unsupported media source_type: url")
  | _ -> fail "expected unsupported media source to surface as a protocol error"

let test_keeper_stream_bridge_masks_media_write_failure_reason () =
  let open Agent_core.Types in
  let base_file = temp_base_path "gate-keeper-stream-bridge-base-file" in
  let oc = open_out_bin base_file in
  close_out_noerr oc;
  Fun.protect
    ~finally:(fun () -> try remove_tree base_file with _ -> ())
    (fun () ->
      let events =
        translate_agent_core_stream_events ~base_dir:base_file
          [ ContentBlockDelta
              { index = 0;
                delta =
                  MediaDelta
                    { media_type = "image/png";
                      source = Base64 (Base64.encode_string "image") } };
            ContentBlockStop { index = 0 } ]
      in
      match events with
      | [ Keeper_chat_events.Agent_core_content_block_stop { index = stop_index };
          Keeper_chat_events.Agent_core_stream_protocol_error
            { kind; index = Some error_index; reason = Some reason; _ } ] ->
          check int "block stop index" 0 stop_index;
          check string "write failure kind" "media_persist_failed"
            (Keeper_chat_events.stream_protocol_error_kind_to_string kind);
          check int "write failure index" 0 error_index;
          check string "write failure reason is generic"
            "failed to persist generated media" reason;
          check bool "internal base path not leaked" false
            (string_contains reason base_file)
      | _ -> fail "expected media write failure to surface with a masked reason")

let test_keeper_stream_bridge_preserves_non_tool_block_lifecycle () =
  let open Agent_core.Types in
  let events =
    translate_agent_core_stream_events
      [
        ContentBlockStart
          { index = 4;
            content_type = "text";
            tool_id = None;
            tool_name = None };
        ContentBlockStop { index = 4 };
      ]
  in
  check bool "no protocol error for non-tool block stop" false
    (has_stream_protocol_error events);
  match events with
  | [ Keeper_chat_events.Agent_core_content_block_start
        { index = start_index; content_type; tool_call_id; tool_call_name };
      Keeper_chat_events.Agent_core_content_block_stop { index = stop_index } ] ->
      check int "start index" 4 start_index;
      check string "content type" "text" content_type;
      check (option string) "tool id" None tool_call_id;
      check (option string) "tool name" None tool_call_name;
      check int "stop index" 4 stop_index
  | _ -> fail "expected non-tool AGENT_CORE block start and stop events"

let test_keeper_stream_bridge_rejects_tool_start_missing_identity () =
  let open Agent_core.Types in
  let events =
    translate_agent_core_stream_events
      [
        ContentBlockStart
          { index = 5;
            content_type = "tool_use";
            tool_id = None;
            tool_name = None };
      ]
  in
  match events with
  | [
      Keeper_chat_events.Agent_core_content_block_start
        { index = block_index; content_type; tool_call_id; tool_call_name };
      Keeper_chat_events.Agent_core_stream_protocol_error
        { kind; index = Some error_index; reason = Some reason; _ };
    ] ->
      check int "block index" 5 block_index;
      check string "content type" "tool_use" content_type;
      check (option string) "tool id" None tool_call_id;
      check (option string) "tool name" None tool_call_name;
      check string "kind" "tool_start_missing_identity"
        (Keeper_chat_events.stream_protocol_error_kind_to_string kind);
      check int "error index" 5 error_index;
      check string "reason" "tool-use block start missed tool id or name" reason
  | _ -> fail "expected tool-use start without identity to fail closed"

let test_keeper_stream_bridge_rejects_non_tool_start_with_tool_identity () =
  let open Agent_core.Types in
  let events =
    translate_agent_core_stream_events
      [
        ContentBlockStart
          { index = 6;
            content_type = "text";
            tool_id = Some "tc-not-tool";
            tool_name = Some "keeper_memory_search" };
      ]
  in
  let has_tool_start =
    List.exists
      (function
        | Keeper_chat_events.Tool_call_start _ -> true
        | Keeper_chat_events.Tool_call_admitted _ -> false
        | _ -> false)
      events
  in
  check bool "non-tool block is not promoted to tool call" false has_tool_start;
  match events with
  | [
      Keeper_chat_events.Agent_core_content_block_start
        { index = block_index; content_type; tool_call_id; tool_call_name };
      Keeper_chat_events.Agent_core_stream_protocol_error
        { kind; index = Some error_index; reason = Some reason; _ };
    ] ->
      check int "block index" 6 block_index;
      check string "content type" "text" content_type;
      check (option string) "tool id" (Some "tc-not-tool") tool_call_id;
      check (option string) "tool name" (Some "keeper_memory_search")
        tool_call_name;
      check string "kind" "tool_start_missing_identity"
        (Keeper_chat_events.stream_protocol_error_kind_to_string kind);
      check int "error index" 6 error_index;
      check string "reason" "non-tool content block carried tool id or name"
        reason
  | _ -> fail "expected non-tool start with tool identity to fail closed"

let test_keeper_stream_bridge_preserves_native_tool_origin () =
  let open Agent_core.Types in
  let events =
    translate_agent_core_stream_events
      [ ContentBlockStart
          { index = 7
          ; content_type = Runtime_native_tools.stream_content_type
          ; tool_id = Some "native-1"
          ; tool_name = Some "commandExecution"
          }
      ; ContentBlockStop { index = 7 }
      ]
  in
  let has_dynamic_tool_event =
    List.exists
      (function
        | Keeper_chat_events.Tool_call_start _ | Keeper_chat_events.Tool_call_admitted _
        | Keeper_chat_events.Tool_call_end _ -> true
        | _ -> false)
      events
  in
  check bool "native observation is not a MASC tool call" false has_dynamic_tool_event;
  match events with
  | [ Keeper_chat_events.Agent_core_content_block_start
        { index = 7
        ; content_type
        ; tool_call_id = Some "native-1"
        ; tool_call_name = Some "commandExecution"
        }
    ; Native_tool_start native_start
    ; Agent_core_content_block_stop { index = 7 }
    ; Native_tool_end (native_end, completion)
    ] ->
    check string
      "typed native content origin"
      Runtime_native_tools.stream_content_type
      content_type;
    check bool
      "a block stop reports only that the end was observed"
      true
      (completion = Runtime_native_tools.end_observed);
    List.iter
      (fun (label, (tool : Keeper_chat_events.native_tool)) ->
        check int (label ^ " stream scope") 0 tool.occurrence.stream_scope;
        check (option string) (label ^ " provider message id") None
          tool.occurrence.provider_message_id;
        check int (label ^ " block index") 7 tool.occurrence.block_index;
        check (option string) (label ^ " tool id") (Some "native-1")
          tool.tool_call_id;
        check (option string) (label ^ " tool name") (Some "commandExecution")
          tool.tool_call_name)
      [ "native start", native_start; "native end", native_end ]
  | _ -> fail "expected native lifecycle observations around the content block"

let test_keeper_stream_bridge_rejects_tool_args_without_start () =
  let open Agent_core.Types in
  let events =
    translate_agent_core_stream_events
      [ ContentBlockDelta { index = 7; delta = InputJsonSnapshot "{\"x\":1}" } ]
  in
  match events with
  | [ Keeper_chat_events.Agent_core_stream_protocol_error
        { kind; index = Some index; event_type = _; reason = _; raw_bytes = _ }
    ] ->
      check string "kind" "tool_args_without_start"
        (Keeper_chat_events.stream_protocol_error_kind_to_string kind);
      check int "index" 7 index;
      check bool "no tool event forged" true
        (not
           (List.exists
              (function
                | Keeper_chat_events.Tool_call_args _ -> true
                | Keeper_chat_events.Tool_call_args_snapshot _ -> true
                | _ -> false)
              events))
  | _ -> fail "expected a stream protocol error for missing tool start"

let test_stream_protocol_error_summary_includes_diagnostics () =
  let error : Keeper_chat_events.stream_protocol_error =
    { kind = Keeper_chat_events.Tool_args_without_start
    ; quarantined_occurrence =
        Some
          { stream_scope = 3
          ; provider_message_id = None
          ; block_index = 2
          }
    ; index = Some 2
    ; tool_call_id = Some "tc-1"
    ; event_type = Some "response.future"
    ; reason = Some "tool argument delta arrived before tool start"
    ; raw_bytes = Some 7
    }
  in
  let summary = Keeper_chat_events.stream_protocol_error_summary error in
  check bool "kind" true (string_contains summary "tool_args_without_start");
  check bool "quarantined occurrence" true
    (string_contains summary "quarantined_occurrence=3/2");
  check bool "index" true (string_contains summary "index=2");
  check bool "tool id" true (string_contains summary "tool_call_id=tc-1");
  check bool "event type" true
    (string_contains summary "event_type=response.future");
  check bool "reason" true
    (string_contains summary "tool argument delta arrived before tool start");
  check bool "raw bytes" true (string_contains summary "raw_bytes=7");
  match Keeper_chat_events.stream_protocol_error_to_json error with
  | `Assoc fields ->
    (match List.assoc_opt "quarantined_occurrence" fields with
     | Some (`Assoc occurrence) ->
       check (option int) "wire scope" (Some 3)
         (match List.assoc_opt "toolStreamScope" occurrence with
          | Some (`Int value) -> Some value
          | Some _ | None -> None);
       check (option int) "wire block" (Some 2)
         (match List.assoc_opt "toolCallBlockIndex" occurrence with
          | Some (`Int value) -> Some value
          | Some _ | None -> None)
     | Some _ | None -> fail "typed quarantine was missing from protocol JSON")
  | _ -> fail "stream protocol error JSON is not an object"

let test_keeper_stream_bridge_rejects_reasoning_as_public_text () =
  let open Agent_core.Types in
  List.iter (fun content_type ->
    let events = translate_agent_core_stream_events
      [ ContentBlockStart {index=0; content_type; tool_id=None; tool_name=None};
        ContentBlockDelta {index=0; delta=TextDelta "PRIVATE_REASONING_MARKER"} ] in
    check bool "mismatched reasoning never becomes public text" false
      (List.exists (function Keeper_chat_events.Text_delta _ -> true | _ -> false) events);
    check bool "typed protocol failure retained" true
      (List.exists (function Keeper_chat_events.Agent_core_stream_protocol_error _ -> true | _ -> false) events))
    ["thinking"; "reasoning_details"];
  let valid = translate_agent_core_stream_events
    [ ContentBlockStart {index=0; content_type="thinking"; tool_id=None; tool_name=None};
      ContentBlockDelta {index=0; delta=ThinkingDelta "PRIVATE_REASONING_MARKER"};
      ContentBlockDelta {index=0; delta=ThinkingSignatureDelta "signature"};
      ContentBlockStop {index=0};
      ContentBlockStart {index=1; content_type="text"; tool_id=None; tool_name=None};
      ContentBlockDelta {index=1; delta=TextDelta "PUBLIC_ANSWER"} ] in
  check (list string) "valid signature preserves separate answer" ["PUBLIC_ANSWER"]
    (List.filter_map (function Keeper_chat_events.Text_delta {text=text; _} -> Some text | _ -> None) valid);
  check bool "valid reasoning has no protocol error" false
    (List.exists (function Keeper_chat_events.Agent_core_stream_protocol_error _ -> true | _ -> false) valid)

let test_keeper_stream_bridge_surfaces_unknown_and_incomplete_events () =
  let open Agent_core.Types in
  let unknown_then_incomplete =
    translate_agent_core_stream_events
      [
        SSEUnknownEventType { event_type = "response.future"; raw = "{\"x\":1}" };
        StreamIncomplete { reason = "max_output_tokens" };
      ]
  in
  (match unknown_then_incomplete with
  | [ Keeper_chat_events.Agent_core_stream_protocol_error
        { kind = unknown_kind; event_type = Some event_type; _ } ] ->
      check string "unknown kind" "sse_unknown_event_type"
        (Keeper_chat_events.stream_protocol_error_kind_to_string unknown_kind);
      check string "unknown event type" "response.future" event_type
  | _ -> fail "expected the first unknown provider event to freeze its stream");
  let incomplete =
    translate_agent_core_stream_events
      [ StreamIncomplete { reason = "max_output_tokens" } ]
  in
  match incomplete with
  | [ Keeper_chat_events.Agent_core_stream_protocol_error
        { kind = incomplete_kind; reason = Some reason; _ } ] ->
      check string "incomplete kind" "sse_stream_incomplete"
        (Keeper_chat_events.stream_protocol_error_kind_to_string incomplete_kind);
      check string "incomplete reason stays visible" "max_output_tokens" reason
  | _ -> fail "expected one typed protocol error for an incomplete provider stream"

let test_keeper_stream_bridge_attempt_failures_are_not_turn_terminals () =
  let open Agent_core.Types in
  let provider_kind = Agent_core.Llm_provider.Provider_kind.Gemini in
  let failures =
    [ ( "sse_error"
      , SSEError
          { message = "no credits"
          ; error_type = Some "insufficient_quota"
          ; provider_status = None
          ; report = Provider_stated
          ; raw = "{}"
          } )
    ; "ndjson_error", NDJSONError { message = "rejected"; error_type = None; raw = "{}" }
    ; "sse_parse_failed", SSEParseFailed { raw = "garbage"; reason = "not json" }
    ; ( "sse_undeclared_reasoning_member"
      , SSEUndeclaredReasoningMember
          { declared = "reasoning_content"; member = "reasoning"; raw = "{}" } )
    ; "ndjson_parse_failed", NDJSONParseFailed { raw = "garbage"; reason = "not json" }
    ; "sse_unknown_event_type", SSEUnknownEventType { event_type = "response.future"; raw = "{}" }
    ; "sse_unsupported_part", SSEUnsupportedPart { provider_kind; part = "inline_data"; raw = "{}" }
    ; "sse_unsupported_response", SSEUnsupportedResponse { provider_kind; response = "prompt_feedback"; raw = "{}" }
    ; "sse_stream_incomplete", StreamIncomplete { reason = "max_output_tokens" }
    ; "sse_timeout", Timeout "idle timeout after 120.0s"
    ]
  in
  List.iter
    (fun (label, failure) ->
       let events = translate_agent_core_stream_events [ failure ] in
       (* The turn driver may move to the next lane candidate after any of
          these; only the turn's Completion path may end the turn. A terminal
          here ended the Dashboard adapter mid-turn and, 512 events later,
          wedged the publisher (msx-retro-mania, 2026-09-13). *)
       check bool (label ^ " publishes no turn terminal") false
         (List.exists
            (function
              | Keeper_chat_events.Event_error _ | Keeper_chat_events.Run_finished _ -> true
              | _ -> false)
            events);
       let kinds = stream_protocol_error_kinds events in
       check bool (label ^ " stays visible as its own typed protocol error") true
         (kinds <> [] && List.for_all (String.equal label) kinds))
    failures

let test_keeper_stream_bridge_timeout_quarantines_the_open_tool_once () =
  let open Agent_core.Types in
  let events, state =
    translate_agent_core_stream
      [ ContentBlockStart
          { index = 0
          ; content_type = "tool_use"
          ; tool_id = Some "tc-timeout"
          ; tool_name = Some "keeper_memory_search"
          }
      ; ContentBlockDelta { index = 0; delta = InputJsonDelta "{\"q\":" }
      ; Timeout "idle timeout after 120.0s"
      ]
  in
  (match
     List.filter
       (function
         | Keeper_chat_events.Agent_core_stream_protocol_error _ -> true
         | _ -> false)
       events
   with
   | [ Keeper_chat_events.Agent_core_stream_protocol_error
         { kind = Keeper_chat_events.Sse_timeout
         ; tool_call_id = Some "tc-timeout"
         ; quarantined_occurrence = Some _
         ; _
         } ] -> ()
   | _ -> fail "the open tool block was not quarantined under sse_timeout exactly once");
  check bool "a timeout publishes no turn terminal" false
    (List.exists
       (function
         | Keeper_chat_events.Event_error _ | Keeper_chat_events.Run_finished _ -> true
         | _ -> false)
       events);
  (* When the timed-out attempt was the last one, the turn's Completion path
     calls [fail_stream]. The timeout is already the recorded scope failure,
     so nothing is added under another kind. *)
  let after_terminal =
    Keeper_chat_agent_core_stream_bridge.fail_stream state ~reason:"TimeoutError"
  in
  check (list string) "fail_stream adds nothing after a recorded timeout" []
    (stream_protocol_error_kinds
       after_terminal.Keeper_chat_agent_core_stream_bridge.chat_events)

(* An incomplete stream is the provider's own failure report. When
   that attempt was the last one, the Completion path's [fail_stream] finds the
   scope already cut and adds nothing: one kind on the wire, not that kind plus
   a second [sse_stream_incomplete]. An open tool block is quarantined once,
   under the failure's own kind, ahead of the bare diagnosis. The scope may
   still close normally afterwards (the OpenAI Responses parser reports
   [response.incomplete] and then the terminal), so the terminal events of a
   cut scope are still projected and add no diagnosis. *)
type cut_stream_shape =
  | Without_tool
  | With_open_tool

let test_keeper_stream_bridge_cut_stream_is_diagnosed_once () =
  let open Agent_core.Types in
  let diagnoses events =
    List.filter
      (function
        | Keeper_chat_events.Agent_core_stream_protocol_error _ -> true
        | _ -> false)
      events
  in
  let terminal =
    [ MessageDelta { stop_reason = Some MaxTokens; usage = None }; MessageStop ]
  in
  List.iter
    (fun (label, kind, failure) ->
       let tool_call_id = "tc-" ^ label in
       let open_tool =
         [ ContentBlockStart
             { index = 0
             ; content_type = "tool_use"
             ; tool_id = Some tool_call_id
             ; tool_name = Some "keeper_memory_search"
             }
         ; ContentBlockDelta { index = 0; delta = InputJsonDelta "{\"q\":" }
         ]
       in
       List.iter
         (fun (shape, prefix) ->
            let shape_name =
              match shape with
              | Without_tool -> label ^ " without a tool"
              | With_open_tool -> label ^ " with an open tool"
            in
            let events, state =
              translate_agent_core_stream (prefix @ [ failure ] @ terminal)
            in
            (match shape, diagnoses events with
             | ( Without_tool
               , [ Keeper_chat_events.Agent_core_stream_protocol_error
                     { kind = reported; quarantined_occurrence = None; _ }
                 ] )
               when reported = kind -> ()
             | ( With_open_tool
               , [ Keeper_chat_events.Agent_core_stream_protocol_error
                     { kind = first
                     ; tool_call_id = Some quarantined
                     ; quarantined_occurrence = Some _
                     ; _
                     }
                 ; Keeper_chat_events.Agent_core_stream_protocol_error
                     { kind = second; quarantined_occurrence = None; _ }
                 ] )
               when first = kind && second = kind
                    && String.equal quarantined tool_call_id -> ()
             | (Without_tool | With_open_tool), _ ->
               fail (shape_name ^ ": not diagnosed exactly once under its own kind"));
            check bool (shape_name ^ ": the cut scope still delivers its terminal") true
              (List.exists
                 (function
                   | Keeper_chat_events.Agent_core_stream_message_delta _ -> true
                   | _ -> false)
                 events
               && List.exists
                    (function
                      | Keeper_chat_events.Agent_core_stream_message_stop _ -> true
                      | _ -> false)
                    events);
            let after_terminal =
              Keeper_chat_agent_core_stream_bridge.fail_stream state
                ~reason:"stream ended before completion"
            in
            check (list string)
              (shape_name ^ ": fail_stream adds nothing after the cut") []
              (stream_protocol_error_kinds
                 after_terminal.Keeper_chat_agent_core_stream_bridge.chat_events))
         [ Without_tool, []; With_open_tool, open_tool ])
    [ ( "sse_stream_incomplete"
      , Keeper_chat_events.Sse_stream_incomplete
      , StreamIncomplete { reason = "max_output_tokens" } )
    ]

let test_keeper_stream_bridge_surfaces_unsupported_provider_shapes () =
  let open Agent_core.Types in
  let provider_kind = Agent_core.Llm_provider.Provider_kind.Gemini in
  let part_raw = "{\"inlineData\":{}}" in
  let response_raw = "{\"promptFeedback\":{}}" in
  let part_events =
    translate_agent_core_stream_events
      [ SSEUnsupportedPart
          { provider_kind; part = "inline_data"; raw = part_raw }
      ]
  in
  (match part_events with
  | [ Keeper_chat_events.Agent_core_stream_protocol_error
        { kind = part_kind
        ; event_type = Some "inline_data"
        ; reason = Some "gemini.part.inline_data"
        ; raw_bytes = Some part_bytes
        ; _
        }
    ] ->
      check string "unsupported part kind" "sse_unsupported_part"
        (Keeper_chat_events.stream_protocol_error_kind_to_string part_kind);
      check int "unsupported part raw bytes" (String.length part_raw) part_bytes
  | _ -> fail "expected one typed unsupported provider part");
  let response_events =
    translate_agent_core_stream_events
      [ SSEUnsupportedResponse
          { provider_kind; response = "prompt_feedback"; raw = response_raw }
      ]
  in
  match response_events with
  | [ Keeper_chat_events.Agent_core_stream_protocol_error
        { kind = response_kind
        ; event_type = Some "prompt_feedback"
        ; reason = Some "gemini.response.prompt_feedback"
        ; raw_bytes = Some response_bytes
        ; _
        }
    ] ->
      check string "unsupported response kind" "sse_unsupported_response"
        (Keeper_chat_events.stream_protocol_error_kind_to_string response_kind);
      check int "unsupported response raw bytes" (String.length response_raw)
        response_bytes
  | _ -> fail "expected one typed unsupported provider response"

let test_keeper_stream_bridge_preserves_ndjson_parse_failure () =
  let open Agent_core.Types in
  let raw = "not-json" in
  let reason = "ollama_ndjson_chunk_parse_failure" in
  let events =
    translate_agent_core_stream_events [ NDJSONParseFailed { raw; reason } ]
  in
  match events with
  | [ Keeper_chat_events.Agent_core_stream_protocol_error
        { kind; reason = Some actual_reason; raw_bytes = Some actual_bytes; _ } ] ->
      check string "NDJSON kind" "ndjson_parse_failed"
        (Keeper_chat_events.stream_protocol_error_kind_to_string kind);
      check string "NDJSON reason" reason actual_reason;
      check int "NDJSON raw bytes" (String.length raw) actual_bytes
  | _ -> fail "expected NDJSON parse failure to remain one typed protocol error"

let test_keeper_stream_bridge_preserves_ndjson_provider_error () =
  let open Agent_core.Types in
  let message = "request rejected" in
  let raw = "{\"error\":\"request rejected\"}" in
  let events =
    translate_agent_core_stream_events
      [ NDJSONError
          { message; error_type = Some "rate_limit_exceeded"; raw } ]
  in
  match events with
  | [ Keeper_chat_events.Agent_core_stream_protocol_error
        { kind
        ; event_type = Some actual_error_type
        ; reason = Some actual_reason
        ; raw_bytes = Some actual_bytes
        ; _
        } ] ->
      check string "NDJSON provider error kind" "ndjson_error"
        (Keeper_chat_events.stream_protocol_error_kind_to_string kind);
      check string "NDJSON provider error type" "rate_limit_exceeded"
        actual_error_type;
      check string "NDJSON provider error reason" message actual_reason;
      check int "NDJSON provider error raw bytes" (String.length raw) actual_bytes
  | _ -> fail "expected NDJSON provider error to remain one typed protocol error"

let check_attachment_payload_reference ~base_dir ~raw_bytes (att : K.attachment) =
  match Attachment_store.parse_id att.K.id with
  | Ok sha256 ->
      check string "persisted attachment data is canonical URL"
        (Attachment_store.url_of_id att.K.id) att.K.data;
      check int "attachment retains raw byte count"
        (String.length raw_bytes) att.K.size;
      let store = Attachment_store.create ~base_path:base_dir in
      (match Attachment_store.get_bytes_by_sha256 store ~sha256 with
       | Ok (Some stored) ->
           check string "Attachment_store retrieves exact raw bytes" raw_bytes stored
       | Ok None -> fail "persisted attachment bytes missing from Attachment_store"
       | Error err -> fail (Attachment_store.get_error_to_string err))
  | Error detail ->
      failf "persisted attachment has non-canonical Attachment_store id %S: %s"
        att.K.id detail

let test_keeper_chat_history_persists_attachment_refs_not_raw_media () =
  let base_dir = temp_base_path "gate-keeper-media-history" in
  Fun.protect
    ~finally:(fun () -> try remove_tree base_dir with _ -> ())
    (fun () ->
      let keeper_name = "multimodal-history-keeper" in
      let raw_bytes = "\x89PNG\r\n\x1a\nSECRET_RAW_MEDIA" in
      let raw_media = "data:image/png;base64," ^ Base64.encode_string raw_bytes in
      K.append_turn ~base_dir ~keeper_name
        ~user_content:"describe this"
        ~user_attachments:
          [
            {
              K.id = "att-img";
              att_type = Attachment_store.Image;
              name = "screen.png";
              size = String.length raw_bytes;
              mime_type = "image/png";
              data = raw_media;
            width = None;
        height = None;
      };
          ]
        ~assistant_content:"looks like a dashboard"
        ();
      let path =
        Filename.concat
          (Filename.concat
             (Common.masc_dir_from_base_path ~base_path:base_dir)
             "keeper_chat")
          (keeper_name ^ ".jsonl")
      in
      let persisted = read_file path in
      check bool "raw media omitted from jsonl" false
        (string_contains persisted raw_media);
      match K.load ~base_dir ~keeper_name with
      | user :: _ -> (
          match user.K.attachments with
          | Some [ att ] ->
              check_attachment_payload_reference ~base_dir ~raw_bytes att
          | _ -> fail "expected one persisted attachment")
      | [] -> fail "expected persisted chat messages")

let test_keeper_chat_user_only_persists_attachment_refs_not_raw_media () =
  let base_dir = temp_base_path "gate-keeper-media-user-only-history" in
  Fun.protect
    ~finally:(fun () -> try remove_tree base_dir with _ -> ())
    (fun () ->
      let keeper_name = "multimodal-user-only-history-keeper" in
      let raw_bytes = "\x89PNG\r\n\x1a\nSECRET_RAW_MEDIA" in
      let raw_media = "data:image/png;base64," ^ Base64.encode_string raw_bytes in
      K.append_user_message ~base_dir ~keeper_name
        ~content:"inspect this"
        ~attachments:
          [
            {
              K.id = "att-img";
              att_type = Attachment_store.Image;
              name = "screen.png";
              size = String.length raw_bytes;
              mime_type = "image/png";
              data = raw_media;
            width = None;
        height = None;
      };
          ]
        ();
      let path =
        Filename.concat
          (Filename.concat
             (Common.masc_dir_from_base_path ~base_path:base_dir)
             "keeper_chat")
          (keeper_name ^ ".jsonl")
      in
      let persisted = read_file path in
      check bool "raw media omitted from user-only jsonl" false
        (string_contains persisted raw_media);
      match K.load ~base_dir ~keeper_name with
      | [ user ] -> (
          match user.K.attachments with
          | Some [ att ] ->
              check_attachment_payload_reference ~base_dir ~raw_bytes att
          | _ -> fail "expected one persisted user-only attachment")
      | _ -> fail "expected one persisted user message")

let test_canonical_reply_payload_keeps_empty_typed_reply () =
  let turn_ref =
    Ids.Turn_ref.make ~trace_id:"canonical-empty" ~absolute_turn:1
    |> Ids.Turn_ref.to_string
  in
  let body =
    Yojson.Safe.to_string
      (`Assoc
        [
          ("runtime_class", `String "keeper");
          ("turn_outcome", `String "visible_reply");
          ("turn_ref", `String turn_ref);
          ("reply", `String "");
          ( "tool_call_evidence",
            `List
              [
                `Assoc
                  [
                    ("name", `String "keeper_context_status");
                    ("status", `String "ok");
                  ];
              ] );
        ])
  in
  match
    Server_routes_http_keeper_stream.For_testing.canonical_reply_payload_of_body
      ~redact_text:Fun.id body
  with
  | Error error ->
    fail
      (Server_keeper_chat_reply.canonical_reply_payload_error_to_string
         error)
  | Ok canonical ->
    check string "empty reply stays empty" "" canonical.visible_reply;
    check bool "typed visible outcome is preserved" true
      (Keeper_turn_outcome.equal canonical.turn_outcome
         Keeper_turn_outcome.Visible_reply)

let test_continuation_preserves_completed_delivery_without_completing_operation () =
  let turn_ref = Ids.Turn_ref.make ~trace_id:"continuation-with-delivery" ~absolute_turn:2 in
  let receipt = `Assoc ["kind", `String "dashboard"] in
  let payload = `Assoc
      [ "reply", `String "Progress posted; remaining work is saved."
      ; Keeper_turn_outcome.wire_key,
        `String (Keeper_turn_outcome.to_label Keeper_turn_outcome.Continuation_checkpoint)
      ; Keeper_turn_outcome.turn_ref_wire_key, Ids.Turn_ref.to_yojson turn_ref
      ; Keeper_surface_post.delivery_target_wire_key, receipt ] in
  let canonical = match Server_routes_http_keeper_stream.For_testing.canonical_reply_payload_of_body
      ~redact_text:Fun.id (Yojson.Safe.to_string payload) with
    | Ok value -> value
    | Error error -> fail (Server_keeper_chat_reply.canonical_reply_payload_error_to_string error) in
  check bool "delivery evidence does not replace continuation outcome" true
    (canonical.turn_outcome = Keeper_turn_outcome.Continuation_checkpoint);
  check bool "completed surface post remains available to event projection" true
    (canonical.external_effect_target = Some Keeper_surface_post.Delivered_to_dashboard);
  let polled = Yojson.Safe.from_string canonical.poll_body in
  check bool "polling retains completed delivery evidence" true
    (Yojson.Safe.Util.member Keeper_surface_post.delivery_target_wire_key polled = receipt);
  check bool "continuation remains a valid direct reply" true
    (Server_routes_http_keeper_stream.For_testing.direct_reply_terminal_error
       (Some canonical.payload_json) canonical.visible_reply = None);
  let checkpoint : Keeper_semantic_execution.official_client_checkpoint =
    { client_kind = Codex; runtime_id = "codex.test"; session_id = "original-thread";
      turn_id = "yielded-turn"; tool_surface_sha256 = String.make 64 'a';
      frame = Keeper_repetition_snapshot.empty } in
  let execution = Server_routes_http_keeper_stream.For_testing.operation_execution_of_outcome
      ~failure_issue:None
      ~operation_state:(fun () -> Ok Keeper_chat_operation.Queued)
      ~pending_continuation:(fun () -> Ok (Some
        (Keeper_direct_gate_continuation.Bound_official_client checkpoint)))
      ~outcome:(Some (Server_keeper_chat_turn.Delivered {outcome_ref=Ids.Turn_ref.to_string turn_ref}))
      ~delivery:(Ok ()) in
  match execution with
  | Keeper_operation_runner.Operation_deferred -> ()
  | Keeper_operation_runner.Operation_succeeded _ | Keeper_operation_runner.Operation_handed_over _ ->
    fail "surface delivery completed unfinished operation"
  | Keeper_operation_runner.Operation_failed _ -> fail "valid continuation delivery became failure"

(* The stored wait of a handed-over request stands until this settlement, so it
   must not turn the end into a deferral. *)
let test_a_handed_over_turn_ends_its_running_operation () =
  let checkpoint : Keeper_semantic_execution.official_client_checkpoint =
    { client_kind = Codex; runtime_id = "codex.test"; session_id = "original-thread";
      turn_id = "yielded-turn"; tool_surface_sha256 = String.make 64 'a';
      frame = Keeper_repetition_snapshot.empty } in
  let settled delivery =
    Server_routes_http_keeper_stream.For_testing.operation_execution_of_outcome
      ~failure_issue:None
      ~operation_state:(fun () -> Ok (Keeper_chat_operation.Running { started_at = 1. }))
      ~pending_continuation:(fun () -> Ok (Some
        (Keeper_direct_gate_continuation.Bound_official_client checkpoint)))
      ~outcome:(Some (Server_keeper_chat_turn.Handed_over { outcome_ref = "handed-over#3" }))
      ~delivery in
  (match settled (Ok ()) with
   | Keeper_operation_runner.Operation_handed_over { outcome_ref } ->
     check string "the operation keeps its turn" "handed-over#3" outcome_ref
   | Keeper_operation_runner.Operation_deferred | Keeper_operation_runner.Operation_succeeded _
   | Keeper_operation_runner.Operation_failed _ -> fail "the request was not handed over");
  match settled (Error "the channel is not configured") with
  | Keeper_operation_runner.Operation_failed { kind = Keeper_chat_operation.Delivery_failed; outcome_ref; _ } ->
    check (option string) "the failure keeps the turn" (Some "handed-over#3") outcome_ref
  | Keeper_operation_runner.Operation_failed _ | Keeper_operation_runner.Operation_deferred
  | Keeper_operation_runner.Operation_succeeded _ | Keeper_operation_runner.Operation_handed_over _ ->
    fail "a channel that failed was not reported"

let test_canonical_reply_payload_redacts_reply_and_preserves_evidence () =
  let turn_ref =
    Ids.Turn_ref.make ~trace_id:"canonical-visible" ~absolute_turn:9
  in
  let tool_evidence =
    `List
      [ `Assoc
          [ "name", `String "keeper_context_status"
          ; "status", `String "ok"
          ]
      ]
  in
  let body =
    Yojson.Safe.to_string
      (`Assoc
        [
          ("runtime_class", `String "keeper");
          ("turn_outcome", `String "visible_reply");
          ("turn_ref", Ids.Turn_ref.to_yojson turn_ref);
          ("reply", `String "    api_key=secret Done.  \n\n");
          ("tool_call_evidence", tool_evidence);
          ("runtime_note", `String "must not be user-visible");
        ])
  in
  let redact_text = function
    | "    api_key=secret Done.  \n\n" -> "    api_key=[redacted] Done.  \n\n"
    | text -> text
  in
  match
    Server_routes_http_keeper_stream.For_testing.canonical_reply_payload_of_body
      ~redact_text body
  with
  | Error error ->
    fail
      (Server_keeper_chat_reply.canonical_reply_payload_error_to_string
         error)
  | Ok canonical ->
    check string "visible reply is redacted without changing whitespace"
      "    api_key=[redacted] Done.  \n\n"
      canonical.visible_reply;
    check string "poll reply keeps the same redacted text"
      canonical.visible_reply
      (json_string_field "reply" (Some (Yojson.Safe.from_string canonical.poll_body)));
    check string "stream chunk reassembly keeps the same redacted text"
      canonical.visible_reply
      (String.concat "" (Server_keeper_chat_reply.split_keeper_reply_chunks
         canonical.visible_reply));
    check bool "turn_ref identity is preserved" true
      (Ids.Turn_ref.equal turn_ref canonical.turn_ref);
    check string "turn outcome label is unchanged" "visible_reply"
      (json_string_field Keeper_turn_outcome.wire_key
         (Some canonical.payload_json));
    check string "non-reply field is preserved" "must not be user-visible"
      (json_string_field "runtime_note" (Some canonical.payload_json));
    check bool "tool evidence is preserved semantically" true
      (match canonical.payload_json with
       | `Assoc fields ->
         Option.equal Yojson.Safe.equal
           (Some tool_evidence)
           (List.assoc_opt "tool_call_evidence" fields)
       | _ -> false);
    check bool "raw reply secret is absent from poll body" false
      (string_contains canonical.poll_body "api_key=secret")

let test_canonical_reply_payload_rejects_noncanonical_success_bodies () =
  let parse body =
    Server_routes_http_keeper_stream.For_testing.canonical_reply_payload_of_body
      ~redact_text:Fun.id body
  in
  let assert_error label accepts body =
    match parse body with
    | Error error when accepts error -> ()
    | Error error ->
      failf "%s: unexpected error %s" label
        (Server_keeper_chat_reply.canonical_reply_payload_error_to_string
           error)
    | Ok _ -> failf "%s: malformed success body was accepted" label
  in
  assert_error "invalid JSON"
    (function
      | Server_keeper_chat_reply.Malformed_reply_json _ -> true
      | _ -> false)
    "not-json";
  assert_error "non-object JSON"
    (function
      | Server_keeper_chat_reply.Reply_payload_not_object -> true
      | _ -> false)
    {|"raw text"|};
  assert_error "duplicate reply field"
    (function
      | Server_keeper_chat_reply.Duplicate_payload_field "reply" -> true
      | _ -> false)
    {|{"reply":"a","reply":"b","turn_outcome":"visible_reply","turn_ref":"trace#1"}|};
  assert_error "unknown outcome"
    (function
      | Server_keeper_chat_reply.Unknown_turn_outcome -> true
      | _ -> false)
    {|{"reply":"ok","turn_outcome":"guessed","turn_ref":"trace#1"}|};
  assert_error "invalid turn ref"
    (function
      | Server_keeper_chat_reply.Invalid_turn_ref -> true
      | _ -> false)
    {|{"reply":"ok","turn_outcome":"visible_reply","turn_ref":"invalid"}|}

let test_direct_reply_terminal_error_rejects_no_visible_reply () =
  let payload_json =
    `Assoc
      [
        ("runtime_class", `String "keeper");
        ("turn_outcome", `String "no_visible_reply");
        ("reply", `String "");
      ]
  in
  let err =
    Server_routes_http_keeper_stream.For_testing.direct_reply_terminal_error
      (Some payload_json) ""
  in
  (* The answer is the constructor, not a sentence. *)
  match err with
  | Some
      (Keeper_request_failure.No_visible_reply
         { stage = Keeper_request_failure.Terminal_projection; had_blocks = false }) -> ()
  | Some _ | None ->
    fail "a thinking-only direct reply must project to No_visible_reply"

let test_direct_reply_terminal_error_allows_checkpoint () =
  let payload_json =
    `Assoc
      [
        ("runtime_class", `String "keeper");
        ("turn_outcome", `String "continuation_checkpoint");
        ("reply", `String "");
      ]
  in
  let err =
    Server_routes_http_keeper_stream.For_testing.direct_reply_terminal_error
      (Some payload_json) ""
  in
  check bool "checkpoint can stay user-only" true (Option.is_none err)

let test_direct_reply_terminal_error_names_the_refused_contract_field () =
  let payload_json =
    `Assoc [ ("runtime_class", `String "keeper"); ("reply", `String "hi") ]
  in
  match
    Server_routes_http_keeper_stream.For_testing.direct_reply_terminal_error
      (Some payload_json) "hi"
  with
  | Some
      (Keeper_request_failure.Reply_contract_rejected
         { field = Keeper_request_failure.Turn_outcome; _ }) -> ()
  | Some _ | None ->
    fail "a payload with no turn_outcome must name the contract field it broke"

let test_keeper_tool_failure_log_details_include_preview_and_class () =
  let error_body = String.make 260 'x' in
  let details =
    Server_routes_http_keeper_stream.For_testing.keeper_tool_failure_log_details
      ~tool_name:"masc_keeper_msg"
      ~agent_name:"agent-1"
      ~duration_ms:123
      ~streaming:true
      ~error_body
      ~failure_class:Tool_result.Policy_rejection
  in
  check string "event_family" "tool_call_failure"
    (json_string_field "event_family" (Some details));
  check string "failure_class" "policy_rejection"
    (json_string_field "failure_class" (Some details));
  check string "error_body_preview" (String.make 197 'x' ^ "...")
    (json_string_field "error_body_preview" (Some details));
  check string "tool_name" "masc_keeper_msg"
    (json_string_field "tool_name" (Some details));
  check string "agent_name" "agent-1"
    (json_string_field "agent_name" (Some details));
  match details with
  | `Assoc fields ->
      (match List.assoc_opt "streaming" fields with
      | Some (`Bool true) -> ()
      | _ -> fail "expected streaming=true");
      (match List.assoc_opt "error_body_truncated" fields with
       | Some (`Bool true) -> ()
       | _ -> fail "expected error_body_truncated=true");
      (match List.assoc_opt "error_body_bytes" fields with
       | Some (`Int 260) -> ()
       | _ -> fail "expected error_body_bytes=260");
      Alcotest.(check bool)
        "full error body omitted from log details"
        false
        (List.mem_assoc "error_body" fields)
  | _ -> fail "expected Assoc"

let canonical_empty_reply_for_outcome outcome =
  let body =
    `Assoc
      [
        ("runtime_class", `String "keeper");
        ("turn_outcome", `String outcome);
        ("turn_ref", `String "canonical-outcome#1");
        ("reply", `String "");
      ]
    |> Yojson.Safe.to_string
  in
  match
    Server_routes_http_keeper_stream.For_testing.canonical_reply_payload_of_body
      ~redact_text:Fun.id body
  with
  | Ok canonical -> canonical
  | Error error ->
    fail
      (Server_keeper_chat_reply.canonical_reply_payload_error_to_string
         error)

let test_redacted_reply_rewrite_preserves_typed_no_visible_outcome () =
  let canonical = canonical_empty_reply_for_outcome "no_visible_reply" in
  let rewritten = Some canonical.payload_json in
  check string "redacted reply remains empty" "" canonical.visible_reply;
  check string "typed no-visible outcome remains unchanged" "no_visible_reply"
    (json_string_field Keeper_turn_outcome.wire_key rewritten);
  let err =
    Server_routes_http_keeper_stream.For_testing.direct_reply_terminal_error
      rewritten canonical.visible_reply
  in
  check bool "stream projection cannot override no-visible terminal contract" true
    (Option.is_some err)

let test_redacted_reply_rewrite_preserves_checkpoint_payload () =
  let canonical = canonical_empty_reply_for_outcome "continuation_checkpoint" in
  let rewritten = Some canonical.payload_json in
  check string "checkpoint outcome is semantic" "continuation_checkpoint"
    (json_string_field Keeper_turn_outcome.wire_key rewritten);
  check string "checkpoint reply remains hidden" "" canonical.visible_reply

let vision_provider_cfg () =
  Llm_provider.Provider_config.make
    ~kind:Llm_provider.Provider_config.OpenAI_compat
    ~model_id:"minimax-m3"
    ~base_url:"http://127.0.0.1.invalid"
    ()

let test_runtime_run_blocks_appends_multimodal_input_to_agent_core_agent () =
  Eio_main.run
  @@ fun env ->
  Eio.Switch.run
  @@ fun sw ->
  let config =
    Runtime_agent.default_config ~media_store:test_media_store
      ~name:"multimodal-runtime-proof"
      ~provider_cfg:(vision_provider_cfg ())
      ~system_prompt:""
      ~tools:[]
  in
  let config =
    { config with
      session_id = Some "multimodal-runtime-proof-session";
    }
  in
  let agent_ref = ref None in
  let blocks =
    [
      Agent_core.Types.Text "Inspect this";
      Agent_core.Types.image_block ~media_type:"image/png" ~source:((stored_source ~media_type:"image/png" "img"));
    ]
  in
  (match
     Runtime_agent.run_blocks ~sw ~net:env#net ~config ~agent_ref
       ~execution_capture:(Runtime_agent.execution_capture config) blocks
     |> Result.map_error Runtime_agent.run_failure_error
   with
   | Ok result -> (
       match result.Runtime_agent.stop_reason with
       | Runtime_agent.Completed _ -> fail "invalid provider endpoint completed"
       | stop_reason ->
           failf "unexpected stop reason after exit-condition proof: %s"
             (Keeper_execution_receipt_types.stop_reason_to_string stop_reason))
   | Error err -> ignore (Agent_core.Error.to_string err));
  match !agent_ref with
  | None -> fail "expected Runtime_agent.run_blocks to expose built AGENT_CORE agent"
  | Some agent -> (
      match List.rev (Agent_core.Agent.state agent).messages with
      | { Agent_core.Types.role = User; content; _ } :: _ -> (
          check int "stored blocks" 2 (List.length content);
          match content with
          | [
              Agent_core.Types.Text text;
              Agent_core.Types.Image { media_type; source = Agent_core.Types.Stored stored };
            ] ->
              check string "text preserved" "Inspect this" text;
              check string "image media type" "image/png" media_type;
              check bool "the history names the stored image" true
                (stored = Agent_core.History.stored_of_raw "img")
          | _ -> fail "stored user input lost multimodal block shape")
      | _ -> fail "missing appended AGENT_CORE user message")

let multimodal_caps ?(image = false) ?(audio = false) ?(multimodal = false) () =
  { Llm_provider.Capabilities.default_capabilities with
    supports_image_input = image;
    supports_audio_input = audio;
    supports_multimodal_inputs = multimodal;
  }

let test_runtime_multimodal_gate_model_caps_fail_closed () =
  let provider_caps = multimodal_caps ~image:true ~multimodal:true () in
  let model_caps =
    { Runtime_schema.model_capabilities_default with
      supports_image_input = Some false;
      supports_multimodal_inputs = Some false;
    }
  in
  let effective =
    Runtime_agent.For_testing.apply_runtime_model_input_capabilities
      provider_caps
      model_caps
  in
  let blocks =
    [ Agent_core.Types.image_block ~media_type:"image/png" ~source:((stored_source ~media_type:"image/png" "abc")) ]
  in
  match
    Runtime_agent.For_testing.validate_content_blocks_against_capabilities
      ~provider_label:"runtime:deepseek"
      effective
      blocks
  with
  | Ok () -> fail "expected runtime model capability to veto image input"
  | Error
      (Agent_core.Error.Config
         (Agent_core.Error.InvalidConfig { detail; _ })) ->
      check bool "mentions unsupported image" true
        (String_util.string_contains_substring
           ~needle:"unsupported image input"
           detail)
  | Error err -> fail ("unexpected error shape: " ^ Agent_core.Error.to_string err)

let test_runtime_multimodal_gate_lists_required_modalities () =
  let blocks =
    [
      Agent_core.Types.Text "describe these";
      Agent_core.Types.image_block ~media_type:"image/png" ~source:((stored_source ~media_type:"image/png" "abc"));
      Agent_core.Types.audio_block ~media_type:"audio/wav" ~source:((stored_source ~media_type:"audio/wav" "def"));
    ]
  in
  check (list string) "required modalities" [ "image"; "audio" ]
    (Runtime_agent.For_testing.required_modalities_of_content_blocks blocks)

let test_runtime_multimodal_gate_includes_initial_messages () =
  let initial_messages =
    [
      { origin = Llm_provider.Types.Conversation;  Agent_core.Types.role = Agent_core.Types.User;
        content =
          [
            Agent_core.Types.Text "previous image turn";
            Agent_core.Types.image_block ~media_type:"image/png" ~source:((stored_source ~media_type:"image/png" "abc"));
          ];
        name = None;
        tool_call_id = None;
        metadata = [] };
    ]
  in
  check (list string) "history required modalities" [ "image" ]
    (Runtime_agent.For_testing.required_modalities_of_messages initial_messages);
  check (list string) "run required modalities" [ "image" ]
    (Runtime_agent.For_testing.required_modalities_for_run
       ~initial_messages
       ~goal_blocks:[ Agent_core.Types.Text "text-only follow-up" ]);
  let blocks =
    Runtime_agent.For_testing.content_blocks_for_run
      ~initial_messages
      ~goal_blocks:[ Agent_core.Types.Text "text-only follow-up" ]
  in
  match
    Runtime_agent.For_testing.validate_content_blocks_against_capabilities
      ~provider_label:"test:text-only"
      (multimodal_caps ())
      blocks
  with
  | Ok () -> fail "expected image retained in history to be rejected"
  | Error
      (Agent_core.Error.Config
         (Agent_core.Error.InvalidConfig { detail; _ })) ->
      check bool "mentions unsupported history image" true
        (String_util.string_contains_substring
           ~needle:"unsupported image input"
           detail)
  | Error err -> fail ("unexpected error shape: " ^ Agent_core.Error.to_string err)

let test_runtime_multimodal_gate_rejects_unsupported_image () =
  let blocks =
    [ Agent_core.Types.image_block ~media_type:"image/png" ~source:((stored_source ~media_type:"image/png" "abc")) ]
  in
  match
    Runtime_agent.For_testing.validate_content_blocks_against_capabilities
      ~provider_label:"test:text-only"
      (multimodal_caps ())
      blocks
  with
  | Ok () -> fail "expected image input to be rejected for text-only provider"
  | Error
      (Agent_core.Error.Config
         (Agent_core.Error.InvalidConfig { field; detail })) ->
      check string "field" "multimodal_input" field;
      check bool "mentions image" true
        (String_util.string_contains_substring
           ~needle:"unsupported image input"
           detail);
      check bool "mentions provider" true
        (String_util.string_contains_substring
           ~needle:"test:text-only"
           detail)
  | Error err -> fail ("unexpected error shape: " ^ Agent_core.Error.to_string err)

let test_runtime_multimodal_gate_allows_supported_image () =
  let blocks =
    [
      Agent_core.Types.Text "describe this";
      Agent_core.Types.image_block ~media_type:"image/png" ~source:((stored_source ~media_type:"image/png" "abc"));
    ]
  in
  match
    Runtime_agent.For_testing.validate_content_blocks_against_capabilities
      ~provider_label:"test:image"
      (multimodal_caps ~image:true ())
      blocks
  with
  | Ok () -> ()
  | Error err -> fail ("expected image-capable provider to pass: "
                       ^ Agent_core.Error.to_string err)

let test_runtime_multimodal_gate_requires_document_capability () =
  let blocks =
    [
      Agent_core.Types.document_block
        ~media_type:"application/pdf"
        ~source:((stored_source ~media_type:"application/pdf" "abc"));
    ]
  in
  let rejected =
    Runtime_agent.For_testing.validate_content_blocks_against_capabilities
      ~provider_label:"test:multimodal-without-documents"
      (multimodal_caps ~image:true ~multimodal:true ())
      blocks
  in
  let accepted =
    Runtime_agent.For_testing.validate_content_blocks_against_capabilities
      ~provider_label:"test:document-only"
      { (multimodal_caps ()) with supports_document_input = true }
      blocks
  in
  (match rejected with
   | Error
       (Agent_core.Error.Config
          (Agent_core.Error.InvalidConfig { detail; _ })) ->
       check bool "mentions document" true
         (String_util.string_contains_substring
            ~needle:"unsupported document input"
            detail)
   | Ok () -> fail "expected document to require document capability"
   | Error err -> fail ("unexpected error shape: " ^ Agent_core.Error.to_string err));
  match accepted with
  | Ok () -> ()
  | Error err -> fail ("expected document-capable provider to accept document: "
                       ^ Agent_core.Error.to_string err)

let test_surface_context_to_instructions_ignores_empty () =
  let ctx = `Assoc [ ("label", `String "  "); ("fields", `Assoc []) ] in
  check (option string) "empty surface_context" None
    (Server_routes_http_keeper_stream.For_testing.surface_context_to_instructions ctx)

(* Regression for #21465: the keeper_turn (MCP tool path) formatter must render
   the dashboard's `List of {k,v} fields shape rather than silently dropping it,
   and must agree byte-for-byte with the HTTP copilot route now that both share
   one SSOT formatter (Keeper_turn.surface_context_to_instructions). *)
let test_surface_context_mcp_path_renders_list_fields () =
  let ctx =
    Yojson.Safe.from_string
      {|{"label":"Overview","route":"/overview","scene":"fleet view","fields":[{"k":"run","v":"2/5"},{"k":"alert","v":"1"}]}|}
  in
  match KT.For_testing.surface_context_to_instructions ctx with
  | Some instructions ->
      check bool "renders list-shaped field key" true
        (String_util.string_contains_substring ~needle:"run: 2/5" instructions);
      check bool "renders second list-shaped field" true
        (String_util.string_contains_substring ~needle:"alert: 1" instructions);
      check bool "includes co-view header" true
        (String_util.string_contains_substring ~needle:"[Co-view context]" instructions);
      check (option string) "http route matches mcp formatter (single SSOT)"
        (Some instructions)
        (Server_routes_http_keeper_stream.For_testing.surface_context_to_instructions
           ctx)
  | None -> fail "expected list-shaped surface_context to format into instructions"

let test_chat_surface_of_request_labels_copilot_gate () =
  let payload =
    stream_payload_exn ~name:"luna" ~message:"hello" ~channel:"copilot"
      ~channel_workspace_id:"session-7" ()
  in
  let surface = Server_routes_http_keeper_stream.For_testing.chat_surface_of_request payload in
  check string "copilot surface label" "copilot" (Surface_ref.lane_label surface);
  check bool "copilot surface keeps route address" true
    (Surface_ref.equal surface
       (Surface_ref.Gate
          {
            label = "copilot";
            address = [ ("connector", "copilot"); ("workspace_id", "session-7") ];
          }))

let not_slack = Slack_turn_admission_laws.Not_slack

let chat_speaker_of_request =
  Server_routes_http_keeper_stream.For_testing.chat_speaker_of_request ~chat_writer:not_slack

let test_chat_speaker_of_request_copilot_is_owner () =
  let payload =
    stream_payload_exn ~name:"luna" ~message:"hello" ~channel:"copilot"
      ~channel_workspace_id:"session-7" ()
  in
  let speaker = chat_speaker_of_request payload in
  check (option string) "copilot speaker id" None speaker.speaker_id;
  check (option string) "copilot speaker name" None speaker.speaker_name;
  check bool "copilot speaker authority is owner" true
    (speaker.speaker_authority = Keeper_chat_store.Owner)

let test_chat_speaker_of_request_connector_is_external () =
  let payload =
    stream_payload_exn ~name:"luna" ~message:"hello" ~channel:"discord"
      ~channel_user_id:"user-42" ~channel_user_name:"Alice"
      ~channel_workspace_id:"workspace-9" ()
  in
  let speaker = chat_speaker_of_request payload in
  check (option string) "connector speaker id" (Some "user-42") speaker.speaker_id;
  check (option string) "connector speaker name" (Some "Alice") speaker.speaker_name;
  check bool "connector speaker authority is external" true
    (speaker.speaker_authority = Keeper_chat_store.External)

(* Another Keeper's masc_keeper_msg arrives on the agent
   channel with no connector speaker. The typed sender is what keeps it from
   reading as the operator. *)
let test_chat_speaker_of_request_sender_keeper_is_keeper () =
  let keeper_id =
    match Keeper_identity.Keeper_id.of_string "masc-the-leader" with
    | Some keeper_id -> keeper_id
    | None -> fail "keeper id fixture"
  in
  let payload =
    stream_payload_exn ~name:"luna" ~message:"please review" ~channel:"agent"
      ~sender:(Server_keeper_chat_request.Sender_keeper keeper_id) ()
  in
  let speaker = chat_speaker_of_request payload in
  check (option string) "keeper speaker id" (Some "masc-the-leader") speaker.speaker_id;
  check bool "keeper speaker authority is keeper" true
    (speaker.speaker_authority = Keeper_chat_store.Keeper)

(* An HTTP chat request whose channel label reads "agent" names no sender:
   the label is not who sent it, so it stays the owner. *)
let test_chat_speaker_of_request_agent_channel_without_sender_is_owner () =
  let payload = stream_payload_exn ~name:"luna" ~message:"hello" ~channel:"agent" () in
  let speaker = chat_speaker_of_request payload in
  check (option string) "owner speaker id" None speaker.speaker_id;
  check bool "agent channel without sender stays owner" true
    (speaker.speaker_authority = Keeper_chat_store.Owner)

(* A masc_keeper_msg from a session that is not a Keeper's own turn (#55106):
   its line is the agent session's under the name it gave, not the operator's,
   and its turn keeps the tool approval gate. *)
let test_chat_speaker_of_request_agent_session_is_agent_session () =
  let payload =
    stream_payload_exn ~name:"luna" ~message:"please review" ~channel:"agent"
      ~sender:(Server_keeper_chat_request.Agent_session "codex-session") ()
  in
  let speaker = chat_speaker_of_request payload in
  check (option string) "agent session speaker id" (Some "codex-session") speaker.speaker_id;
  check (option string) "agent session speaker name" (Some "codex-session")
    speaker.speaker_name;
  check string "agent session speaker authority" "agent_session"
    (Keeper_chat_store.authority_label speaker.speaker_authority);
  check bool "agent session keeps the approval gate" true
    (Server_routes_http_keeper_stream.For_testing.approval_gate_for_speaker speaker
       ~create:(fun () -> ())
     |> Option.is_some)

(* The sender comes from the stored source the operation runner decodes. The
   tool path writes the Agent surface; with no sender Keeper it is an agent
   session named by [submitted_by]. The chat route writes the Dashboard
   surface, which stays the route's own speaker. *)
let test_request_sender_of_source () =
  let keeper_id =
    match Keeper_identity.Keeper_id.of_string "masc-the-leader" with
    | Some keeper_id -> keeper_id
    | None -> fail "keeper id fixture"
  in
  let decoded ~surface ~sender_keeper =
    let thread_id = "keeper-luna-thread" in
    let continuation_channel =
      match Keeper_continuation_channel.dashboard ~thread_id with
      | Ok channel -> channel
      | Error detail -> fail detail
    in
    let json =
      match
        Keeper_chat_operation_payload.source_to_json ~submitted_by:"codex-session"
          ~thread_id ~continuation_channel ~surface ~channel:"agent"
          ~channel_user_id:"" ~channel_user_name:"" ~channel_workspace_id:""
          ~conversation_id:None ~external_message_id:None ~workspace_id:None
          ~extra_mentions:[] ~sender_keeper
          ~user_row_origin:Keeper_chat_store.Needs_append
      with
      | Ok json -> json
      | Error detail -> fail detail
    in
    match Keeper_chat_operation_payload.source_of_json json with
    | Ok source -> source
    | Error detail -> fail detail
  in
  let sender ~surface ~sender_keeper =
    Server_keeper_chat_request.request_sender_of_source
      (decoded ~surface ~sender_keeper)
  in
  check bool "agent surface without a sender Keeper is an agent session" true
    (sender ~surface:Surface_ref.Agent ~sender_keeper:None
     = Server_keeper_chat_request.Agent_session "codex-session");
  check bool "agent surface with a sender Keeper is that Keeper" true
    (sender ~surface:Surface_ref.Agent ~sender_keeper:(Some keeper_id)
     = Server_keeper_chat_request.Sender_keeper keeper_id);
  check bool "dashboard surface is the route's own speaker" true
    (sender ~surface:(Surface_ref.Dashboard { session_id = None }) ~sender_keeper:None
     = Server_keeper_chat_request.Route_speaker)

(* The speaker the turn stamps on its User message comes from
   the same typed request as the chat row's speaker, case for case. *)
let test_input_speaker_of_request_matches_chat_speaker () =
  let keeper_id =
    match Keeper_identity.Keeper_id.of_string "masc-the-leader" with
    | Some keeper_id -> keeper_id
    | None -> fail "keeper id fixture"
  in
  let slack_account =
    { Keeper_input_speaker.channel = "slack"; user_id = Some "U042"; user_name = Some "Crow" }
  in
  let slack_payload () =
    stream_payload_exn ~name:"luna" ~message:"hello" ~channel:"slack"
      ~channel_user_id:"U042" ~channel_user_name:"Crow" ~channel_workspace_id:"T001" ()
  in
  let cases =
    [ ( "copilot"
      , not_slack
      , stream_payload_exn ~name:"luna" ~message:"hello" ~channel:"copilot"
          ~channel_workspace_id:"session-7" ()
      , Keeper_input_speaker.Person Keeper_input_speaker.Owner )
    ; ( "slack guest"
      , Slack_turn_admission_laws.Guest
      , slack_payload ()
      , Keeper_input_speaker.Person (Keeper_input_speaker.Guest slack_account) )
    ; ( "slack guest without an account id"
      , Slack_turn_admission_laws.Guest
      , stream_payload_exn ~name:"luna" ~message:"hello" ~channel:"slack"
          ~channel_workspace_id:"T001" ()
      , Keeper_input_speaker.Person
          (Keeper_input_speaker.Guest
             { Keeper_input_speaker.channel = "slack"; user_id = None; user_name = None }) )
    ; ( "slack writer the zone refused"
      , Slack_turn_admission_laws.Refused
      , slack_payload ()
      , Keeper_input_speaker.Person (Keeper_input_speaker.External slack_account) )

    ; ( "connector"
      , not_slack
      , stream_payload_exn ~name:"luna" ~message:"hello" ~channel:"discord"
          ~channel_user_id:"user-42" ~channel_user_name:"Alice"
          ~channel_workspace_id:"workspace-9" ()
      , Keeper_input_speaker.Person
          (Keeper_input_speaker.External
             { Keeper_input_speaker.channel = "discord"; user_id = Some "user-42"; user_name = Some "Alice" }) )
    ; ( "sender keeper"
      , not_slack
      , stream_payload_exn ~name:"luna" ~message:"please review" ~channel:"agent"
          ~sender:(Server_keeper_chat_request.Sender_keeper keeper_id) ()
      , Keeper_input_speaker.Person (Keeper_input_speaker.Keeper keeper_id) )
    ; ( "agent channel without sender"
      , not_slack
      , stream_payload_exn ~name:"luna" ~message:"hello" ~channel:"agent" ()
      , Keeper_input_speaker.Person Keeper_input_speaker.Owner )
    ; ( "agent session"
      , not_slack
      , stream_payload_exn ~name:"luna" ~message:"please review" ~channel:"agent"
          ~sender:(Server_keeper_chat_request.Agent_session "codex-session") ()
      , Keeper_input_speaker.Person (Keeper_input_speaker.Agent_session "codex-session") )
    ]
  in
  List.iter
    (fun (label, chat_writer, payload, expected) ->
       let input_speaker =
         Server_routes_http_keeper_stream.For_testing.input_speaker_of_request ~chat_writer
           payload
       in
       check bool (label ^ " input speaker") true
         (Keeper_input_speaker.equal expected input_speaker);
       let chat_authority =
         (Server_routes_http_keeper_stream.For_testing.chat_speaker_of_request ~chat_writer
            payload)
           .speaker_authority
       in
       let input_authority =
         match input_speaker with
         | Keeper_input_speaker.Person Keeper_input_speaker.Owner -> Keeper_chat_store.Owner
         | Keeper_input_speaker.Person (Keeper_input_speaker.Keeper _) -> Keeper_chat_store.Keeper
         | Keeper_input_speaker.Person
             (Keeper_input_speaker.External _ | Keeper_input_speaker.Guest _) ->
           Keeper_chat_store.External
         | Keeper_input_speaker.Person (Keeper_input_speaker.Agent_session _) ->
           Keeper_chat_store.Agent_session
         | Keeper_input_speaker.Host_prompt _ -> fail (label ^ ": a request is never host text")
       in
       check bool (label ^ " agrees with the chat row authority") true
         (chat_authority = input_authority))
    cases

(* ── Filesystem-safe sanitizer ──────────────────────────────────────── *)

let test_filesystem_safe_normal () =
  let result = Gate_keeper_backend.filesystem_safe_or_unknown "workspace-123" in
  check string "safe chars preserved" "workspace-123" result

let test_filesystem_safe_strips_path_traversal () =
  let result = Gate_keeper_backend.filesystem_safe_or_unknown "../../etc/passwd" in
  check string "path traversal sanitized" "______etc_passwd" result

let test_filesystem_safe_empty_to_unknown () =
  let result = Gate_keeper_backend.filesystem_safe_or_unknown "" in
  check string "empty becomes unknown" "unknown" result

let test_filesystem_safe_all_special_to_unknown () =
  let result = Gate_keeper_backend.filesystem_safe_or_unknown "@@@!!!" in
  check string "all special becomes unknown" "unknown" result

let test_filesystem_safe_whitespace_only () =
  let result = Gate_keeper_backend.filesystem_safe_or_unknown "   " in
  check string "whitespace only becomes unknown" "unknown" result

let test_filesystem_safe_with_spaces () =
  let result = Gate_keeper_backend.filesystem_safe_or_unknown "my channel" in
  check string "spaces replaced with underscore" "my_channel" result

let test_filesystem_safe_with_dots () =
  let result = Gate_keeper_backend.filesystem_safe_or_unknown "channel.name" in
  check string "dots replaced with underscore" "channel_name" result

let test_filesystem_safe_newline_and_tab () =
  let result =
    Gate_keeper_backend.filesystem_safe_or_unknown
      ("chan" ^ "\n" ^ "nel" ^ "\t" ^ "name")
  in
  check string "newline and tab replaced" "chan_nel_name" result

let test_filesystem_safe_underscore_only () =
  let result = Gate_keeper_backend.filesystem_safe_or_unknown "___" in
  check string "underscore only becomes unknown" "unknown" result

let test_filesystem_safe_mixed_safe_unsafe () =
  let result = Gate_keeper_backend.filesystem_safe_or_unknown "a-b.c/d e" in
  check string "mixed safe and unsafe chars" "a-b_c_d_e" result

(* ── Agent name security ──────────────────────────────────────────── *)

let test_agent_name_blocks_path_traversal () =
  let agent_name =
    Gate_keeper_backend.agent_name_for_channel_actor
      ~channel:"../etc"
      ~channel_workspace_id:"../../../tmp"
      ~channel_user_id:"attack"
  in
  let has_slash = String.contains agent_name '/' in
  let has_dot = String.contains agent_name '.' in
  check bool "no slash in agent name" false has_slash;
  check bool "no dot in agent name" false has_dot

let test_agent_name_normal_values_unchanged () =
  let agent_name =
    Gate_keeper_backend.agent_name_for_channel_actor
      ~channel:"discord" ~channel_workspace_id:"123" ~channel_user_id:"456"
  in
  check string "normal values pass through" "gate:discord:123:456" agent_name

let test_agent_name_special_chars_sanitized () =
  let agent_name =
    Gate_keeper_backend.agent_name_for_channel_actor
      ~channel:"my chan"
      ~channel_workspace_id:"thread#1"
      ~channel_user_id:"user@2"
  in
  check string "special chars become underscore"
    "gate:my_chan:thread_1:user_2" agent_name

let () =
  Alcotest.run "Gate_keeper_backend"
    [
      ( "helpers",
        [
          test_case "agent name is stable" `Quick
            test_agent_name_for_channel_actor;
          test_case "agent name separates workspaces" `Quick
            test_agent_name_for_channel_actor_separates_workspaces;
          test_case "contextualized message keeps external metadata" `Quick
            test_contextualize_message_includes_external_metadata;
          test_case "a Slack envelope adds what Slack draws" `Quick
            test_contextualize_message_slack_hears_what_slack_draws;
          test_case "context envelope sanitizes metadata lines" `Quick
            test_contextualize_message_sanitizes_context_lines;
          test_case "context envelope includes channel metadata" `Quick
            test_contextualize_message_includes_channel_metadata;
          test_case "context envelope preserves message whitespace" `Quick
            test_contextualize_message_preserves_content;
          test_case "context envelope states reply delivery before the message" `Quick
            test_contextualize_message_states_reply_delivery_before_the_message;
          test_case "chat input preserves text whitespace" `Quick
            test_chat_input_preserves_text_whitespace;
          test_case "blank chat input remains rejected" `Quick
            test_blank_chat_input_still_rejected;
          test_case "stream request accepts connector context" `Quick
            test_parse_keeper_chat_stream_request_accepts_connector_context;
          test_case "stream request rejects unknown fields" `Quick
            test_parse_keeper_chat_stream_request_rejects_unknown_field;
          test_case "stream request requires request id" `Quick
            test_parse_keeper_chat_stream_request_requires_request_id;
          test_case "stream request rejects duplicate fields" `Quick
            test_parse_keeper_chat_stream_request_rejects_duplicate_field;
          test_case "stream request rejects wrong field types" `Quick
            test_parse_keeper_chat_stream_request_rejects_wrong_field_type;
          test_case "stream request rejects partial connector context" `Quick
            test_parse_keeper_chat_stream_request_rejects_partial_connector_context;
          test_case "stream request accepts copilot context" `Quick
            test_parse_keeper_chat_stream_request_accepts_copilot_context;
          test_case "stream request formats surface context" `Quick
            test_parse_keeper_chat_stream_request_formats_surface_context;
          test_case "stream request accepts attachment-only user blocks" `Quick
            test_parse_keeper_chat_stream_request_accepts_attachment_only_user_blocks;
          test_case "stream request rejects unknown user block type" `Quick
            test_parse_keeper_chat_stream_request_rejects_unknown_user_block_type;
          test_case "stream request rejects orphan attachment" `Quick
            test_parse_keeper_chat_stream_request_rejects_orphan_attachment;
          test_case "stream request rejects duplicate attachment id" `Quick
            test_parse_keeper_chat_stream_request_rejects_duplicate_attachment_id;
          test_case "stream request rejects orphan attachment with empty user blocks"
            `Quick
            test_parse_keeper_chat_stream_request_rejects_orphan_attachment_with_empty_user_blocks;
          test_case "stream request names every orphan attachment" `Quick
            test_parse_keeper_chat_stream_request_names_every_orphan_attachment;
          test_case "stream request accepts duplicate attachment reference" `Quick
            test_parse_keeper_chat_stream_request_accepts_duplicate_attachment_reference;
          test_case "stream request accepts request without attachments" `Quick
            test_parse_keeper_chat_stream_request_accepts_request_without_attachments;
          test_case "chat operation input rejects orphan attachment" `Quick
            test_keeper_chat_operation_input_rejects_orphan_attachment;
          test_case "chat operation input accepts referenced attachment" `Quick
            test_keeper_chat_operation_input_accepts_referenced_attachment;
          test_case "multimodal input separates bad payloads from store failures" `Quick
            test_keeper_multimodal_input_separates_bad_payloads_from_store_failures;
          test_case "multimodal input converts user blocks to AGENT_CORE blocks" `Quick
            test_keeper_multimodal_input_converts_user_blocks_to_agent_core_blocks;
          test_case "multimodal parse maps each kind to its constructor" `Quick
            test_keeper_multimodal_parse_maps_each_kind_to_its_constructor;
          test_case "multimodal parse rejects an unknown kind" `Quick
            test_keeper_multimodal_parse_rejects_unknown_kind;
          test_case "multimodal parse accepts image reference carriers" `Quick
            test_keeper_multimodal_parse_accepts_image_reference_carriers;
          test_case "multimodal parse rejects ambiguous image carriers" `Quick
            test_keeper_multimodal_parse_rejects_ambiguous_image_carriers;
          test_case "multimodal reference crosses in native form" `Quick
            test_keeper_multimodal_reference_crosses_in_native_form;
          test_case "multimodal reference round-trips through yojson" `Quick
            test_keeper_multimodal_reference_round_trips_through_yojson;
          test_case "multimodal reference falls back to a text line" `Quick
            test_keeper_multimodal_reference_falls_back_to_a_text_line;
          test_case "multimodal reference does not satisfy attachment referencing" `Quick
            test_keeper_multimodal_reference_does_not_satisfy_attachment_referencing;
          test_case "multimodal input names text documents for the reader" `Quick
            test_keeper_multimodal_input_names_text_documents_for_the_reader;
          test_case "multimodal input preserves binary documents" `Quick
            test_keeper_multimodal_input_preserves_binary_document;
          test_case "multimodal input refuses an unnamed document type" `Quick
            test_keeper_multimodal_input_refuses_an_unnamed_document_type;
          test_case "multimodal input rejects invalid text document payload" `Quick
            test_keeper_multimodal_input_rejects_invalid_text_document_payload;
          test_case "multimodal input accepts mixed-case data URL" `Quick
            test_keeper_multimodal_input_accepts_mixed_case_data_url;
          test_case "multimodal input normalizes inferred data URL MIME" `Quick
            test_keeper_multimodal_input_normalizes_inferred_data_url_mime;
          test_case "multimodal input rejects mismatched data URL MIME" `Quick
            test_keeper_multimodal_input_rejects_mismatched_data_url_mime;
          test_case "multimodal input rejects malformed data URL" `Quick
            test_keeper_multimodal_input_rejects_malformed_data_url;
          test_case "stream args preserve user blocks" `Quick
            test_keeper_stream_args_preserve_user_blocks;
          test_case "stream bridge preserves interleaved thinking and tool" `Quick
            test_keeper_stream_bridge_preserves_interleaved_thinking_and_tool;
          test_case "stream bridge projects reasoning details delta" `Quick
            test_keeper_stream_bridge_projects_reasoning_details_delta;
          test_case "stream bridge observes a content block once" `Quick
            test_keeper_stream_bridge_observes_a_content_block_once;
          test_case "stream bridge preserves tool args snapshots" `Quick
            test_keeper_stream_bridge_preserves_tool_args_snapshot;
          test_case "AGENT_CORE tool-call projection preserves adjacent reasoning" `Quick
            test_agent_core_tool_call_projection_preserves_adjacent_reasoning_groups;
          test_case "AGENT_CORE interleaving matches MASC receipt/progress facts" `Quick
            test_agent_core_interleaving_matches_masc_receipt_and_progress_facts;
          test_case "stream bridge accepts duplicate start before payload" `Quick
            test_keeper_stream_bridge_ignores_replayed_tool_start;
          test_case "stream bridge quarantines duplicate start after payload" `Quick
            test_keeper_stream_bridge_quarantines_duplicate_start_after_payload;
          test_case "stream bridge quarantines args after stop" `Quick
            test_keeper_stream_bridge_quarantines_args_after_stop;
          test_case "stream bridge terminalizes superseded attempt tool" `Quick
            test_keeper_stream_bridge_terminalizes_superseded_attempt_tool;
          test_case "stream bridge preserves authoritative attempt tool" `Quick
            test_keeper_stream_bridge_preserves_authoritative_attempt_tool;
          test_case "stream bridge does not re-quarantine failed attempt tool"
            `Quick
            test_keeper_stream_bridge_does_not_requarantine_failed_attempt_tool;
          test_case "stream bridge freezes late events after incomplete" `Quick
            test_keeper_stream_bridge_freezes_late_events_after_incomplete;
          test_case "stream bridge terminal quarantine is write-once" `Quick
            test_keeper_stream_bridge_terminal_quarantine_is_write_once;
          test_case "stream bridge quarantines transport-failed scope" `Quick
            test_keeper_stream_bridge_quarantines_transport_failed_scope;
          test_case "stream bridge reports an incomplete stream only when one was open" `Quick
            test_keeper_stream_bridge_reports_an_incomplete_stream_only_when_one_was_open;
          test_case "stream bridge reports a stream left open at an attempt boundary" `Quick
            test_keeper_stream_bridge_reports_a_stream_left_open_at_an_attempt_boundary;
          test_case "stream bridge terminalizes conflicting message tool" `Quick
            test_keeper_stream_bridge_terminalizes_conflicting_message_tool;
          test_case "stream bridge rejects replayed tool name drift" `Quick
            test_keeper_stream_bridge_rejects_replayed_tool_name_drift;
          test_case "stream bridge rejects conflicting tool index reuse" `Quick
            test_keeper_stream_bridge_rejects_conflicting_tool_index_reuse;
          test_case "stream bridge isolates tool blocks across messages" `Quick
            test_keeper_stream_bridge_isolates_tool_blocks_across_messages;
          test_case "stream bridge passes through incremental text deltas" `Quick
            test_keeper_stream_bridge_text_delta_passthrough_incremental;
          test_case "stream pipeline normalizes cumulative text once" `Quick
            test_keeper_stream_pipeline_reconciles_cumulative_snapshot_once;
          test_case "stream pipeline drops retransmitted text" `Quick
            test_keeper_stream_pipeline_drops_text_retransmission;
          test_case "stream text normalization resets per response" `Quick
            test_keeper_stream_text_normalization_resets_per_response;
          test_case "stream bridge appends non-prefix text deltas verbatim" `Quick
            test_keeper_stream_bridge_text_delta_appends_unrelated_overlap;
          test_case "stream journal and bus redact a secret split across deltas" `Quick
            test_keeper_stream_journal_and_bus_redact_a_secret_split_across_deltas;
          test_case "stream bridge surfaces AGENT_CORE message metadata" `Quick
            test_keeper_stream_bridge_surfaces_agent_core_message_metadata;
          test_case "stream bridge scopes terminal text to final message" `Quick
            test_keeper_stream_bridge_terminal_text_state_is_message_scoped;
          test_case "stream bridge preserves typed media source" `Quick
            test_keeper_stream_bridge_preserves_typed_media_source;
          test_case "stream bridge rejects media delta for tool block" `Quick
            test_keeper_stream_bridge_rejects_media_delta_for_tool_block;
          test_case "stream bridge surfaces bad media base64" `Quick
            test_keeper_stream_bridge_surfaces_bad_media_base64;
          test_case "stream bridge rejects oversize media payload" `Quick
            test_keeper_stream_bridge_rejects_oversize_media_payload;
          test_case "stream bridge suppresses media after oversize" `Quick
            test_keeper_stream_bridge_suppresses_media_after_oversize;
          test_case "stream bridge joins many media chunks in order" `Quick
            test_keeper_stream_bridge_joins_many_media_chunks_in_order;
          test_case "stream bridge rejects last media chunk over the cap" `Quick
            test_keeper_stream_bridge_rejects_last_media_chunk_over_the_cap;
          test_case "stream bridge rejects media carrier change" `Quick
            test_keeper_stream_bridge_rejects_media_carrier_change;
          test_case "stream bridge rejects unsupported media source" `Quick
            test_keeper_stream_bridge_rejects_unsupported_media_source;
          test_case "stream bridge masks media write failure reason" `Quick
            test_keeper_stream_bridge_masks_media_write_failure_reason;
          test_case "stream bridge rejects reasoning as public text" `Quick
            test_keeper_stream_bridge_rejects_reasoning_as_public_text;
          test_case "stream bridge preserves non-tool block lifecycle" `Quick
            test_keeper_stream_bridge_preserves_non_tool_block_lifecycle;
          test_case "stream bridge rejects tool start missing identity" `Quick
            test_keeper_stream_bridge_rejects_tool_start_missing_identity;
          test_case "stream bridge rejects non-tool start with tool identity" `Quick
            test_keeper_stream_bridge_rejects_non_tool_start_with_tool_identity;
          test_case "stream bridge preserves native tool origin" `Quick
            test_keeper_stream_bridge_preserves_native_tool_origin;
          test_case "stream bridge rejects tool args without start" `Quick
            test_keeper_stream_bridge_rejects_tool_args_without_start;
          test_case "stream protocol error summary includes diagnostics" `Quick
            test_stream_protocol_error_summary_includes_diagnostics;
          test_case "stream bridge surfaces unknown and incomplete events" `Quick
            test_keeper_stream_bridge_surfaces_unknown_and_incomplete_events;
          test_case "stream bridge attempt failures are not turn terminals" `Quick
            test_keeper_stream_bridge_attempt_failures_are_not_turn_terminals;
          test_case "stream bridge timeout quarantines the open tool once" `Quick
            test_keeper_stream_bridge_timeout_quarantines_the_open_tool_once;
          test_case "cut stream is diagnosed once" `Quick
            test_keeper_stream_bridge_cut_stream_is_diagnosed_once;
          test_case "stream bridge surfaces unsupported provider shapes" `Quick
            test_keeper_stream_bridge_surfaces_unsupported_provider_shapes;
          test_case "stream bridge preserves NDJSON parse failure" `Quick
            test_keeper_stream_bridge_preserves_ndjson_parse_failure;
          test_case "stream bridge preserves NDJSON provider error" `Quick
            test_keeper_stream_bridge_preserves_ndjson_provider_error;
          test_case "chat history persists attachment refs not raw media" `Quick
            test_keeper_chat_history_persists_attachment_refs_not_raw_media;
          test_case "user-only chat history persists attachment refs not raw media" `Quick
            test_keeper_chat_user_only_persists_attachment_refs_not_raw_media;
          test_case "canonical reply keeps empty typed reply" `Quick
            test_canonical_reply_payload_keeps_empty_typed_reply;
          test_case "continuation retains completed delivery without operation success" `Quick
            test_continuation_preserves_completed_delivery_without_completing_operation;
          test_case "a handed-over turn ends its running operation" `Quick
            test_a_handed_over_turn_ends_its_running_operation;
          test_case "canonical reply redacts text and preserves evidence" `Quick
            test_canonical_reply_payload_redacts_reply_and_preserves_evidence;
          test_case "canonical reply rejects malformed success bodies" `Quick
            test_canonical_reply_payload_rejects_noncanonical_success_bodies;
          test_case "tool failure log details include error body and failure_class"
            `Quick test_keeper_tool_failure_log_details_include_preview_and_class;
          test_case "direct reply rejects no visible reply" `Quick
            test_direct_reply_terminal_error_rejects_no_visible_reply;
          test_case "direct reply allows continuation checkpoint" `Quick
            test_direct_reply_terminal_error_allows_checkpoint;
          test_case "direct reply names the refused contract field" `Quick
            test_direct_reply_terminal_error_names_the_refused_contract_field;
          test_case "redacted reply rewrite preserves no-visible outcome" `Quick
            test_redacted_reply_rewrite_preserves_typed_no_visible_outcome;
          test_case "redacted reply rewrite preserves checkpoint payload" `Quick
            test_redacted_reply_rewrite_preserves_checkpoint_payload;
          test_case "runtime run_blocks appends multimodal input to AGENT_CORE agent" `Quick
            test_runtime_run_blocks_appends_multimodal_input_to_agent_core_agent;
          test_case "runtime multimodal gate lists required modalities" `Quick
            test_runtime_multimodal_gate_lists_required_modalities;
          test_case "runtime multimodal gate includes initial messages" `Quick
            test_runtime_multimodal_gate_includes_initial_messages;
          test_case "runtime multimodal gate model caps fail closed" `Quick
            test_runtime_multimodal_gate_model_caps_fail_closed;
          test_case "runtime multimodal gate rejects unsupported image" `Quick
            test_runtime_multimodal_gate_rejects_unsupported_image;
          test_case "runtime multimodal gate allows supported image" `Quick
            test_runtime_multimodal_gate_allows_supported_image;
          test_case "runtime document gate uses document capability" `Quick
            test_runtime_multimodal_gate_requires_document_capability;
          test_case "surface context ignores empty fields" `Quick
            test_surface_context_to_instructions_ignores_empty;
          test_case "surface context mcp path renders list fields" `Quick
            test_surface_context_mcp_path_renders_list_fields;
          test_case "copilot request labels gate surface" `Quick
            test_chat_surface_of_request_labels_copilot_gate;
          test_case "copilot request speaker is owner" `Quick
            test_chat_speaker_of_request_copilot_is_owner;
          test_case "connector request speaker is external" `Quick
            test_chat_speaker_of_request_connector_is_external;
          test_case "sender Keeper request speaker is keeper" `Quick
            test_chat_speaker_of_request_sender_keeper_is_keeper;
          test_case "agent channel without sender Keeper stays owner" `Quick
            test_chat_speaker_of_request_agent_channel_without_sender_is_owner;
          test_case "agent session request speaker is agent session" `Quick
            test_chat_speaker_of_request_agent_session_is_agent_session;
          test_case "stored source names the request sender" `Quick
            test_request_sender_of_source;
          test_case "turn input speaker matches the chat row speaker" `Quick
            test_input_speaker_of_request_matches_chat_speaker;
        ] );
      ( "filesystem_safe",
        [
          test_case "safe chars preserved" `Quick test_filesystem_safe_normal;
          test_case "path traversal sanitized" `Quick
            test_filesystem_safe_strips_path_traversal;
          test_case "empty becomes unknown" `Quick
            test_filesystem_safe_empty_to_unknown;
          test_case "all special becomes unknown" `Quick
            test_filesystem_safe_all_special_to_unknown;
          test_case "whitespace only becomes unknown" `Quick
            test_filesystem_safe_whitespace_only;
          test_case "spaces replaced with underscore" `Quick
            test_filesystem_safe_with_spaces;
          test_case "dots replaced with underscore" `Quick
            test_filesystem_safe_with_dots;
          test_case "newline and tab replaced" `Quick
            test_filesystem_safe_newline_and_tab;
          test_case "underscore only becomes unknown" `Quick
            test_filesystem_safe_underscore_only;
          test_case "mixed safe and unsafe chars" `Quick
            test_filesystem_safe_mixed_safe_unsafe;
        ] );
      ( "agent_name_security",
        [
          test_case "blocks path traversal" `Quick
            test_agent_name_blocks_path_traversal;
          test_case "normal values unchanged" `Quick
            test_agent_name_normal_values_unchanged;
          test_case "special chars sanitized" `Quick
            test_agent_name_special_chars_sanitized;
        ] );
    ]
