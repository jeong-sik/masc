(** test_observability_redact — Contract tests for observability redaction. *)

open Masc

let artifact_ref_exn ~sha256 ~bytes ~preview ~mime =
  match Tool_output.make_artifact_ref ~sha256 ~bytes ~preview ~mime with
  | Ok r -> r
  | Error e -> Alcotest.fail (Tool_output.make_error_to_string e)

let digest_of_digit digit =
  Result.get_ok (Agent_core_sha256.of_hex (String.make 64 digit))

let digest =
  Alcotest.testable
    (fun ppf value -> Format.pp_print_string ppf (Agent_core_sha256.to_hex value))
    Agent_core_sha256.equal

let test_api_key_redacted () =
  let input = {|{"api_key": "sk-proj-abc123xyz456def789ghi012jkl345"}|} in
  let preview = Observability_redact.redact_preview input in
  Alcotest.(check bool) "no raw key in preview" true
    (not (String_util.contains_substring preview "abc123xyz456"))

let test_url_credential_redacted () =
  let input = "postgres://admin:secretpass@db.host:5432/mydb" in
  let preview = Observability_redact.redact_preview input in
  Alcotest.(check bool) "password masked" true
    (String_util.contains_substring preview "[REDACTED]");
  Alcotest.(check bool) "no raw password" true
    (not (String_util.contains_substring preview "secretpass"))

(* A text with no credential is returned as it is. An [@] in a URL's path or
   query, a URL user with no password, a line of code that names a token or a
   password, and a sentence that says Bearer are not credentials. *)
let test_text_without_a_credential_is_returned_as_is () =
  List.iter
    (fun plain ->
      Alcotest.(check string) "text with no secret is returned as is" plain
        (Observability_redact.redact_text plain))
    [ "keeper=msx-retro-mania turn=12 tool=Execute status=ok"
    ; "https://cdn.jsdelivr.net/npm/react@18.3.1/umd/react.production.min.js"
    ; "npm install from https://registry.npmjs.org/@scope/pkg"
    ; "curl https://example.com/a/b?mail=me@example.com"
    ; "http://localhost:3000/@vite/client"
    ; {|{"url":"https://example.com:443","mail":"me@example.com"}|}
    ; "ssh://git@github.com/owner/repo.git"
    ; "let token = String.trim raw in"
    ; "max_tokens=1000 and password = input(\"pw: \")"
    ; "Send a Bearer token in the Authorization header."
    ]

let test_authorization_header_value_is_masked () =
  List.iter (fun (input, expected) ->
    Alcotest.(check string) "the field name stays and its value is masked" expected
      (Observability_redact.redact_text input))
    [ "Authorization: bearer ya29.synthetic", "Authorization: [REDACTED]"
    ; "authorization: Basic opaque-value", "authorization: [REDACTED]"
    ]

(* One scan decides whether any pass runs, so a text that holds a single kind
   of secret must be enough for it. *)
let test_a_lone_secret_of_each_kind_is_masked () =
  List.iter
    (fun (kind, input, expected) ->
      Alcotest.(check string) kind expected (Observability_redact.redact_text input))
    [ "a PEM block cut before its footer",
      "log\n-----BEGIN " ^ "EC PRIVATE KEY-----\nMIIEbody", "log\n[REDACTED]"
    ; "a header", "curl -H 'X-Auth-Token: tok-val'", "curl -H 'X-Auth-Token: [REDACTED]"
    ; "a header after Hangul", "헤더Cookie: a=b\nnext", "헤더Cookie: [REDACTED]\nnext"
    ; "a token after Hangul", "키" ^ "ghp_" ^ "abcdef0123는 만료", "키[REDACTED]는 만료"
    ; "a bearer token", "run with Bearer " ^ "abcdef123 now", "run with Bearer [REDACTED] now"
    ; "a URL credential", "https://user:" ^ "pw@example.com/a", "https[REDACTED]example.com/a"
    ; "none", "-----BEGIN CERTIFICATE-----\nCookie\nhttps://example.com/a@b",
      "-----BEGIN CERTIFICATE-----\nCookie\nhttps://example.com/a@b"
    ]

let test_max_length_enforced () =
  let long_input = String.make 500 'x' in
  let preview = Observability_redact.redact_preview long_input in
  Alcotest.(check bool) "within limit" true
    (String.length preview <= 220)

(* A byte-indexed cut splits a multibyte character and the result is not valid
   UTF-8. That breaks the whole payload, not the field: the dashboard's
   exact-lane panel rendered nothing because one Korean board comment crossed
   the 1024-byte preview boundary and [response.json()] threw. *)
let is_valid_utf8 (s : string) : bool =
  let len = String.length s in
  let rec go i =
    if i >= len then true
    else
      let c = Char.code s.[i] in
      let width =
        if c < 0x80 then 1
        else if c land 0xE0 = 0xC0 then 2
        else if c land 0xF0 = 0xE0 then 3
        else if c land 0xF8 = 0xF0 then 4
        else 0
      in
      if width = 0 || i + width > len then false
      else
        let rec conts k =
          k = width || (Char.code s.[i + k] land 0xC0 = 0x80 && conts (k + 1))
        in
        conts 1 && go (i + width)
  in
  go 0

let truncation_suffix = "...(truncated)"

let test_truncate_keeps_utf8_valid () =
  (* "\xea\xb0\x80" is 3 bytes, so sweeping max_len exercises every cut
     position modulo the character width. *)
  let korean = String.concat "" (List.init 200 (fun _ -> "\xea\xb0\x80")) in
  for max_len = 1 to 40 do
    let out = Observability_redact.redact_preview ~max_len korean in
    Alcotest.(check bool)
      (Printf.sprintf "valid utf8 at max_len=%d" max_len)
      true (is_valid_utf8 out);
    let body =
      let n = String.length out - String.length truncation_suffix in
      if n >= 0 && String.sub out n (String.length truncation_suffix) = truncation_suffix
      then String.sub out 0 n
      else out
    in
    Alcotest.(check bool)
      (Printf.sprintf "body within budget at max_len=%d" max_len)
      true
      (String.length body <= max_len)
  done

let test_truncate_ascii_cuts_exactly_at_budget () =
  let ascii = String.make 100 'x' in
  let out = Observability_redact.redact_preview ~max_len:40 ascii in
  Alcotest.(check string) "ascii cut is unaffected by the boundary walk"
    (String.make 40 'x' ^ truncation_suffix)
    out

