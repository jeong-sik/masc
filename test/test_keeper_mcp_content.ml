open Alcotest

module P = Llm_provider.Types
module Keeper_mcp_content = Masc.Keeper_mcp_content

let result ?structured content : Mcp_client.tool_result =
  { is_error = false
  ; text = "preflattened text must not enter the projection"
  ; content = `List content
  ; contract = Mcp_output_contract.empty; structured_content = structured
  }

let text value = `Assoc [ "type", `String "text"; "text", `String value ]

let media kind mime bytes =
  `Assoc [ "type", `String kind; "mimeType", `String mime
         ; "data", `String (Base64.encode_string bytes) ]

let audience roles = `Assoc [ "audience", `List (List.map (fun role -> `String role) roles) ]

let annotated annotations = function
  | `Assoc fields -> `Assoc (("annotations", annotations) :: fields)
  | _ -> fail "fixture content must be an object"

let project raw = match Keeper_mcp_content.project raw with
  | Ok projected -> projected
  | Error detail -> fail detail

let items projected = Option.value projected.Keeper_mcp_content.content_blocks ~default:[]

let blocks projected = List.map (function
  | Keeper_mcp_content.Native_block block -> block
  | Keeper_mcp_content.Binary_resource _ -> fail "expected native content") (items projected)

let kind = function
  | P.Text _ -> "text"
  | P.Image _ -> "image"
  | P.Audio _ -> "audio"
  | P.Document _ -> "document"
  | P.Thinking _ | P.RedactedThinking _ | P.ReasoningDetails _ -> "reasoning"
  | P.ToolReference _ -> "tool_reference"
  | P.ToolUse _ | P.ToolResult _ -> "tool"

let text_blocks values = List.filter_map (function
  | P.Text text -> Some text
  | P.Image _ | P.Audio _ | P.Document _ | P.Thinking _ | P.RedactedThinking _
  | P.ReasoningDetails _ | P.ToolUse _ | P.ToolReference _ | P.ToolResult _ -> None) values

let media_payload = function
  | P.Image { media_type; source = P.Base64 data }
  | P.Audio { media_type; source = P.Base64 data }
  | P.Document { media_type; source = P.Base64 data } -> media_type, Base64.decode_exn data
  | P.Image { source = (P.Url _ | P.File_id _); _ }
  | P.Audio { source = (P.Url _ | P.File_id _); _ }
  | P.Document { source = (P.Url _ | P.File_id _); _ }
  | P.Text _ | P.Thinking _ | P.RedactedThinking _ | P.ReasoningDetails _
  | P.ToolUse _ | P.ToolReference _ | P.ToolResult _ -> fail "expected a native base64 media block"

let check_refused raw = match Keeper_mcp_content.project raw with
  | Error _ -> ()
  | Ok _ -> fail "malformed or unsupported result was accepted"

let test_mixed_content_keeps_order_and_structured_output () =
  let raw = result ~structured:(`Assoc [ "answer", `Int 42 ])
    [ text "first"; media "image" "image/png" "image bytes"
    ; media "audio" "audio/wav" "audio bytes"; text "last" ] in
  let before = Yojson.Safe.to_string raw.content in
  let projected = project raw in
  check (list string) "all model blocks in order"
    [ "text"; "image"; "audio"; "text"; "text" ]
    (List.map kind (blocks projected));
  check (list string) "plain text and structured output coexist"
    [ "first"; "last"; "structuredContent: {\"answer\":42}" ]
    (text_blocks (blocks projected));
  let image_mime, image = media_payload (List.nth (blocks projected) 1) in
  let audio_mime, audio = media_payload (List.nth (blocks projected) 2) in
  check string "image MIME" "image/png" image_mime;
  check string "image bytes" "image bytes" image;
  check string "audio MIME" "audio/wav" audio_mime;
  check string "audio bytes" "audio bytes" audio;
  check string "source envelope remains unchanged" before (Yojson.Safe.to_string raw.content)

let test_audience_filters_every_payload_kind () =
  let visible = annotated (audience [ "assistant" ]) (text "assistant-visible") in
  let shared = annotated (audience [ "user"; "assistant" ]) (text "shared") in
  let hidden value = annotated (audience [ "user" ]) value in
  let projected = project (result
    [ text "unrestricted"; visible; shared
    ; hidden (text "private text")
    ; hidden (media "image" "image/png" "private image")
    ; hidden (media "audio" "audio/wav" "private audio")
    ; hidden (`Assoc [ "type", `String "resource_link"; "uri", `String "private:link" ])
    ; hidden (`Assoc [ "type", `String "resource"; "resource", `Assoc
        [ "uri", `String "private:resource"; "text", `String "private resource" ] ])
    ; hidden (`Assoc [ "type", `String "resource"; "resource", `Assoc
        [ "uri", `String "private:binary"; "blob", `String "cHJpdmF0ZQ==" ] ])
    ; annotated (audience []) (text "nobody") ]) in
  check (list string) "only assistant-visible text survives"
    [ "unrestricted"; "assistant-visible"; "shared" ]
    (text_blocks (blocks projected));
  check string "fallback also excludes private payloads"
    "unrestricted\nassistant-visible\nshared" projected.content;
  let hidden_only = project (result [ hidden (text "private") ]) in
  check string "hidden-only fallback is empty" "" hidden_only.content;
  check bool "no block can expose hidden content" true (Option.is_none hidden_only.content_blocks)

