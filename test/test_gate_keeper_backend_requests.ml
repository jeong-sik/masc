open Alcotest
open Masc
open Test_gate_keeper_backend_fixture

module K = Keeper_chat_store
module KT = Keeper_turn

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
  | Error err -> check bool "missing id is named" true (string_contains err "request_id")
;;

let test_parse_keeper_chat_stream_request_rejects_duplicate_field () =
  let body = {|{"request_id":"kmsg-duplicate","name":"luna","name":"other","message":"hello"}|} in
  match Server_keeper_chat_request.parse_keeper_chat_stream_request ~media_store:test_media_store body with
  | Ok _ -> fail "expected duplicate fields to be rejected"
  | Error err ->
    check bool "duplicate field is named" true (string_contains err "name")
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
      check bool "custom instructions" true
        (payload.guidance = Keeper_chat_operation_payload.Ordinary (Some "focus on overview"));
      check bool "surface context absent" true (Option.is_none payload.surface_context)
  | Error err -> fail ("expected copilot context to parse: " ^ err)

let test_parse_keeper_chat_stream_request_formats_surface_context () =
  let body =
    {|{"request_id":"kmsg-surface","name":"luna","message":"hello","channel":"copilot","channel_workspace_id":"session-7","surface_context":{"label":"Overview","route":"/overview","scene":"fleet view","fields":[{"k":"run","v":"2/5"},{"k":"alert","v":"1"}]}}|}
  in
  match Server_keeper_chat_request.parse_keeper_chat_stream_request ~media_store:test_media_store body with
  | Ok payload ->
      check string "channel" "copilot" payload.channel;
      check bool "no custom instructions" true
        (payload.guidance = Keeper_chat_operation_payload.Ordinary None);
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

(* An address in [data] that is not the address of the attachment's own id
   would give one attachment two files. *)
let test_parse_attachments_takes_only_the_own_address () =
  let own = Agent_core_sha256.digest_string "own" |> Attachment_store.id_of_sha256 in
  let other = Agent_core_sha256.digest_string "other" |> Attachment_store.id_of_sha256 in
  let address id = Attachment_store.url_prefix ^ id in
  let parse id data =
    Keeper_multimodal_input.parse_attachments
      (`Assoc
        [ ( "attachments"
          , `List
              [ `Assoc [ "id", `String id; "type", `String "image"; "data", `String data ] ] )
        ])
  in
  List.iter
    (fun (id, data) ->
       match parse id data with
       | Ok _ -> fail ("an address that does not name the attachment was taken: " ^ data)
       | Error err ->
         check bool "the field is named" true (string_contains err "attachments[0].data"))
    [ own, address other; own, address "not-an-id"; "att-img", address own ];
  List.iter
    (fun data ->
       match parse own data with
       | Ok [ attachment ] -> check string "the own address" (address own) attachment.K.data
       | Ok _ | Error _ -> fail "expected the attachment's own address to be taken")
    [ ""; address own; address own ^ "?download=1" ]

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

(* A PDF that a request calls an image was given to the model as an image, so
   nobody read the document. The media type says what a file is: the one the
   request names, the one its data URL names, or the one the store keeps. A
   video type leaves the sender's word, because a sound recording is often
   named by its container. *)