let test_preview_json_strings_keeps_utf8_valid () =
  (* The path the exact-lane registry takes for every run it records. *)
  let korean = String.concat "" (List.init 600 (fun _ -> "\xec\x88\x98\xec\x9a\xa9")) in
  let json = `Assoc [ ("content", `String korean) ] in
  let out =
    Observability_redact.preview_json_strings ~max_len:1024 json
    |> Yojson.Safe.to_string
  in
  Alcotest.(check bool) "serialized preview is valid utf8" true (is_valid_utf8 out)

let test_short_input_unchanged () =
  let input = "hello world" in
  let preview = Observability_redact.redact_preview input in
  Alcotest.(check string) "short input preserved" "hello world" preview

let test_redact_text_does_not_truncate () =
  let secret = "sk-proj-abcdefghijklmnopqrstuvwxyz" in
  let input = String.make 300 'x' ^ " " ^ secret in
  let redacted = Observability_redact.redact_text input in
  Alcotest.(check bool) "not preview-truncated" false
    (String_util.contains_substring redacted "...(truncated)");
  Alcotest.(check bool) "secret removed" false
    (String_util.contains_substring redacted secret)

let test_redact_json_strings_redacts_sensitive_keys () =
  let json =
    `Assoc
      [ ("content", `String "hello");
        ("api_key", `String "short-but-sensitive");
        ("nested", `Assoc [ ("token", `String "nested-token") ]) ]
  in
  let redacted = Observability_redact.redact_json_strings json in
  let raw = Yojson.Safe.to_string redacted in
  Alcotest.(check bool) "api_key hidden" false
    (String_util.contains_substring raw "short-but-sensitive");
  Alcotest.(check bool) "nested token hidden" false
    (String_util.contains_substring raw "nested-token")

let test_redact_json_strings_redacts_secrets_in_values () =
  let json =
    `Assoc
      [ ("message", `String "Retry with Authorization: Bearer opaque_xxxxxxxx");
        ("url", `String "https://user:secret@api.example.com/v1")
      ]
  in
  let redacted = Observability_redact.redact_json_strings json in
  let raw = Yojson.Safe.to_string redacted in
  Alcotest.(check bool) "bearer token hidden" false
    (String_util.contains_substring raw "opaque_xxxxxxxx");
  Alcotest.(check bool) "URL credential hidden" false
    (String_util.contains_substring raw "user:secret")

(* AWS-style tool I/O uses key spellings the original 14-entry exact list
   never enumerated. They redact by name now, whatever the value's shape. *)
let test_redact_json_strings_redacts_key_synonyms () =
  let json =
    `Assoc
      [ ("access_key", `String "contoso-deploy-key-0042")
      ; ("secret_key", `String "wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY")
      ; ("auth_token", `String "session-secret-value")
      ; ("X-Api-Key", `String "provider-key-value")
      ]
  in
  let redacted = Observability_redact.redact_json_strings json in
  let raw = Yojson.Safe.to_string redacted in
  List.iter
    (fun secret ->
      Alcotest.(check bool) ("hidden: " ^ secret) false
        (String_util.contains_substring raw secret))
    [ "contoso-deploy-key-0042"
    ; "wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY"
    ; "session-secret-value"
    ; "provider-key-value"
    ]

let test_credential_reference_values_still_mask_secrets () =
  let input =
    `Assoc
      [ "credential_kind", `String "file"
      ; "credential_file", `String "sk-synthetic-credential"
      ]
  in
  let expected = {|{"credential_kind":"file","credential_file":"[REDACTED]"}|} in
  List.iter
    (fun (name, actual) ->
      Alcotest.(check (option string)) name (Some expected)
        (Option.map Yojson.Safe.to_string actual))
    [ "shared log redactor", Some (Observability_redact.redact_json_strings input)
    ; "tool input", Observability_redact.redacted_tool_input_json ~tool_name:"probe" input
    ; "tool output", Observability_redact.redacted_tool_output_json
        ~tool_name:"probe" (Yojson.Safe.to_string input)
    ]

(* The rewrite of string values is the one thing the two JSON entry points do
   not share. It runs on string values outside a sensitive key, never on
   keys. *)
let test_redact_json_with_rewrites_only_unmasked_string_values () =
  let seen = ref [] in
  let on_string value =
    seen := value :: !seen;
    "<" ^ value ^ ">"
  in
  let json =
    `Assoc
      [ ("note", `String "plain")
      ; ("password", `String "hunter2")
      ; ("items", `List [ `String "listed"; `Int 3 ])
      ]
  in
  let redacted = Secret_patterns.redact_json_with ~on_string json in
  Alcotest.(check string)
    "string values rewritten outside a sensitive key"
    {|{"note":"<plain>","password":"[REDACTED]","items":["<listed>",3]}|}
    (Yojson.Safe.to_string redacted);
  Alcotest.(check (list string))
    "rewrite saw only those values"
    [ "listed"; "plain" ]
    (List.sort String.compare !seen)

let redacted_json_paths input =
  [ "shared log redactor", Some (Observability_redact.redact_json_strings input)
  ; "structural redactor", Some (Observability_redact.redact_json_value input)
  ; "tool input", Observability_redact.redacted_tool_input_json ~tool_name:"probe" input
  ; "tool output", Observability_redact.redacted_tool_output_json
      ~tool_name:"probe" (Yojson.Safe.to_string input)
  ]

let test_ordinary_map_keys_mask_credential_patterns () =
  let input = `Assoc [ "remotes", `Assoc
    [ "https://user:pass@host", `Bool true
    ; "https://other:secret@host", `Bool false
    ; "visible", `Int 7
    ] ] in
  let expected =
    {|{"remotes":{"https[REDACTED]host":true,"https[REDACTED]host":false,"visible":7}}|} in
  List.iter (fun (path, actual) ->
    Alcotest.(check (option string)) (path ^ ": keys masked, members retained")
      (Some expected) (Option.map Yojson.Safe.to_string actual))
    (redacted_json_paths input)

(* Only a key on the list masks its value. A key that merely contains one of
   those words is a usage count, a setting, a cursor or a status: its value
   and the members under it are read as they were written, by every JSON
   entry point. *)
let test_json_masks_listed_keys_only () =
  let input =
    `Assoc
      [ "token_usage", `Assoc [ "input", `Int 10; "model", `String "m-1" ]
      ; "tokenizer", `String "cl100k"
      ; "max_tokens", `Int 1000
      ; "api_key_env", `String "TYPESAFEAI_API_KEY"
      ; "token_type", `String "Bearer"
      ; "next_page_token", `String "page-2"
      ; "token", `String "opaque-credential"
      ; "api-key", `String "abc123"
      ]
  in
  let expected =
    {|{"token_usage":{"input":10,"model":"m-1"},"tokenizer":"cl100k","max_tokens":1000,"api_key_env":"TYPESAFEAI_API_KEY","token_type":"Bearer","next_page_token":"page-2","token":"[REDACTED]","api-key":"[REDACTED]"}|}
  in
  List.iter (fun (path, actual) ->
    Alcotest.(check (option string)) path (Some expected)
      (Option.map Yojson.Safe.to_string actual)) (redacted_json_paths input)

(* The Auth log sink runs the same JSON pass on its details: a correlation
   payload is kept, and a value under a listed key is masked. *)
let test_log_sink_masks_listed_keys_only () =
  let input =
    `Assoc
      [ "token_hash_prefix", `String "9c723fa1"
      ; "left_agent", `String "collision-left"
      ; "right_agent", `String "collision-right"
      ; "field_diffs", `List []
      ; "token", `String "opaque-credential"
      ]
  in
  let expected =
    {|{"token_hash_prefix":"9c723fa1","left_agent":"collision-left","right_agent":"collision-right","field_diffs":[],"token":"[REDACTED]"}|}
  in
  let cursor = match Log.Ring.recent ~limit:1 () with
    | entry :: _ -> entry.Log.Ring.seq
    | [] -> -1
  in
  Log.Auth.emit Log.Warn ~details:input "redaction log sink fixture";
  match Log.Ring.recent ~since_seq:cursor ~module_filter:"Auth" () with
  | [ entry ] ->
    Alcotest.(check string) "Auth log sink masks the listed key and keeps the rest"
      expected (Yojson.Safe.to_string entry.Log.Ring.details)
  | entries -> Alcotest.failf "expected one Auth log, got %d" (List.length entries)

let test_tool_name_does_not_hide_input () =
  let result = Observability_redact.redact_tool_input
    ~tool_name:"tool_auth_create" (`Assoc [ "token", `String "secret data" ]) in
  Alcotest.(check bool) "tool input remains observable" true (Option.is_some result);
  Alcotest.(check bool)
    "secret value is redacted"
    false
    (Option.fold
       ~none:false
       ~some:(fun value -> String_util.contains_substring value "secret data")
       result)

let test_tool_name_does_not_hide_output () =
  let result = Observability_redact.redact_tool_output
    ~tool_name:"keeper_encryption_key" "Authorization: Bearer opaque-secret" in
  Alcotest.(check bool) "tool output remains observable" true (Option.is_some result);
  Alcotest.(check bool)
    "bearer value is redacted"
    false
    (Option.fold
       ~none:false
       ~some:(fun value -> String_util.contains_substring value "opaque-secret")
       result)

let test_normal_tool_input_returns_some () =
  let result = Observability_redact.redact_tool_input
    ~tool_name:"masc_board_post" (`Assoc [("content", `String "hello")]) in
  Alcotest.(check bool) "normal tool returns Some" true
    (Option.is_some result)