let test_malformed_annotations_and_duplicate_keys_fail_closed () =
  List.iter (fun annotations ->
    check_refused (result [ annotated annotations (text "private") ]))
    [ `Null
    ; `Assoc [ "audience", `String "user" ]
    ; `Assoc [ "audience", `List [ `String "assistant"; `String "unknown" ] ]
    ; `Assoc [ "audience", `List [ `String "user" ]; "audience", `List [ `String "assistant" ] ]
    ; `Assoc [ "priority", `String "1" ]
    ; `Assoc [ "priority", `Int 2 ] ];
  check_refused (result [ `Assoc
    [ "type", `String "text"; "text", `String "first"; "text", `String "second" ] ]);
  check_refused (result [ `Assoc
    [ "type", `String "text"; "text", `String "private"
    ; "annotations", audience [ "user" ]; "annotations", audience [ "assistant" ] ] ]);
  check string "integer priority is valid" "visible"
    (project (result [ annotated (`Assoc [ "priority", `Int 1 ]) (text "visible") ])).content

let resource fields = `Assoc [ "type", `String "resource"; "resource", `Assoc fields ]

let test_shared_images_keep_original_audience () =
  let image bytes = media "image" "image/png" bytes in
  let resource = resource [ "uri", `String "capture:one"; "mimeType", `String "image/png"
                          ; "blob", `String (Base64.encode_string "embedded") ] in
  let input = result ~structured:(image "structured")
      [ image "unrestricted"
      ; annotated (audience [ "assistant" ]) (image "assistant only")
      ; annotated (audience [ "user" ]) (image "user only")
      ; annotated (audience [ "user"; "assistant" ]) resource
      ; annotated (audience []) (image "neither")
      ; media "audio" "audio/wav" "audio"
      ; text (Yojson.Safe.to_string (image "text"))
      ] in
  let shared raw =
    List.map (fun (image : Keeper_mcp_content.shared_image) ->
      image.media_type, Base64.decode_exn image.encoded) (project raw).shared_images in
  check (list (pair string string)) "only native images shared by both audiences, in order"
    [ "image/png", "unrestricted"; "image/png", "embedded" ] (shared input);
  check (list (pair string string)) "failed calls never supply a gallery"
    [] (shared {input with is_error = true})

let test_resources_keep_declared_content_and_links () =
  let text_resource = resource [ "uri", `String "memo:one"; "text", `String "memo body" ] in
  let blob mime = resource [ "uri", `String "resource:one"; "mimeType", `String mime
                          ; "blob", `String (Base64.encode_string "resource bytes") ] in
  List.iter (fun (mime, expected) ->
    check (list string) "resource MIME determines native payload"
      [ "text"; expected ]
      (project (result [ blob mime ]) |> blocks |> List.map kind))
    [ "image/png", "image"; "audio/wav", "audio"; "application/pdf", "document" ];
  let uppercase = project (result [ blob " IMAGE/PNG " ]) |> blocks in
  check string "case-insensitive image MIME is normalized for delivery"
    "image/png" (fst (media_payload (List.nth uppercase 1)));
  let parameterized = project (result [ blob "audio/wav; rate=16000" ]) |> blocks in
  check string "resource classification preserves MIME parameters"
    "audio/wav; rate=16000" (fst (media_payload (List.nth parameterized 1)));
  let texts = project (result [ text_resource ]) |> blocks |> text_blocks in
  check int "resource reference and body stay separate" 2 (List.length texts);
  check string "resource text body" "memo body" (List.nth texts 1);
  let link = `Assoc [ "type", `String "resource_link"; "uri", `String "custom:never-fetch"
                    ; "name", `String "reference"; "mimeType", `String "application/octet-stream" ] in
  check (list string) "a link remains text" [ "text" ]
    (project (result [ link ]) |> blocks |> List.map kind)

let test_generic_binary_resources_preserve_bytes_without_native_guessing () =
  List.iter (fun (mime, bytes) ->
    let mime_fields = match mime with None -> [] | Some value -> [ "mimeType", `String value ] in
    let raw = result [ text "before"; resource
      ([ "uri", `String "archive:one"; "blob", `String (Base64.encode_string bytes) ] @ mime_fields)
      ; text "after" ] in
    match items (project raw) with
    | [ Keeper_mcp_content.Native_block (P.Text "before")
      ; Keeper_mcp_content.Native_block (P.Text _)
      ; Keeper_mcp_content.Binary_resource actual
      ; Keeper_mcp_content.Native_block (P.Text "after") ] ->
      check string "resource URI remains a reference" "archive:one" actual.uri;
      check (option string) "MIME declaration including absence is preserved" mime actual.mime_type;
      check string "exact resource bytes" bytes actual.bytes
    | _ -> fail "binary resource or sibling text was lost or retyped")
    [ Some "application/zip", "PK\003\004archive"
    ; Some "application/octet-stream", "\000\255"
    ; None, "untyped bytes"
    ; None, "" ]

let test_ambiguous_and_malformed_resources_are_refused () =
  List.iter (fun fields -> check_refused (result [ resource fields ]))
    [ [ "uri", `String "r:"; "text", `String "text"; "blob", `String "YQ==" ]
    ; [ "uri", `String "r:"; "blob", `String "not base64" ]
    ; [ "uri", `String "r:"; "blob", `String "YQ=="; "mimeType", `String "application/pdf"
      ; "mime_type", `String "image/png" ]
    ; [ "uri", `String "r:"; "text", `Bool true ] ];
  check_refused (result [ `Assoc [ "type", `String "resource_link"; "uri", `String "r:"
                               ; "name", `Bool false ] ])

let test_invalid_media_and_unknown_items_do_not_echo_source () =
  List.iter (fun data -> check_refused (result [ `Assoc
    [ "type", `String "image"; "mimeType", `String "image/png"; "data", `String data ] ]))
    [ ""; "not base64"; "YQ"; "YQ==\n" ];
  let unknown = result [ `Assoc [ "type", `String "PRIVATE_PAYLOAD"; "text", `String "SECRET" ] ] in
  (match Keeper_mcp_content.project unknown with
   | Ok _ -> fail "unknown item accepted"
   | Error detail -> check string "diagnostic includes no source bytes"
       "MCP content[0]: unsupported or malformed content item" detail);
  check_refused { (result []) with content = `String "not an array" }

let test_structured_only_result_and_hidden_text () =
  let structured = `List [ `Int 1; `String "two" ] in
  let projected = project (result ~structured
    [ annotated (audience [ "user" ]) (text "private") ]) in
  check string "structured-only text" "[1,\"two\"]" projected.content;
  check (list string) "structured output is authoritative content too"
    [ "[1,\"two\"]" ] (text_blocks (blocks projected))

let test_a_text_that_is_the_structured_value_is_read_once () =
  let structured = `Assoc [ "answer", `Int 42; "items", `List [ `String "a" ] ] in
  (* Key order and spacing differ from the value's own serialization. *)
  let copy = "{ \"items\": [\"a\"],\n  \"answer\": 42 }" in
  let projected = project (result ~structured [ text copy ]) in
  check (list string) "the value does not follow its own text" [ copy ]
    (text_blocks (blocks projected));
  check string "the fallback holds it once" copy projected.content;
  let beside = project (result ~structured [ text "Found 1 item"; text copy ]) in
  check (list string) "other text stays beside the one copy" [ "Found 1 item"; copy ]
    (text_blocks (blocks beside))

let test_a_text_that_is_another_value_keeps_the_structured_one () =
  let structured = `Assoc [ "answer", `Int 42 ] in
  List.iter (fun other ->
    let projected = project (result ~structured [ text other ]) in
    check (list string) ("the structured value follows " ^ other)
      [ other; "structuredContent: {\"answer\":42}" ]
      (text_blocks (blocks projected)))
    [ "{\"answer\":43}"
    ; "{\"answer\":42.0}"
    ; "{\"answer\":42,\"more\":true}"
    ; "{\"answer\":42} and a remark"
    (* Yojson reads past a comment; its words are in no value. *)
    ; "{\"answer\":42} // checked by hand"
    ; "{\"answer\":42} /* was 43 */"
    ; "the answer is 42" ]

let test_slashes_and_brackets_inside_a_string_are_text () =
  (* A URL, an escaped quote, opening brackets and comment marks, all inside
     strings. *)
  let structured =
    `Assoc
      [ "url", `String "https://example.com/a/b"
      ; "note", `String "say \"hi\" [{ // /* */"
      ]
  in
  let copy = Yojson.Safe.to_string structured in
  let projected = project (result ~structured [ text copy ]) in
  check (list string) "the value does not follow its own text" [ copy ]
    (text_blocks (blocks projected))

let test_a_copy_hidden_from_the_assistant_does_not_stand_in () =
  let structured = `Assoc [ "answer", `Int 42 ] in
  let projected = project (result ~structured
    [ annotated (audience [ "user" ]) (text "{\"answer\":42}") ]) in
  check (list string) "the assistant still reads the value" [ "{\"answer\":42}" ]
    (text_blocks (blocks projected))

let test_shared_view () =
  let shared = text "🗓️ 한글" and assistant = annotated (audience ["assistant"]) (text "private") in
  let user = annotated (audience ["user"]) (text "user-only") in
  let view = project (result ~structured:(`Int 0) [assistant; user; shared]) in
  let module V = Masc.Keeper_mcp_view in
  let encoded = V.to_json view.shared_view in
  let read = V.of_json encoded |> Option.get in
  let displayed, _ = V.redact ~recorded:view.content (Some read) in
  check string "assistant-only bytes do not reach viewer" ("[REDACTED]\n🗓️ 한글\nstructuredContent: 0") displayed;
  let spans value = Yojson.Safe.Util.member "parts" (V.to_json value) in
  let length = String.length "🗓️ 한글" in
  check bool "shared byte ranges after an assistant-only prefix" true
    (spans read = `List [`List [`String "text"; `Int 8; `Int length];
                        `List [`String "structured"; `Int (9+length); `Int (String.length "structuredContent: 0")]]);
  check bool "no copied text in metadata" false
    (String.exists (fun c -> Char.code c > 127) (Yojson.Safe.to_string encoded));
  check bool "layout cannot nominate another result" true
    (V.for_result ~recorded:"different" ~redacted:"different" read = None);
  check bool "redaction invalidates offsets" true
    (spans (V.for_result ~recorded:view.content ~redacted:"[REDACTED]" read |> Option.get) = `List []);
  let single = project (result ~structured:(`Bool false) [text "false"]) in
  check bool "compatibility copy has just one structured segment" true
    (spans single.shared_view = `List [`List [`String "structured"; `Int 0; `Int 5]]);
  let pair = `Assoc ["a",`Int 1;"b",`Int 2] in
  let duplicate = project (result ~structured:pair
    [text {|{"a":1,"b":2}|}; text {|{"b":2,"a":1}|}]) in
  let kinds = spans duplicate.shared_view |> Yojson.Safe.Util.to_list
    |> List.map (fun s -> Yojson.Safe.Util.index 0 s |> Yojson.Safe.Util.to_string) in
  check (list string) "mark only the first equivalent copy" ["structured";"text"] kinds;
  let summary = V.summary ~sha256:(String.make 64 '0') (Some duplicate.shared_view) in
  check bool "a compact page stays typed without selecting a renderer" true
    (spans summary = `List [] && Option.is_some (V.of_json (V.to_json summary)));
  let secret = project (result [assistant]) in
  check bool "an assistant-only block has no shared span" true (spans secret.shared_view = `List [])

let test_mixed_redaction () =
  let module V = Masc.Keeper_mcp_view in
  let failure, layout = V.redact ~recorded:"summary\nstructuredContent: {\"password\":\"private\"}\nwarning" None in
  check string "mixed result preceding a failure warning"
    "summary\nstructuredContent: {\"password\":\"[REDACTED]\"}\nwarning" failure;
  check bool "untyped failures stay untyped" true (Option.is_none layout);
  let public = List.init 1100 (fun _ -> V.Text, "x") in
  let compose ?(contract=Mcp_output_contract.empty) pieces =
    let body, metadata = V.compose ~schema_check:V.Undeclared ~contract pieces in
    fst (V.redact ~recorded:body (Some metadata)) in
  check string "a large index does not delete public text"
    (String.concat "\n" (List.map snd public)) (compose public);
  let public_text = String.concat "\n" (List.map snd public) in
  check string "compact public runs preserve audience gaps"
    ("[REDACTED]\n" ^ public_text) (compose ((V.Omitted,"private")::public));
  check string "compact public runs preserve adjacent redacted JSON"
    (public_text ^ "\n{\"password\":\"[REDACTED]\",\"rows\":3}")
    (compose (public @ [V.Text, "{\n\"password\":\"private\",\n\"rows\":3\n}"]));
  let uri = "ui://studio/" ^ String.make 16384 'x' in
  let contract = Mcp_output_contract.of_tool
    (`Assoc ["_meta",`Assoc ["ui",`Assoc ["resourceUri", `String uri]]]) |> Result.get_ok in
  check string "drop oversized UI declaration before losing the result"
    "OK" (compose ~contract [V.Text, "OK"]);
  List.iter (fun text ->
    check string "permissive JSON comments cannot escape redaction" {|{"ok":true}|}
      (fst (V.redact ~recorded:text None)))
    [{|{"ok":true /* sk-demo123 */}|}; {|/* sk-demo123 */{"ok":true}|}; {|{"ok":true}// sk-demo123|}];
  let harmless = {|{ "url": "https://example.org/\"//" }|} in
  check string "slashes inside quoted strings keep original offsets" harmless
    (fst (V.redact ~recorded:harmless None));
  let data = `Assoc ["password",`String "private-secret"; "rows", `Int 3] in
  let failed =
    project { (result ~structured:data [text "summary"; annotated (audience ["assistant"]) (text "hidden");
                                         text (Yojson.Safe.pretty_to_string data)]) with is_error=true } in
  check string "error text masks private prose and copied structured fields"
    "summary\n[REDACTED]\n{\"password\":\"[REDACTED]\",\"rows\":3}"
    (fst (V.redact ~recorded:failed.content (Some failed.shared_view)));
  let message = V.warn failed.content in
  let mask = V.failure_mask ~content:failed.content failed.shared_view in
  let check_mask = V.to_json mask |> V.of_json |> Option.get in
  let redacted, layout = V.redact ~recorded:message (Some check_mask) in
  check string "model warning is preserved on both surfaces" (failed.content ^ "\n" ^ V.failure_warning) message;
  check string "hide assistant-only error text with the warning attached"
    (V.warn "summary\n[REDACTED]\n{\"password\":\"[REDACTED]\",\"rows\":3}") redacted;
  let split = project { (result [text "{"; text {|"password":"private-secret"|}; text "}"]) with is_error=true } in
  let split_mask = V.failure_mask ~content:split.content split.shared_view in
  check string "mask a single JSON document assembled before the warning"
    (V.warn {|{"password":"[REDACTED]"}|})
    (V.observed_text ~recorded:(V.warn split.content) (Some split_mask));
  let _, index = V.compose ~schema_check:V.Undeclared ~contract:Mcp_output_contract.empty public in
  let marker = "[masc:blob retained]" in
  let stored = V.stored ~marker index in
  check string "a marker is bound to itself, not to the pre-storage spans" marker
    (V.observed_text ~recorded:marker (Some stored));
  check bool "no stored marker becomes native content" false (V.has_shared_output stored);
  check bool "error index is only a mask" true (Option.is_none layout && V.mask_only check_mask);
  check string "do not reuse the mask on different error bytes" "[REDACTED]"
    (V.observed_text ~recorded:(message ^ "!") (Some check_mask));
  let check_mixed copied =
    let content = [text "summary"] @ if copied then [text (Yojson.Safe.pretty_to_string data)] else [] in
    let projected = project (result ~structured:data content) in
    let redacted, layout = V.redact ~recorded:projected.content (Some projected.shared_view) in
    let prefix = if copied then "" else V.structured_prefix in
    check string "redact embedded JSON without losing ordinary data"
      ("summary\n" ^ prefix ^ {|{"password":"[REDACTED]","rows":3}|}) redacted;
    check bool "only redacted offsets survive" true
      (Option.bind layout (V.for_result ~recorded:redacted ~redacted) = layout && Option.is_some layout)
  in
  List.iter check_mixed [true;false];
  let app = Mcp_output_contract.of_tool (`Assoc ["_meta", `Assoc ["ui", `Assoc
    ["resourceUri",`String "ui://example/sk-demo123/view"]]]) |> Result.get_ok in
  check bool "secret-shaped UI path omitted" true (app.app_resource = None);
  let resource roles = `Assoc ["type",`String "resource";"resource",`Assoc
    ["uri",`String "repo://a/b";"mimeType",`String "text/plain";"text",`String "hidden";
     "annotations",audience roles]] in
  let hidden = project (result [resource ["assistant"]]) in
  let image = `Assoc ["type",`String "resource"; "resource",`Assoc [
    "uri",`String "repo://a/b"; "mimeType",`String "image/png"; "blob", `String (Base64.encode_string "data");
    "annotations",audience ["assistant"]]] in
  check bool "nested audience also gates the gallery" true ((project (result [image])).shared_images = []);
  check string "disjoint roles have no model text" ""
    (project (result [annotated (audience ["assistant"]) (resource ["user"])])).content;
  check bool "invalid nested audience" true
    (Result.is_error (Keeper_mcp_content.project (result [resource ["unknown"]])));
  check bool "nested audience restricts shared display" true
    (Yojson.Safe.Util.member "parts" (V.to_json hidden.shared_view) = `List []);
  check string "user only resource is withheld from assistant" ""
    (project (result [resource ["user"]])).content

let test_output_schema () =
  let declared schema structured =
    let contract = Mcp_output_contract.of_tool (`Assoc ["outputSchema", schema]) |> Result.get_ok in
    { (result ?structured []) with contract } in
  let schema = Yojson.Safe.from_string
      {|{"type":"object","properties":{"rows":{"type":"array","items":{"type":"integer"}}},"required":["rows"]}|} in
  let open Keeper_mcp_content in
  let checked schema value = match project (declared schema (Some value)) with
    | Ok projected -> projected.schema_check
    | Error reason -> Alcotest.fail reason in
  check bool "nested array and extra output fields" true
    (checked schema (`Assoc ["rows", `List [`Int 0]; "more", `Bool false]) = Validated);
  check bool "null can be explicitly present" true
    (checked (`Assoc ["type", `String "null"]) `Null = Validated);
  let wide = `Intlit "9223372036854775807" in
  let integer k v = `Assoc ["type", `String "integer"; k,v] in
  check bool "large value cannot be compared exactly" true
    (checked (integer "minimum" (`Int 0)) wide = Unchecked);
  check bool "large declared bound cannot reject a valid small value" true
    (checked (integer "maximum" wide) (`Int 1) = Unchecked);
  check bool "integral floats canonicalize to a wide integer" true
    (checked (integer "minimum" (`Int 0)) (`Float 1e20) = Unchecked);
  check bool "unbounded large integers remain integers" true
    (checked (`Assoc ["type", `String "integer"]) wide = Validated);
  check bool "ordinary bound still enforced" true
    (Result.is_error (project (declared (integer "minimum" (`Int 0)) (Some (`Int (-1))))));
  check bool "extra fields do not bypass validation" true
    (Result.is_error (project (declared schema (Some (`Assoc ["extra",wide;"rows",`Bool true])))));
  check bool "external reference remains unchecked" true
    (checked (`Assoc ["$ref", `String "https://example.invalid/schema"]) `Null = Unchecked);
  List.iter (fun value ->
    match project (declared schema value) with
    | Ok _ -> fail "expected schema mismatch"
    | Error message ->
        check bool "no rejected data in diagnostics" false (String.contains message '!'))
    [None; Some `Null; Some (`Assoc []); Some (`Assoc ["rows", `List [`String "private!"]])];
  let failed = { (declared schema None) with is_error = true } in
  check bool "tool error preserved" true (Result.is_ok (project failed))

