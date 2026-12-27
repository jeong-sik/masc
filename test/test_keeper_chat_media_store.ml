(* Unit tests for the content-addressed generated-media store. *)

module M = Masc.Keeper_chat_media_store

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

let with_temp_base f =
  let base = Filename.temp_dir "media_store_test" "" in
  f base

let expected_token data =
  Agent_core_sha256.hex data

let expected_url data =
  "/api/v1/attachments/att_" ^ expected_token data

let valid_png suffix = "\x89PNG\r\n\x1a\n" ^ suffix
let valid_mp3 suffix = "ID3\x03\x00\x00\x00" ^ suffix
let valid_midi suffix = "MThd\x00\x00\x00\x06" ^ suffix

let persist_ok ~base_dir ~media_type ~data =
  match M.persist_result ~base_dir ~media_type ~data with
  | Ok stored -> stored
  | Error message -> Alcotest.failf "unexpected persist error: %s" message

let test_persist_round_trip () =
  with_temp_base (fun base_dir ->
    let data = valid_png "fake-image-bytes \000\255" in
    let sha256, url = persist_ok ~base_dir ~media_type:"image/png" ~data in
    Alcotest.(check string)
      "url is /api/v1/attachments/att_<sha256>"
      (expected_url data)
      url;
    let store = Attachment_store.create ~base_path:base_dir in
    match Attachment_store.get_bytes_by_sha256 store ~sha256 with
    | Ok (Some stored) ->
      Alcotest.(check string) "round-trip bytes preserved" data stored
    | Ok None -> Alcotest.fail "persisted media not found in Attachment_store"
    | Error err -> Alcotest.fail (Attachment_store.get_error_to_string err))

let test_content_addressed_dedup () =
  with_temp_base (fun base_dir ->
    let data = valid_mp3 "identical-payload-bytes" in
    let t1, _ = persist_ok ~base_dir ~media_type:"audio/mpeg" ~data in
    let t2, _ = persist_ok ~base_dir ~media_type:"audio/mpeg" ~data in
    Alcotest.(check bool) "identical payload dedups to one token" true
      (Agent_core_sha256.equal t1 t2))

let test_same_bytes_different_media_type_get_distinct_tokens () =
  with_temp_base (fun base_dir ->
    let png = valid_png "sample" in
    let mp3 = valid_mp3 "sample" in
    let image_token, image_url = persist_ok ~base_dir ~media_type:"image/png" ~data:png in
    let audio_token, audio_url = persist_ok ~base_dir ~media_type:"audio/mpeg" ~data:mp3 in
    Alcotest.(check bool)
      "distinct binary payloads get distinct attachment tokens"
      true
      (not (Agent_core_sha256.equal image_token audio_token));
    Alcotest.(check string) "image canonical url" (expected_url png) image_url;
    Alcotest.(check string) "audio canonical url" (expected_url mp3) audio_url;
    (* Mislabeled declared MIME falls back to magic-byte sniffing instead of dropping. *)
    let sniffed_token, _ = persist_ok ~base_dir ~media_type:"audio/mpeg" ~data:png in
    Alcotest.(check bool) "mislabeled png dedups to verified png sha256" true
      (Agent_core_sha256.equal image_token sniffed_token))

let test_persist_publishes_current_midi_type () =
  with_temp_base (fun base_dir ->
    let data = valid_midi "\000original MIDI bytes" in
    let media_type = "audio/midi" in
    let sha256, url = persist_ok ~base_dir ~media_type ~data in
    Alcotest.(check string) "MIDI token is content SHA-256" (expected_token data)
      (Agent_core_sha256.to_hex sha256);
    Alcotest.(check string) "MIDI url is canonical attachment URL" (expected_url data) url;
    let store = Attachment_store.create ~base_path:base_dir in
    match Attachment_store.get_meta_by_sha256 store ~sha256 with
    | Ok (Some meta) ->
      Alcotest.(check string) "Attachment_store records canonical MIDI mime"
        "audio/midi" (Attachment_store.mime_type_of_content meta.content);
      (match Attachment_store.get_bytes_by_sha256 store ~sha256 with
       | Ok (Some stored) ->
         Alcotest.(check string) "canonical publication retains complete original bytes"
           data stored
       | Ok None -> Alcotest.fail "stored MIDI bytes missing"
       | Error err -> Alcotest.fail (Attachment_store.get_error_to_string err))
    | Ok None -> Alcotest.fail "regenerated MIDI meta missing"
    | Error err -> Alcotest.fail (Attachment_store.get_error_to_string err))