let test_normal_tool_output_returns_some () =
  let result = Observability_redact.redact_tool_output
    ~tool_name:"masc_status" "workspace is active" in
  Alcotest.(check bool) "normal tool returns Some" true
    (Option.is_some result)

(* Regression: the former generic 20+ alnum pattern used to eat the 64-hex
   sha256 in a blob marker and produce "[masc:blob [REDACTED] bytes=... preview=..."
   which [Tool_output.decode_from_agent_core] cannot parse back. That pattern is now
   removed; decoding still scopes redaction to the preview body so the marker
   structure is preserved either way. *)
let test_blob_marker_preserves_structure () =
  let sha = digest_of_digit 'a' in
  let marker =
    Tool_output.encode_for_agent_core
      (Tool_output.Stored
         (artifact_ref_exn ~sha256:sha ~bytes:10523 ~preview:"hello"
            ~mime:"text/plain"))
  in
  let redacted = Observability_redact.redact_preview marker in
  match Tool_output.decode_from_agent_core redacted with
  | Tool_output.Decoded { sha256; bytes; mime; _ } ->
      Alcotest.check digest "sha256 preserved" sha sha256;
      Alcotest.(check int) "bytes preserved" 10523 bytes;
      Alcotest.(check string) "mime preserved" "text/plain" mime
  | Tool_output.Not_marker ->
      Alcotest.fail "marker structure destroyed by redaction"
  | Tool_output.Invalid_marker { detail } ->
      Alcotest.failf "marker structure destroyed by redaction: %s" detail

let test_blob_marker_redacts_preview_body () =
  let sha = digest_of_digit 'b' in
  let preview = {|{"api_key": "sk-proj-abc123xyz456def789ghi012jkl345"}|} in
  let marker =
    Tool_output.encode_for_agent_core
      (Tool_output.Stored
         (artifact_ref_exn ~sha256:sha ~bytes:999 ~preview
            ~mime:"application/json"))
  in
  let redacted = Observability_redact.redact_preview marker in
  Alcotest.(check bool) "raw key scrubbed from preview" true
    (not (String_util.contains_substring redacted "abc123xyz456"));
  Alcotest.(check bool) "sha256 still present as structural field" true
    (String_util.contains_substring redacted ("sha256=" ^ Agent_core_sha256.to_hex sha))