let test_a_file_is_taken_for_what_its_media_type_says () =
  let base_path = Unix.realpath (Filename.temp_dir "chat-file-kind-" "") in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base_path) @@ fun () ->
  let pdf = "%PDF-1.7\n1 0 obj\n<<>>\nendobj\n%%EOF\n" in
  let stored =
    match
      Attachment_store.put ~declared_mime:"application/pdf" ~filename:"a.pdf"
        ~origin:Attachment_store.User_upload ~created_by:"user"
        ~retention:Attachment_store.Durable
        (Attachment_store.create ~base_path)
        ~bytes:pdf
    with
    | Ok meta -> meta
    | Error error -> fail (Attachment_store.put_error_to_string error)
  in
  let given_to_the_model file =
    let body =
      Yojson.Safe.to_string
        (`Assoc
          [ "request_id", `String "kmsg-file-kind"
          ; "name", `String "luna"
          ; "message", `String "read this"
          ; "attachments", `List [ `Assoc file ]
          ])
    in
    match
      Server_keeper_chat_request.parse_keeper_chat_stream_request
        ~stored_files:{ Server_keeper_chat_request.base_path; readers = [] }
        ~media_store:test_media_store body
    with
    | Error reason -> fail ("expected the file to be accepted: " ^ reason)
    | Ok payload ->
      Keeper_invocation_contract.direct_message_user_agent_core_blocks payload.direct_message
      |> Option.value ~default:[]
      |> List.filter_map (function
        | Agent_core.Types.Image { media_type; _ } -> Some ("image", media_type)
        | Agent_core.Types.Document { media_type; _ } -> Some ("document", media_type)
        | Agent_core.Types.Audio { media_type; _ } -> Some ("audio", media_type)
        (* The text that names the file. *)
        | Agent_core.Types.Text _ -> None
        | _ -> fail "expected nothing but the file and its name")
  in
  let data_url mime_type bytes =
    Printf.sprintf "data:%s;base64,%s" mime_type (Base64.encode_string bytes)
  in
  let inline ~called ~mime_type bytes =
    [ "id", `String "f1"
    ; "type", `String called
    ; "mime_type", `String mime_type
    ; "data", `String (data_url mime_type bytes)
    ]
  in
  List.iter
    (fun (label, file, expected) ->
       check (list (pair string string)) label [ expected ] (given_to_the_model file))
    [ ( "a PDF called an image"
      , inline ~called:"image" ~mime_type:"application/pdf" pdf
      , ("document", "application/pdf") )
    ; ( "a PDF that only its data URL names"
      , [ "id", `String "f1"
        ; "type", `String "image"
        ; "data", `String (data_url "application/pdf" pdf)
        ]
      , ("document", "application/pdf") )
    ; ( "a stored PDF called an image"
      , [ "id", `String stored.id; "type", `String "image" ]
      , ("document", "application/pdf") )
    ; ( "a picture called a document"
      , inline ~called:"document" ~mime_type:"image/png" "picture"
      , ("image", "image/png") )
    ; ( "a recording in a video container"
      , inline ~called:"audio" ~mime_type:"video/webm" "sound"
      , ("audio", "video/webm") )
    ]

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
  match KT.surface_context_to_instructions ctx with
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
  let owner =
    match Authz_types.User_id.of_string "owner-1" with
    | Ok person -> person
    | Error (_ : Authz_id.error) -> fail "person id fixture"
  in
  let cases =
    [ ( "copilot"
      , not_slack
      , stream_payload_exn ~name:"luna" ~message:"hello" ~channel:"copilot"
          ~channel_workspace_id:"session-7" ()
      , Keeper_input_speaker.Person Keeper_input_speaker.Owner )
    ; ( "slack owner"
      , Slack_turn_admission_laws.Allowed owner
      , slack_payload ()
      , Keeper_input_speaker.Person (Keeper_input_speaker.Owner_account slack_account) )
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
             ( Keeper_input_speaker.Owner_account _ | Keeper_input_speaker.External _
             | Keeper_input_speaker.Guest _ ) ->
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

let suites =
  [ ( "filesystem_safe"
    , [ test_case "safe chars preserved" `Quick test_filesystem_safe_normal
      ; test_case "path traversal sanitized" `Quick
            test_filesystem_safe_strips_path_traversal
      ; test_case "empty becomes unknown" `Quick
            test_filesystem_safe_empty_to_unknown
      ; test_case "all special becomes unknown" `Quick
            test_filesystem_safe_all_special_to_unknown
      ; test_case "whitespace only becomes unknown" `Quick
            test_filesystem_safe_whitespace_only
      ; test_case "spaces replaced with underscore" `Quick
            test_filesystem_safe_with_spaces
      ; test_case "dots replaced with underscore" `Quick
            test_filesystem_safe_with_dots
      ; test_case "newline and tab replaced" `Quick
            test_filesystem_safe_newline_and_tab
      ; test_case "underscore only becomes unknown" `Quick
            test_filesystem_safe_underscore_only
      ; test_case "mixed safe and unsafe chars" `Quick
            test_filesystem_safe_mixed_safe_unsafe
      ] )
  ; ( "agent_name_security"
    , [ test_case "blocks path traversal" `Quick
            test_agent_name_blocks_path_traversal
      ; test_case "normal values unchanged" `Quick
            test_agent_name_normal_values_unchanged
      ; test_case "special chars sanitized" `Quick
            test_agent_name_special_chars_sanitized
      ] )
  ; ( "messages and requests"
    , [ test_case "agent name is stable" `Quick
            test_agent_name_for_channel_actor
      ; test_case "agent name separates workspaces" `Quick
            test_agent_name_for_channel_actor_separates_workspaces
      ; test_case "contextualized message keeps external metadata" `Quick
            test_contextualize_message_includes_external_metadata
      ; test_case "a Slack envelope adds what Slack draws" `Quick
            test_contextualize_message_slack_hears_what_slack_draws
      ; test_case "context envelope sanitizes metadata lines" `Quick
            test_contextualize_message_sanitizes_context_lines
      ; test_case "context envelope includes channel metadata" `Quick
            test_contextualize_message_includes_channel_metadata
      ; test_case "context envelope preserves message whitespace" `Quick
            test_contextualize_message_preserves_content
      ; test_case "context envelope states reply delivery before the message" `Quick
            test_contextualize_message_states_reply_delivery_before_the_message
      ; test_case "chat input preserves text whitespace" `Quick
            test_chat_input_preserves_text_whitespace
      ; test_case "blank chat input remains rejected" `Quick
            test_blank_chat_input_still_rejected
      ; test_case "stream request accepts connector context" `Quick
            test_parse_keeper_chat_stream_request_accepts_connector_context
      ; test_case "stream request rejects unknown fields" `Quick
            test_parse_keeper_chat_stream_request_rejects_unknown_field
      ; test_case "stream request requires request id" `Quick
            test_parse_keeper_chat_stream_request_requires_request_id
      ; test_case "stream request rejects duplicate fields" `Quick
            test_parse_keeper_chat_stream_request_rejects_duplicate_field
      ; test_case "stream request rejects wrong field types" `Quick
            test_parse_keeper_chat_stream_request_rejects_wrong_field_type
      ; test_case "stream request rejects partial connector context" `Quick
            test_parse_keeper_chat_stream_request_rejects_partial_connector_context
      ; test_case "stream request accepts copilot context" `Quick
            test_parse_keeper_chat_stream_request_accepts_copilot_context
      ; test_case "stream request formats surface context" `Quick
            test_parse_keeper_chat_stream_request_formats_surface_context
      ; test_case "stream request accepts attachment-only user blocks" `Quick
            test_parse_keeper_chat_stream_request_accepts_attachment_only_user_blocks
      ; test_case "stream request rejects unknown user block type" `Quick
            test_parse_keeper_chat_stream_request_rejects_unknown_user_block_type
      ; test_case "stream request rejects orphan attachment" `Quick
            test_parse_keeper_chat_stream_request_rejects_orphan_attachment
      ; test_case "stream request rejects duplicate attachment id" `Quick
            test_parse_keeper_chat_stream_request_rejects_duplicate_attachment_id
      ; test_case "an attachment takes only its own address" `Quick
            test_parse_attachments_takes_only_the_own_address
      ; test_case "stream request rejects orphan attachment with empty user blocks"
            `Quick
            test_parse_keeper_chat_stream_request_rejects_orphan_attachment_with_empty_user_blocks
      ; test_case "stream request names every orphan attachment" `Quick
            test_parse_keeper_chat_stream_request_names_every_orphan_attachment
      ; test_case "stream request accepts duplicate attachment reference" `Quick
            test_parse_keeper_chat_stream_request_accepts_duplicate_attachment_reference
      ; test_case "a file is taken for what its media type says" `Quick
            test_a_file_is_taken_for_what_its_media_type_says
      ; test_case "stream request accepts request without attachments" `Quick
            test_parse_keeper_chat_stream_request_accepts_request_without_attachments
      ; test_case "chat operation input rejects orphan attachment" `Quick
            test_keeper_chat_operation_input_rejects_orphan_attachment
      ; test_case "chat operation input accepts referenced attachment" `Quick
            test_keeper_chat_operation_input_accepts_referenced_attachment
      ] )
  ; ( "surfaces and speakers"
    , [ test_case "surface context ignores empty fields" `Quick
            test_surface_context_to_instructions_ignores_empty
      ; test_case "surface context mcp path renders list fields" `Quick
            test_surface_context_mcp_path_renders_list_fields
      ; test_case "copilot request labels gate surface" `Quick
            test_chat_surface_of_request_labels_copilot_gate
      ; test_case "copilot request speaker is owner" `Quick
            test_chat_speaker_of_request_copilot_is_owner
      ; test_case "connector request speaker is external" `Quick
            test_chat_speaker_of_request_connector_is_external
      ; test_case "sender Keeper request speaker is keeper" `Quick
            test_chat_speaker_of_request_sender_keeper_is_keeper
      ; test_case "agent channel without sender Keeper stays owner" `Quick
            test_chat_speaker_of_request_agent_channel_without_sender_is_owner
      ; test_case "agent session request speaker is agent session" `Quick
            test_chat_speaker_of_request_agent_session_is_agent_session
      ; test_case "stored source names the request sender" `Quick
            test_request_sender_of_source
      ; test_case "turn input speaker matches the chat row speaker" `Quick
            test_input_speaker_of_request_matches_chat_speaker
      ] )
  ]