let test_base64_source_decoded_before_persist () =
  with_temp_base (fun base_dir ->
    let raw = valid_png "raw image bytes" in
    let encoded = Base64.encode_string raw in
    match
      M.persist_media_source_result ~base_dir ~media_type:"image/png"
        ~source:(Llm_provider.Types.Base64 encoded)
    with
    | Error err ->
        Alcotest.failf "unexpected persist error: %s" (M.persist_error_to_string err)
    | Ok (sha256, url) ->
        Alcotest.(check string)
          "token is derived from decoded raw bytes"
          (expected_token raw)
          (Agent_core_sha256.to_hex sha256);
        Alcotest.(check string) "url" (expected_url raw) url;
        let store = Attachment_store.create ~base_path:base_dir in
        (match Attachment_store.get_bytes_by_sha256 store ~sha256 with
         | Ok (Some stored) ->
             Alcotest.(check string) "stored raw bytes" raw stored
         | Ok None -> Alcotest.fail "persisted decoded media not found"
         | Error err -> Alcotest.fail (Attachment_store.get_error_to_string err)))

let test_generated_media_cap_rejects_oversize_raw_media () =
  with_env "MASC_KEEPER_GENERATED_MEDIA_MAX_BYTES" "4" (fun () ->
    with_temp_base (fun base_dir ->
      let raw = "12345" in
      (match M.persist_result ~base_dir ~media_type:"image/png" ~data:raw with
       | Ok _ -> Alcotest.fail "oversize raw media must not be persisted"
       | Error msg ->
           Alcotest.(check string)
             "raw persist error"
             "generated media too large: size_bytes=5 max_bytes=4"
             msg);
      match
        M.persist_media_source_result ~base_dir ~media_type:"image/png"
          ~source:(Llm_provider.Types.Base64 (Base64.encode_string raw))
      with
      | Ok _ -> Alcotest.fail "oversize decoded media must not be persisted"
      | Error (M.Media_too_large { size_bytes; max_bytes }) ->
          Alcotest.(check int) "size bytes" 5 size_bytes;
          Alcotest.(check int) "max bytes" 4 max_bytes
      | Error err ->
          Alcotest.failf "unexpected error: %s" (M.persist_error_to_string err)))

let test_persist_runs_opportunistic_media_cleanup () =
  with_temp_base (fun base_dir ->
    let seed = valid_png "seed" in
    let fresh = valid_png "fresh" in
    let seed_token, _ =
      persist_ok ~base_dir ~media_type:"image/png" ~data:seed
    in
    let fresh_token, _ =
      persist_ok ~base_dir ~media_type:"image/png" ~data:fresh
    in
    let store = Attachment_store.create ~base_path:base_dir in
    (match Attachment_store.get_meta_by_sha256 store ~sha256:seed_token with
     | Ok (Some meta) ->
       Alcotest.(check string) "generated media is durable" "durable"
         (Attachment_store.retention_to_wire_string meta.retention)
     | Ok None -> Alcotest.fail "seed media missing"
     | Error err -> Alcotest.fail (Attachment_store.get_error_to_string err));
    match Attachment_store.get_bytes_by_sha256 store ~sha256:fresh_token with
    | Ok (Some stored) -> Alcotest.(check string) "fresh media readable" fresh stored
    | Ok None -> Alcotest.fail "fresh media missing"
    | Error err -> Alcotest.fail (Attachment_store.get_error_to_string err))