let test_structural_and_tool_paths_preserve_secret_bearing_markers () =
  let sha = digest_of_digit 'd' in
  let marker preview = Tool_output.encode_for_agent_core
    (Tool_output.Stored (artifact_ref_exn ~sha256:sha ~bytes:500
       ~preview ~mime:"text/plain")) in
  let decode label expected = function
    | Some (`String text) ->
      (match Tool_output.decode_from_agent_core text with
       | Tool_output.Decoded { sha256; bytes; mime; preview } ->
         Alcotest.check digest (label ^ ": sha") sha sha256;
         Alcotest.(check int) (label ^ ": bytes") 500 bytes;
         Alcotest.(check string) (label ^ ": mime") "text/plain" mime;
         Alcotest.(check string) (label ^ ": preview") expected preview
       | Tool_output.Not_marker | Tool_output.Invalid_marker _ ->
         Alcotest.fail (label ^ ": marker was corrupted"))
    | _ -> Alcotest.fail (label ^ ": expected a string leaf")
  in
  let input = `String (marker "sk-abc") in
  List.iter (fun (label, actual) -> decode label "[REDACTED]" actual)
    [ "structural", Some (Observability_redact.redact_json_value input)
    ; "tool input", Observability_redact.redacted_tool_input_json ~tool_name:"probe" input
    ; "tool output", Observability_redact.redacted_tool_output_json ~tool_name:"probe"
        (Yojson.Safe.to_string input)
    ];
  let long_preview = String.make 500 'x' ^ " sk-abc" in
  decode "structural does not truncate" (String.make 500 'x' ^ " [REDACTED]")
    (Some (Observability_redact.redact_json_value (`String (marker long_preview))))

(* Regression: a marker embedded inside a JSON string field used to be
   corrupted by callers that did [Yojson.Safe.to_string |> String.sub]
   because the top-level value looks like [{...}] not [\[masc:blob ...\]],
   so [redact_preview] took the else-branch where the former 24+ alnum scrubber
   ate sha256. [preview_json_strings] walks leaves instead. (That scrubber is
   gone now, but leaf-walking remains the correct structural traversal.) *)
let test_preview_json_strings_preserves_embedded_marker () =
  let sha = digest_of_digit 'c' in
  let marker =
    Tool_output.encode_for_agent_core
      (Tool_output.Stored
         (artifact_ref_exn ~sha256:sha ~bytes:500 ~preview:"hi"
            ~mime:"text/plain"))
  in
  let json = `Assoc [("content", `String marker); ("meta", `Int 1)] in
  let out = Observability_redact.preview_json_strings json in
  match out with
  | `Assoc fields ->
      (match List.assoc_opt "content" fields with
       | Some (`String s) ->
           (match Tool_output.decode_from_agent_core s with
            | Tool_output.Decoded { sha256; bytes; mime; _ } ->
                Alcotest.check digest "sha256 preserved in leaf" sha sha256;
                Alcotest.(check int) "bytes preserved in leaf" 500 bytes;
                Alcotest.(check string) "mime preserved in leaf" "text/plain" mime
            | Tool_output.Not_marker ->
                Alcotest.fail "marker in JSON leaf was corrupted"
            | Tool_output.Invalid_marker { detail } ->
                Alcotest.failf "marker in JSON leaf was corrupted: %s" detail)
       | _ -> Alcotest.fail "content field missing or not a string")
  | _ -> Alcotest.fail "expected Assoc root"

(* Regression: prefix-based secret regexes used to match substrings of ordinary
   identifiers. Without a word-boundary anchor, the sk- pattern matched the
   substring "sk-1234" inside the task id "task-1234" and redacted it to
   "ta[REDACTED]", corrupting error-preview diagnostics (and any observability
   field carrying a task-XXXX reference). *)
let test_no_false_positive_on_task_ids () =
  let inputs =
    [ "task-1234"; "desk-1234"; "mask-abc"; "disk-99"
    ; "flask-test"; "risk-5"; "bask-5"; "xsk-5" ]
  in
  List.iter
    (fun input ->
      let r = Observability_redact.redact_text input in
      Alcotest.(check string)
        (input ^ " not corrupted by sk- false positive") input r)
    inputs

let test_no_false_positive_on_keeper_identities () =
  let inputs =
    [ "task-claim-bot"; "heartbeat-keeper"; "diagnostic-judge"
      (* 20+ char identities: these were redacted to [REDACTED] by the former
         generic "20+ alphanumeric run" matcher (keeper-kappa_keeper-agent=23,
         keeper-nu-agent=21 chars) and are preserved now that the length
         heuristic is removed. This is the regression the generic-matcher
         removal targets. *)
    ; "keeper-kappa_keeper-agent"; "keeper-nu-agent"
    ; "task-claim-bot-9a8b7c6d"; "heartbeat-keeper-2f4a1b" ]
  in
  List.iter
    (fun input ->
      let r = Observability_redact.redact_text input in
      Alcotest.(check string)
        (input ^ " keeper identity preserved") input r)
    inputs

(* Regression: the sk- body used to stop at the first '-', so modern keys with a
   "-proj-" segment leaked the tail. The body now allows '-' so the whole key
   matches in one shot via the prefix matcher alone — the generic 20+ fallback
   this case once leaned on has been removed, so the prefix match must be
   complete on its own. Token literal is split so it is not mistaken for a real
   credential by tooling; it is a synthetic test value, not a live secret. *)
let test_sk_modern_key_fully_redacted () =
  let input = "sk-" ^ "proj-" ^ "0123456789abcdefghijklmnopqrstuv" in
  let r = Observability_redact.redact_text input in
  Alcotest.(check bool) "no partial sk- tail leak" true
    (not (String_util.contains_substring r "0123456789abcdef"))

(* GitHub token prefixes per the official token-format table
   (docs.github.com "About authentication to GitHub"): ghp_ classic PAT,
   github_pat_ fine-grained PAT, gho_/ghu_/ghs_/ghr_ app-family tokens.
   Token literals are concatenated so tooling does not mistake them for live
   credentials; they are synthetic test values. *)
let test_github_classic_tokens_redacted () =
  List.iter
    (fun prefix ->
      let token = prefix ^ "16C7e42F292c6912E7710c838347Ae178B4a" in
      let r = Observability_redact.redact_text ("pushed with " ^ token) in
      Alcotest.(check bool) (prefix ^ " token body masked") true
        (not (String_util.contains_substring r "16C7e42F292c6912"));
      Alcotest.(check bool) (prefix ^ " marker present") true
        (String_util.contains_substring r "[REDACTED]"))
    [ "ghp_"; "gho_"; "ghu_"; "ghs_"; "ghr_" ]

let test_github_fine_grained_token_redacted () =
  let token =
    "github_pat_" ^ "11ABCDEFG0abcdefghijkl_"
    ^ "mnopqrstuvwxyz0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456"
  in
  let r = Observability_redact.redact_text ("auth: " ^ token) in
  Alcotest.(check bool) "fine-grained body masked" true
    (not (String_util.contains_substring r "11ABCDEFG0abcdefghijkl"))

(* Stateless installation tokens (ghs_APPID_JWT, staged rollout from
   2026-04-27) embed a JWT: the body must swallow the '.' separators or the
   payload and signature segments survive the mask. *)
let test_github_stateless_installation_token_redacted () =
  let token =
    "ghs_" ^ "1234567_" ^ "eyJhbGciOiJSUzI1NiJ9" ^ "."
    ^ "eyJpc3MiOiJnaXRodWIifQ" ^ "." ^ "c2lnbmF0dXJlLWJ5dGVz"
  in
  let r = Observability_redact.redact_text ("install token " ^ token) in
  Alcotest.(check bool) "jwt payload masked" true
    (not (String_util.contains_substring r "eyJpc3MiOiJnaXRodWIifQ"));
  Alcotest.(check bool) "jwt signature masked" true
    (not (String_util.contains_substring r "c2lnbmF0dXJlLWJ5dGVz"))

let test_github_prefix_no_false_positive () =
  (* Word-internal runs must not match ([Re.bow] anchor), mirroring the
     sk-/task-id contract above. *)
  let inputs = [ "github_pathway_notes"; "highslide_ghs"; "morphology" ] in
  List.iter
    (fun input ->
      let r = Observability_redact.redact_text input in
      Alcotest.(check string) (input ^ " preserved") input r)
    inputs

(* A JSON tool output larger than the byte budget must stay parseable: the
   stored value is shrunk at member boundaries and marked, instead of being cut
   mid-structure so the TUI renders raw bytes (issue #37804). *)
let test_truncate_json_document_keeps_json_parseable () =
  let big =
    `Assoc
      [ ( "items",
          `List
            (List.init 200 (fun i -> `String (Printf.sprintf "member-%d" i))) )
      ; ("tail", `String (String.make 5000 'x'))
      ]
    |> Yojson.Safe.to_string
  in
  let out = Observability_redact.truncate_json_document ~max_len:4000 big in
  Alcotest.(check bool) "within budget" true (String.length out <= 4000);
  (match Yojson.Safe.from_string out with
   | _ -> ()
   | exception Yojson.Json_error e ->
     Alcotest.fail ("stored value is not JSON: " ^ e));
  Alcotest.(check bool) "marks the cut" true
    (String_util.contains_substring out "_truncated")

(* An object whose long member came first kept that shrunk member and dropped
   every member after it, so a tool call log lost the [exit_code], [ok],
   [is_error] and [error] that followed its [output] (#59449 regression). The
   members after a shrunk one keep the bytes they need. *)
let object_members_of_json_string out =
  match Yojson.Safe.from_string out with
  | `Assoc fields -> fields
  | other ->
    Alcotest.fail ("expected an object, got " ^ Yojson.Safe.to_string other)
  | exception Yojson.Json_error e ->
    Alcotest.fail ("stored value is not JSON: " ^ e)

let test_truncate_json_document_keeps_members_after_a_shrunk_one () =
  let doc =
    `Assoc
      [ ("output", `String (String.make 6000 'x'))
      ; ("exit_code", `Int 0)
      ; ("ok", `Bool true)
      ; ("is_error", `Bool false)
      ; ("error", `Null)
      ]
    |> Yojson.Safe.to_string
  in
  let out = Observability_redact.truncate_json_document ~max_len:4000 doc in
  Alcotest.(check bool)
    (Printf.sprintf "within budget (%d bytes)" (String.length out))
    true (String.length out <= 4000);
  let fields = object_members_of_json_string out in
  Alcotest.(check (list string)) "member order is kept"
    [ "output"; "exit_code"; "ok"; "is_error"; "error"; "_truncated" ]
    (List.map fst fields);
  (match List.assoc_opt "output" fields with
   | Some (`String cut) ->
     Alcotest.(check bool)
       (Printf.sprintf "the long output is cut (%d bytes)" (String.length cut))
       true (String.length cut < 6000)
   | _ -> Alcotest.fail "output is missing or not a string");
  Alcotest.(check (option int)) "keeps exit_code" (Some 0)
    (match List.assoc_opt "exit_code" fields with
     | Some (`Int n) -> Some n
     | _ -> None);
  Alcotest.(check (option bool)) "keeps ok" (Some true)
    (match List.assoc_opt "ok" fields with
     | Some (`Bool b) -> Some b
     | _ -> None);
  Alcotest.(check (option bool)) "keeps is_error" (Some false)
    (match List.assoc_opt "is_error" fields with
     | Some (`Bool b) -> Some b
     | _ -> None);
  Alcotest.(check bool) "keeps a null error" true
    (match List.assoc_opt "error" fields with Some `Null -> true | _ -> false)

(* A small object after a long member stays whole, and so does an empty
   string after it. *)
let test_truncate_json_document_keeps_a_trailing_object_after_a_shrunk_one () =
  let doc =
    `Assoc
      [ ("stdout", `String (String.make 500 'y'))
      ; ("result", `Assoc [ ("status", `String "ok"); ("count", `Int 3) ])
      ; ("stderr", `String "")
      ]
    |> Yojson.Safe.to_string
  in
  let out = Observability_redact.truncate_json_document ~max_len:300 doc in
  Alcotest.(check bool)
    (Printf.sprintf "within budget (%d bytes)" (String.length out))
    true (String.length out <= 300);
  let fields = object_members_of_json_string out in
  Alcotest.(check (list string)) "member order is kept"
    [ "stdout"; "result"; "stderr"; "_truncated" ]
    (List.map fst fields);
  (match List.assoc_opt "stdout" fields with
   | Some (`String cut) ->
     Alcotest.(check bool)
       (Printf.sprintf "the long stdout is cut (%d bytes)" (String.length cut))
       true (String.length cut < 500)
   | _ -> Alcotest.fail "stdout is missing or not a string");
  Alcotest.(check string) "keeps the trailing object whole"
    "{\"status\":\"ok\",\"count\":3}"
    (match List.assoc_opt "result" fields with
     | Some v -> Yojson.Safe.to_string v
     | None -> "(missing)");
  Alcotest.(check string) "keeps the empty stderr" "\"\""
    (match List.assoc_opt "stderr" fields with
     | Some v -> Yojson.Safe.to_string v
     | None -> "(missing)")

(* Several long members share the budget: each shrunk one leaves the rest at
   most half of what is left, so all of them stay and the document fits. *)
let test_truncate_json_document_shares_the_budget_among_long_members () =
  let doc =
    `Assoc
      (List.init 5 (fun i ->
           (Printf.sprintf "m%d" i, `String (String.make 1000 'z'))))
    |> Yojson.Safe.to_string
  in
  let out = Observability_redact.truncate_json_document ~max_len:1000 doc in
  Alcotest.(check bool)
    (Printf.sprintf "within budget (%d bytes)" (String.length out))
    true (String.length out <= 1000);
  let fields = object_members_of_json_string out in
  Alcotest.(check (list string)) "every member stays"
    [ "m0"; "m1"; "m2"; "m3"; "m4"; "_truncated" ]
    (List.map fst fields);
  List.iter
    (fun (key, value) ->
      if String.equal key "_truncated" then
        Alcotest.(check bool) "the marker closes the object" true
          (value = `Bool true)
      else
        match value with
        | `String cut ->
          Alcotest.(check bool)
            (Printf.sprintf "%s is cut (%d bytes)" key (String.length cut))
            true (String.length cut < 1000)
        | _ -> Alcotest.fail (key ^ " is not a string"))
    fields

(* A non-JSON output keeps the historical byte preview so nothing that used to
   be readable changes shape. *)
(* A shrunk member whose value is an object or an array marks the cut inside
   that value, and the objects around it take no second marker, even when a
   member follows it. *)
let test_truncate_json_document_marks_only_the_cut_node () =
  let doc =
    `Assoc
      [ ( "result",
          `Assoc [ ( "items", `List [ `String (String.make 500 'q') ] ) ] )
      ; ("exit_code", `Int 0)
      ]
    |> Yojson.Safe.to_string
  in
  let out = Observability_redact.truncate_json_document ~max_len:300 doc in
  Alcotest.(check bool)
    (Printf.sprintf "within budget (%d bytes)" (String.length out))
    true (String.length out <= 300);
  let fields = object_members_of_json_string out in
  Alcotest.(check (list string)) "root keeps both members and no marker"
    [ "result"; "exit_code" ]
    (List.map fst fields);
  (match List.assoc_opt "result" fields with
   | Some (`Assoc result_fields) ->
     Alcotest.(check (list string)) "result carries no second marker" [ "items" ]
       (List.map fst result_fields);
     (match List.assoc_opt "items" result_fields with
      | Some (`List items) ->
        (match items with
         | [ `String cut; marker ] ->
           Alcotest.(check bool)
             (Printf.sprintf "the item is cut (%d bytes)" (String.length cut))
             true (String.length cut < 500);
           Alcotest.(check string) "the list ends with the marker element"
             {|{"_truncated":true}|}
             (Yojson.Safe.to_string marker)
         | _ -> Alcotest.fail "the list does not keep its item and the marker")
      | _ -> Alcotest.fail "result.items missing or not a list")
   | _ -> Alcotest.fail "result missing or not an object");
  Alcotest.(check (option int)) "keeps exit_code" (Some 0)
    (match List.assoc_opt "exit_code" fields with
     | Some (`Int n) -> Some n
     | _ -> None)
;;

let test_truncate_json_document_passes_non_json_through () =
  let raw = String.make 5000 'x' in
  let out = Observability_redact.truncate_json_document ~max_len:4000 raw in
  Alcotest.(check bool) "non-JSON falls back to the byte preview" true
    (String_util.contains_substring out "(truncated)")

(* A document that is itself a string spends two characters per escaped byte
   when serialized, so the budget spent on the raw bytes is not the budget the
   stored value costs. The shrink is measured on the serialized form and
   repeated, so the result still fits. *)
let test_truncate_json_document_string_leaf_fits () =
  let doc = Yojson.Safe.to_string (`String (String.make 5000 '\n')) in
  let out = Observability_redact.truncate_json_document ~max_len:200 doc in
  Alcotest.(check bool)
    (Printf.sprintf "a string document fits the budget (%d bytes)" (String.length out))
    true (String.length out <= 200);
  (match Yojson.Safe.from_string out with
   | `String _ -> ()
   | _ -> Alcotest.fail "stored value is not a JSON string"
   | exception Yojson.Json_error e ->
     Alcotest.fail ("stored value is not JSON: " ^ e))

(* An array is shrunk at element boundaries and ends with a [_truncated]
   element, the same marker a cut object carries; the serialized result fits
   the budget. *)
let test_truncate_json_document_list_fits () =
  let doc =
    `List (List.init 200 (fun i -> `String (Printf.sprintf "element-%d" i)))
    |> Yojson.Safe.to_string
  in
  let out = Observability_redact.truncate_json_document ~max_len:200 doc in
  Alcotest.(check bool)
    (Printf.sprintf "an array fits the budget (%d bytes)" (String.length out))
    true (String.length out <= 200);
  (match Yojson.Safe.from_string out with
   | `List items ->
     Alcotest.(check string) "the cut array ends with the marker element"
       {|{"_truncated":true}|}
       (Yojson.Safe.to_string (List.nth items (List.length items - 1)))
   | _ -> Alcotest.fail "stored value is not a JSON array"
   | exception Yojson.Json_error e ->
     Alcotest.fail ("stored value is not JSON: " ^ e))

(* Regression: wrapped payloads like [{"data": {"issues": [...]}}] used to lose
   half their byte budget at every nesting level ([budget / 2]), leaving 70%+ of
   a 4000-byte preview budget unused and truncating an early 498-byte item more
   severely than a shorter second item. Passing remaining bytes keeps complete
   leading items intact and marks only the cut array. *)
let test_truncate_json_document_wrapped_list_uses_remaining_budget () =
  let make_issue i summary =
    `Assoc
      [ ("id", `String (Printf.sprintf "%d" (147000 + i)))
      ; ("key", `String (Printf.sprintf "PK-%d" (43669 + i)))
      ; ( "fields",
          `Assoc
            [ ("summary", `String summary)
            ; ( "status",
                `Assoc
                  [ ("name", `String "In Progress")
                  ; ("statusCategory", `Assoc [ ("name", `String "In Progress") ])
                  ] )
            ; ("assignee", `Assoc [ ("displayName", `String "Operator") ])
            ; ("priority", `Assoc [ ("name", `String "Medium") ])
            ; ("issuetype", `Assoc [ ("name", `String "Task") ])
            ; ("created", `String "2026-12-14T14:11+0900")
            ; ("updated", `String "2026-12-14T16:02+0900")
            ; ("labels", `List [ `String "rum"; `String "monitor" ])
            ; ( "project",
                `Assoc [ ("key", `String "PK"); ("name", `String "Main Project") ] )
            ] )
      ]
  in
  let first_summary =
    "[iOS][DD-Monitor] \xed\x82\xa4\xeb\x85\xb8\xeb\xa7\x81\xed\x81\xac \xeb\xa1\x9c\xea\xb7\xb8\xec\x95\x84\xec\x9b\x83 \xec\xa0\x95\xec\x83\x81 \xec\xb2\x98\xeb\xa6\xac \xeb\xa1\x9c\xea\xb7\xb8\xea\xb0\x80 error \xeb\xa0\x88\xeb\xb2\xa8\xeb\xa1\x9c \xec\xa0\x84\xec\x86\xa1\xeb\x90\x98\xec\x96\xb4 \xeb\xa1\x9c\xea\xb7\xb8 \xeb\xb3\xb4\xea\xb0\x95"
  in
  let issues =
    make_issue 0 first_summary
    :: List.init 19 (fun i ->
         make_issue (i + 1) (Printf.sprintf "Issue summary number %d" (i + 1)))
  in
  let doc =
    `Assoc
      [ ( "data",
          `Assoc
            [ ("nextPageToken", `String (String.make 180 'A'))
            ; ("isLast", `Bool false)
            ; ("appliedContentFormat", `String "mixed")
            ; ("issues", `List issues)
            ] )
      ]
    |> Yojson.Safe.to_string
  in
  let out = Observability_redact.truncate_json_document ~max_len:4000 doc in
  Alcotest.(check bool) "within 4000-byte budget" true (String.length out <= 4000);
  Alcotest.(check bool)
    (Printf.sprintf "uses most of the 4000-byte budget (got %d)" (String.length out))
    true (String.length out >= 3000);
  Alcotest.(check bool) "valid utf8" true (is_valid_utf8 out);
  match Yojson.Safe.from_string out with
  | `Assoc root_fields ->
    Alcotest.(check bool) "root has no redundant _truncated marker" false
      (List.mem_assoc "_truncated" root_fields);
    (match List.assoc_opt "data" root_fields with
     | Some (`Assoc data_fields) ->
       Alcotest.(check bool) "data has no redundant _truncated marker" false
         (List.mem_assoc "_truncated" data_fields);
       (match List.assoc_opt "issues" data_fields with
        | Some (`List kept_issues) ->
          let n = List.length kept_issues in
          Alcotest.(check bool)
            (Printf.sprintf "keeps many complete issues plus marker (got %d)" n)
            true (n >= 7);
          Alcotest.(check string) "ends with marker element"
            {|{"_truncated":true}|}
            (Yojson.Safe.to_string (List.nth kept_issues (n - 1)));
          (match List.hd kept_issues with
           | `Assoc item0 ->
             Alcotest.(check bool) "first issue is not truncated" false
               (List.mem_assoc "_truncated" item0);
             (match List.assoc_opt "fields" item0 with
              | Some (`Assoc f0) ->
                Alcotest.(check bool) "first issue keeps trailing project field"
                  true (List.mem_assoc "project" f0)
              | _ -> Alcotest.fail "first issue missing fields object")
           | _ -> Alcotest.fail "first issue is not an object")
        | _ -> Alcotest.fail "data.issues missing or not a list")
     | _ -> Alcotest.fail "root.data missing or not an object")
  | _ -> Alcotest.fail "truncated output is not a JSON object"
  | exception Yojson.Json_error e ->
    Alcotest.fail ("truncated output is not valid JSON: " ^ e)

(* When a single element in a list exceeds the whole budget, shrink that first
   element instead of dropping everything down to a bare marker. *)
let test_truncate_json_document_single_oversized_list_item () =
  let doc =
    `List
      [ `Assoc
          [ ("id", `String "item-1")
          ; ("body", `String (String.make 500 'z'))
          ]
      ]
    |> Yojson.Safe.to_string
  in
  let out = Observability_redact.truncate_json_document ~max_len:200 doc in
  Alcotest.(check bool) "fits budget" true (String.length out <= 200);
  match Yojson.Safe.from_string out with
  | `List [ `Assoc item; marker ] ->
    Alcotest.(check (option string)) "keeps id of oversized item" (Some "item-1")
      (match List.assoc_opt "id" item with Some (`String s) -> Some s | _ -> None);
    Alcotest.(check string) "ends with marker" {|{"_truncated":true}|}
      (Yojson.Safe.to_string marker)
  | _ -> Alcotest.failf "unexpected single-item list shape: %s" out

(* Keys are text too: a credential in a key is redacted, and two keys that
   redact to the same text both stay, in order. *)
let test_redact_json_strings_redacts_keys () =
  let json =
    `Assoc [ ("https://a:one@x", `Int 1); ("https://b:two@x", `Int 2) ]
  in
  let out = Yojson.Safe.to_string (Observability_redact.redact_json_strings json) in
  Alcotest.(check string) "both members kept, keys redacted"
    {|{"https[REDACTED]x":1,"https[REDACTED]x":2}|} out

let test_extended_secret_patterns_and_headers () =
  (* AWS ASIA temporary keys redact when 20 uppercase alnum chars, while
     ordinary words/timezones stay untouched. *)
  let asia_key = "ASIA" ^ "IOSFODNN7EXAMPLE" in
  Alcotest.(check string) "ASIA temp key redacted" "[REDACTED]"
    (Observability_redact.redact_text asia_key);
  Alcotest.(check string) "ASIA/SEOUL timezone preserved" "ASIA/SEOUL"
    (Observability_redact.redact_text "ASIA/SEOUL");
  Alcotest.(check string) "ASIAN word preserved" "ASIAN"
    (Observability_redact.redact_text "ASIAN");
  (* Stripe and Slack token families *)
  List.iter
    (fun (label, tok) ->
      Alcotest.(check string) (label ^ " redacted") "[REDACTED]"
        (Observability_redact.redact_text tok))
    [ "stripe live", "sk_" ^ "live_51AbCdEfGhIjKlMnOp"
    ; "stripe test", "sk_" ^ "test_51AbCdEfGhIjKlMnOp"
    ; "stripe restricted", "rk_" ^ "live_51AbCdEfGhIjKlMnOp"
    ; "slack bot", "xoxb-" ^ "1234567890-abcdef"
    ; "slack user", "xoxp-" ^ "1234567890-abcdef"
    ];
  (* Case-insensitive PEM block *)
  let lower_pem = "-----begin private key-----\nMIIEbody\n-----end private key-----" in
  Alcotest.(check string) "lowercase PEM redacted" "[REDACTED]"
    (Observability_redact.redact_text lower_pem);
  (* Extended sensitive headers *)
  List.iter
    (fun (input, expected) ->
      Alcotest.(check string) ("header masked: " ^ input) expected
        (Observability_redact.redact_text input))
    [ "Proxy-Authorization: Basic dXNlcjpwYXNz", "Proxy-Authorization: [REDACTED]"
    ; "X-Api-Key: secret-val-123", "X-Api-Key: [REDACTED]"
    ; "X-Goog-Api-Key: AIzaSyntheticVal", "X-Goog-Api-Key: [REDACTED]"
    ; "X-Auth-Token: tok-val-456", "X-Auth-Token: [REDACTED]"
    ; "Cookie: session=abc123", "Cookie: [REDACTED]"
    ; "Set-Cookie: session=abc123; HttpOnly", "Set-Cookie: [REDACTED]"
    ];
  (* MASC PAT / Service credential prefixes *)
  Alcotest.(check string) "mpat token redacted" "[REDACTED]"
    (Observability_redact.redact_text ("mpat_pat-1." ^ String.make 64 'a'));
  Alcotest.(check string) "msvc token redacted" "[REDACTED]"
    (Observability_redact.redact_text ("msvc_svc-1." ^ String.make 64 'b'));
  (* redact_preview must redact before truncating so a secret straddling max_len
     cannot lose its closing delimiter/length and leak a raw prefix. *)
  let boundary_secret = "prefix-" ^ "https://user:supersecret@example.com/api" in
  let preview = Observability_redact.redact_preview ~max_len:24 boundary_secret in
  Alcotest.(check bool) "boundary url credential never leaks raw password" false
    (String_util.contains_substring preview "supersecret");
  let boundary_akia = String.make 15 'x' ^ " " ^ "AKIA" ^ "IOSFODNN7EXAMPLE" in
  let preview_akia = Observability_redact.redact_preview ~max_len:24 boundary_akia in
  Alcotest.(check bool) "boundary AKIA never leaks raw prefix" false
    (String_util.contains_substring preview_akia ("AKIA" ^ "IOSF"))

let () =
  Alcotest.run "observability_redact"
    [
      ( "redaction",
        [
          Alcotest.test_case "API key redacted" `Quick test_api_key_redacted;
          Alcotest.test_case "URL credential redacted" `Quick test_url_credential_redacted;
          Alcotest.test_case "a lone secret of each kind is masked" `Quick
            test_a_lone_secret_of_each_kind_is_masked;
          Alcotest.test_case "max length enforced" `Quick test_max_length_enforced;
          Alcotest.test_case "truncate keeps utf8 valid" `Quick
            test_truncate_keeps_utf8_valid;
          Alcotest.test_case "truncate cuts ascii exactly at budget" `Quick
            test_truncate_ascii_cuts_exactly_at_budget;
          Alcotest.test_case "preview_json_strings keeps utf8 valid" `Quick
            test_preview_json_strings_keeps_utf8_valid;
          Alcotest.test_case "short input unchanged" `Quick test_short_input_unchanged;
          Alcotest.test_case "Authorization header value is masked" `Quick
            test_authorization_header_value_is_masked;
          Alcotest.test_case "redact_text does not truncate" `Quick
            test_redact_text_does_not_truncate;
          Alcotest.test_case "redact_json_strings redacts sensitive keys"
            `Quick test_redact_json_strings_redacts_sensitive_keys;
          Alcotest.test_case "redact_json_strings redacts secrets embedded in values"
            `Quick test_redact_json_strings_redacts_secrets_in_values;
          Alcotest.test_case "redact_json_strings redacts key synonyms"
            `Quick test_redact_json_strings_redacts_key_synonyms;
          Alcotest.test_case "credential reference values still mask secrets"
            `Quick test_credential_reference_values_still_mask_secrets;
          Alcotest.test_case "redact_json_with rewrites only unmasked string values"
            `Quick test_redact_json_with_rewrites_only_unmasked_string_values;
          Alcotest.test_case "JSON masks listed keys only"
            `Quick test_json_masks_listed_keys_only;
          Alcotest.test_case "the Auth log sink masks listed keys only"
            `Quick test_log_sink_masks_listed_keys_only;
          Alcotest.test_case "ordinary map keys mask credential patterns"
            `Quick test_ordinary_map_keys_mask_credential_patterns;
          Alcotest.test_case "blob marker preserves structure" `Quick
            test_blob_marker_preserves_structure;
          Alcotest.test_case "blob marker redacts preview body" `Quick
            test_blob_marker_redacts_preview_body;
          Alcotest.test_case "structural and tool paths preserve redacted markers" `Quick
            test_structural_and_tool_paths_preserve_secret_bearing_markers;
          Alcotest.test_case "preview_json_strings preserves embedded marker"
            `Quick test_preview_json_strings_preserves_embedded_marker;
          Alcotest.test_case "no false positive on task ids" `Quick
            test_no_false_positive_on_task_ids;
          Alcotest.test_case "no false positive on keeper identities" `Quick
            test_no_false_positive_on_keeper_identities;
          Alcotest.test_case "modern sk- key fully redacted" `Quick
            test_sk_modern_key_fully_redacted;
          Alcotest.test_case "github classic tokens redacted" `Quick
            test_github_classic_tokens_redacted;
          Alcotest.test_case "github fine-grained token redacted" `Quick
            test_github_fine_grained_token_redacted;
          Alcotest.test_case "github stateless installation token redacted"
            `Quick test_github_stateless_installation_token_redacted;
          Alcotest.test_case "github prefixes no false positive" `Quick
            test_github_prefix_no_false_positive;
          Alcotest.test_case "text without a credential is returned as is" `Quick
            test_text_without_a_credential_is_returned_as_is;
          Alcotest.test_case "truncate_json_document keeps json parseable" `Quick
            test_truncate_json_document_keeps_json_parseable;
          Alcotest.test_case "truncate_json_document passes non-json through" `Quick
            test_truncate_json_document_passes_non_json_through;
          Alcotest.test_case "truncate_json_document string leaf fits the budget" `Quick
            test_truncate_json_document_string_leaf_fits;
          Alcotest.test_case "truncate_json_document list fits the budget" `Quick
            test_truncate_json_document_list_fits;
          Alcotest.test_case "truncate_json_document wrapped list uses remaining budget"
            `Quick test_truncate_json_document_wrapped_list_uses_remaining_budget;
          Alcotest.test_case "truncate_json_document single oversized list item"
            `Quick test_truncate_json_document_single_oversized_list_item;
          Alcotest.test_case
            "truncate_json_document keeps members after a shrunk one" `Quick
            test_truncate_json_document_keeps_members_after_a_shrunk_one;
          Alcotest.test_case
            "truncate_json_document keeps a trailing object after a shrunk one"
            `Quick
            test_truncate_json_document_keeps_a_trailing_object_after_a_shrunk_one;
          Alcotest.test_case
            "truncate_json_document shares the budget among long members" `Quick
            test_truncate_json_document_shares_the_budget_among_long_members;
          Alcotest.test_case "truncate_json_document marks only the cut node" `Quick
            test_truncate_json_document_marks_only_the_cut_node;
          Alcotest.test_case "redact_json_strings redacts keys" `Quick
            test_redact_json_strings_redacts_keys;
          Alcotest.test_case "extended secret patterns and headers" `Quick
            test_extended_secret_patterns_and_headers;
        ] );
      ( "tool_observability",
        [
          Alcotest.test_case "tool name does not hide input" `Quick test_tool_name_does_not_hide_input;
          Alcotest.test_case "tool name does not hide output" `Quick test_tool_name_does_not_hide_output;
          Alcotest.test_case "normal tool input -> Some" `Quick test_normal_tool_input_returns_some;
          Alcotest.test_case "normal tool output -> Some" `Quick test_normal_tool_output_returns_some;
        ] );
    ]
