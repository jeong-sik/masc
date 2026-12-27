open Alcotest
open Masc
open Test_gate_keeper_backend_fixture

module K = Keeper_chat_store

let stored_source ~media_type raw =
  match test_media_store.put ~media_type ~raw with
  | Ok stored -> Agent_core.Types.Stored stored
  | Error error -> failwith (Agent_core.Error.to_string (Agent_core.Error.Media error))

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

(* A reference names no attachment: it resolves at the provider, so an
   attachment shipped alongside only a reference still gets its own block. *)
let test_keeper_multimodal_reference_does_not_stand_in_for_an_attachment () =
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
  let reference =
    Keeper_multimodal_input.User_image
      (Keeper_multimodal_input.Url_ref
         { value = "https://example.test/a.png"; mime_type = None })
  in
  check int "the attachment is added next to the reference" 2
    (List.length
       (Keeper_multimodal_input.normalize_user_blocks
          ~attachments:[ attachment ] [ reference ]));
  check bool "a reference alone stays as it is" true
    (Keeper_multimodal_input.normalize_user_blocks ~attachments:[] [ reference ]
     = [ reference ])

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

let kinds = List.map Runtime_agent.required_modality_to_string

let test_runtime_multimodal_gate_lists_required_modalities () =
  let blocks =
    [
      Agent_core.Types.Text "describe these";
      Agent_core.Types.image_block ~media_type:"image/png" ~source:((stored_source ~media_type:"image/png" "abc"));
      Agent_core.Types.audio_block ~media_type:"audio/wav" ~source:((stored_source ~media_type:"audio/wav" "def"));
    ]
  in
  check (list string) "required modalities" [ "image"; "audio" ]
    (kinds (Runtime_agent.For_testing.required_modalities_of_content_blocks blocks))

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
    (kinds (Runtime_agent.For_testing.required_modalities_of_messages initial_messages));
  check (list string) "run required modalities" [ "image" ]
    (kinds
       (Runtime_agent.For_testing.required_modalities_for_run
          ~initial_messages
          ~goal_blocks:[ Agent_core.Types.Text "text-only follow-up" ]));
  match
    Runtime_agent.For_testing.validate_content_blocks_for_run_against_capabilities
      ~provider_label:"test:text-only"
      (multimodal_caps ())
      ~initial_messages
      ~goal_blocks:[ Agent_core.Types.Text "text-only follow-up" ]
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

let suites =
  [ ( "multimodal input"
    , [ test_case "multimodal input separates bad payloads from store failures" `Quick
            test_keeper_multimodal_input_separates_bad_payloads_from_store_failures
      ; test_case "multimodal input converts user blocks to AGENT_CORE blocks" `Quick
            test_keeper_multimodal_input_converts_user_blocks_to_agent_core_blocks
      ; test_case "multimodal parse maps each kind to its constructor" `Quick
            test_keeper_multimodal_parse_maps_each_kind_to_its_constructor
      ; test_case "multimodal parse rejects an unknown kind" `Quick
            test_keeper_multimodal_parse_rejects_unknown_kind
      ; test_case "multimodal parse accepts image reference carriers" `Quick
            test_keeper_multimodal_parse_accepts_image_reference_carriers
      ; test_case "multimodal parse rejects ambiguous image carriers" `Quick
            test_keeper_multimodal_parse_rejects_ambiguous_image_carriers
      ; test_case "multimodal reference crosses in native form" `Quick
            test_keeper_multimodal_reference_crosses_in_native_form
      ; test_case "multimodal reference round-trips through yojson" `Quick
            test_keeper_multimodal_reference_round_trips_through_yojson
      ; test_case "multimodal reference falls back to a text line" `Quick
            test_keeper_multimodal_reference_falls_back_to_a_text_line
      ; test_case "multimodal reference does not satisfy attachment referencing" `Quick
            test_keeper_multimodal_reference_does_not_stand_in_for_an_attachment
      ; test_case "multimodal input names text documents for the reader" `Quick
            test_keeper_multimodal_input_names_text_documents_for_the_reader
      ; test_case "multimodal input preserves binary documents" `Quick
            test_keeper_multimodal_input_preserves_binary_document
      ; test_case "multimodal input refuses an unnamed document type" `Quick
            test_keeper_multimodal_input_refuses_an_unnamed_document_type
      ; test_case "multimodal input rejects invalid text document payload" `Quick
            test_keeper_multimodal_input_rejects_invalid_text_document_payload
      ; test_case "multimodal input accepts mixed-case data URL" `Quick
            test_keeper_multimodal_input_accepts_mixed_case_data_url
      ; test_case "multimodal input normalizes inferred data URL MIME" `Quick
            test_keeper_multimodal_input_normalizes_inferred_data_url_mime
      ; test_case "multimodal input rejects mismatched data URL MIME" `Quick
            test_keeper_multimodal_input_rejects_mismatched_data_url_mime
      ; test_case "multimodal input rejects malformed data URL" `Quick
            test_keeper_multimodal_input_rejects_malformed_data_url
      ; test_case "stream args preserve user blocks" `Quick
            test_keeper_stream_args_preserve_user_blocks
      ; test_case "runtime run_blocks appends multimodal input to AGENT_CORE agent" `Quick
            test_runtime_run_blocks_appends_multimodal_input_to_agent_core_agent
      ; test_case "runtime multimodal gate lists required modalities" `Quick
            test_runtime_multimodal_gate_lists_required_modalities
      ; test_case "runtime multimodal gate includes initial messages" `Quick
            test_runtime_multimodal_gate_includes_initial_messages
      ; test_case "runtime multimodal gate rejects unsupported image" `Quick
            test_runtime_multimodal_gate_rejects_unsupported_image
      ; test_case "runtime multimodal gate allows supported image" `Quick
            test_runtime_multimodal_gate_allows_supported_image
      ; test_case "runtime document gate uses document capability" `Quick
            test_runtime_multimodal_gate_requires_document_capability
      ] )
  ]