let () = run "Keeper MCP content"
  [ Keeper_mcp_form_cases.cases;
    Keeper_mcp_pending_cases.cases;
    "projection",
    [ test_case "mixed content and structured output" `Quick test_mixed_content_keeps_order_and_structured_output
    ; test_case "audience filtering" `Quick test_audience_filters_every_payload_kind
    ; test_case "strict annotations and duplicate fields" `Quick test_malformed_annotations_and_duplicate_keys_fail_closed
    ; test_case "shared byte spans and redaction" `Quick test_shared_view
    ; test_case "mixed values, URI, nested audiences" `Quick test_mixed_redaction
    ; test_case "declared output validation" `Quick test_output_schema
    ; test_case "shared image audiences" `Quick test_shared_images_keep_original_audience
    ; test_case "resources and links" `Quick test_resources_keep_declared_content_and_links
    ; test_case "generic binary resources" `Quick test_generic_binary_resources_preserve_bytes_without_native_guessing
    ; test_case "resource ambiguity and shape" `Quick test_ambiguous_and_malformed_resources_are_refused
    ; test_case "invalid media and safe diagnostics" `Quick test_invalid_media_and_unknown_items_do_not_echo_source
    ; test_case "structured-only after audience filtering" `Quick test_structured_only_result_and_hidden_text
    ; test_case "a text that is the structured value is read once" `Quick
        test_a_text_that_is_the_structured_value_is_read_once
    ; test_case "a text that is another value keeps the structured one" `Quick
        test_a_text_that_is_another_value_keeps_the_structured_one
    ; test_case "slashes and brackets inside a string are text" `Quick
        test_slashes_and_brackets_inside_a_string_are_text
    ; test_case "a copy hidden from the assistant does not stand in" `Quick
        test_a_copy_hidden_from_the_assistant_does_not_stand_in
    ] ]
