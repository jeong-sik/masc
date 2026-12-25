open Alcotest
open Masc
open Test_gate_keeper_backend_fixture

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
    ^ Agent_core_sha256.hex raw_media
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
  ^ Agent_core_sha256.hex raw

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
    ~finally:(fun () -> try Fs_compat.remove_tree base_file with _ -> ())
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

let suites =
  [ ( "streamed media"
    , [ test_case "stream bridge preserves typed media source" `Quick
            test_keeper_stream_bridge_preserves_typed_media_source
      ; test_case "stream bridge rejects media delta for tool block" `Quick
            test_keeper_stream_bridge_rejects_media_delta_for_tool_block
      ; test_case "stream bridge surfaces bad media base64" `Quick
            test_keeper_stream_bridge_surfaces_bad_media_base64
      ; test_case "stream bridge rejects oversize media payload" `Quick
            test_keeper_stream_bridge_rejects_oversize_media_payload
      ; test_case "stream bridge suppresses media after oversize" `Quick
            test_keeper_stream_bridge_suppresses_media_after_oversize
      ; test_case "stream bridge joins many media chunks in order" `Quick
            test_keeper_stream_bridge_joins_many_media_chunks_in_order
      ; test_case "stream bridge rejects last media chunk over the cap" `Quick
            test_keeper_stream_bridge_rejects_last_media_chunk_over_the_cap
      ; test_case "stream bridge rejects media carrier change" `Quick
            test_keeper_stream_bridge_rejects_media_carrier_change
      ; test_case "stream bridge rejects unsupported media source" `Quick
            test_keeper_stream_bridge_rejects_unsupported_media_source
      ; test_case "stream bridge masks media write failure reason" `Quick
            test_keeper_stream_bridge_masks_media_write_failure_reason
      ] )
  ]