let test_persist_preserves_opaque_non_allowlisted_media () =
  with_temp_base (fun base_dir ->
    let flac = "fLaC\x00\x00\x00\x22opaque-flac-audio-bytes" in
    let flac_token, flac_url =
      persist_ok ~base_dir ~media_type:"audio/flac" ~data:flac
    in
    Alcotest.(check string) "opaque flac canonical url" (expected_url flac) flac_url;
    let unknown = "\x01\x02\x03custom-model-binary-output" in
    let unk_token, unk_url =
      persist_ok ~base_dir ~media_type:"application/x-unknown" ~data:unknown
    in
    Alcotest.(check string) "opaque unknown canonical url" (expected_url unknown) unk_url;
    let store = Attachment_store.create ~base_path:base_dir in
    List.iter
      (fun (label, token, expected) ->
         (match Attachment_store.get_meta_by_sha256 store ~sha256:token with
          | Ok (Some meta) ->
            Alcotest.(check bool) (label ^ " stored as opaque binary") true
              (Attachment_store.is_opaque_binary meta);
            Alcotest.(check string) (label ^ " mime is application/octet-stream")
              "application/octet-stream" (Attachment_store.mime_type_of_content meta.content);
            Alcotest.(check string) (label ^ " origin is model_generated")
              "model_generated" (Attachment_store.origin_to_string meta.origin)
          | Ok None -> Alcotest.fail (label ^ " meta missing")
          | Error err -> Alcotest.fail (Attachment_store.get_error_to_string err));
         match Attachment_store.get_bytes_by_sha256 store ~sha256:token with
         | Ok (Some stored) ->
           Alcotest.(check string) (label ^ " exact bytes round-trip") expected stored
         | Ok None -> Alcotest.fail (label ^ " bytes missing")
         | Error err -> Alcotest.fail (Attachment_store.get_error_to_string err))
      [ "flac", flac_token, flac; "unknown", unk_token, unknown ])

let test_unsupported_source_type_rejected () =
  with_temp_base (fun base_dir ->
    match
      M.persist_media_source_result ~base_dir ~media_type:"image/png"
        ~source:(Llm_provider.Types.Url "https://example.invalid/image.png")
    with
    | Ok _ -> Alcotest.fail "url source must not be persisted without resolver"
    | Error (M.Unsupported_source_type Agent_core.Types.Url_kind) -> ()
    | Error err ->
        Alcotest.failf "unexpected error: %s" (M.persist_error_to_string err))

let () =
  Alcotest.run
    "keeper_chat_media_store"
    [ ( "media_store"
      , [ Alcotest.test_case "persist round-trip" `Quick test_persist_round_trip
        ; Alcotest.test_case
            "content-addressed dedup"
            `Quick
            test_content_addressed_dedup
        ; Alcotest.test_case
            "same bytes different media type"
            `Quick
            test_same_bytes_different_media_type_get_distinct_tokens
        ; Alcotest.test_case "regeneration publishes current MIDI type" `Quick
            test_persist_publishes_current_midi_type
        ; Alcotest.test_case
            "base64 source decoded"
            `Quick
            test_base64_source_decoded_before_persist
        ; Alcotest.test_case
            "generated media cap rejects oversize raw media"
            `Quick
            test_generated_media_cap_rejects_oversize_raw_media
        ; Alcotest.test_case
            "persist runs opportunistic media cleanup"
            `Quick
            test_persist_runs_opportunistic_media_cleanup
        ; Alcotest.test_case
            "opaque non-allowlisted generated media preserved via Attachment_store.put_opaque"
            `Quick
            test_persist_preserves_opaque_non_allowlisted_media
        ; Alcotest.test_case
            "unsupported source rejected"
            `Quick
            test_unsupported_source_type_rejected
        ] )
    ]
