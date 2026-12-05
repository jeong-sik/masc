open Alcotest

module TL = Keeper_toml_loader
module KTP = Masc.Keeper_types_profile
module Runtime = Server_routes_http_runtime

let request_trust_policy =
  match
    Server_request_authority.make_trust_policy
      ~bind_host:"127.0.0.1"
      ~bind_port:8935 ~https_port:None
      ~explicit_base_url:None
  with
  | Ok policy -> policy
  | Error error ->
    fail (Server_request_authority.trust_policy_error_to_string error)
;;

let health_request () =
  Httpun.Request.create
    ~headers:(Httpun.Headers.of_list [ "host", "localhost:8935" ])
    `GET
    "/health"
;;

let request_authority_exn request =
  match
    Server_request_authority.classify_http1_request
      ~trust_policy:request_trust_policy
      request
  with
  | Server_request_authority.Single authority -> authority
  | ( Server_request_authority.Missing
    | Server_request_authority.Multiple
    | Server_request_authority.Malformed
    | Server_request_authority.Untrusted ) ->
    fail "expected valid authority"
;;

let has_repo_keeper_config root =
  let keepers_dir = Filename.concat root "config/keepers-default" in
  Sys.file_exists keepers_dir && Sys.is_directory keepers_dir

let repo_root () =
  match Sys.getenv_opt "DUNE_SOURCEROOT" with
  | Some root when has_repo_keeper_config root -> root
  | _ ->
    let rec ascend path =
      if has_repo_keeper_config path then path
      else
        let parent = Filename.dirname path in
        if String.equal parent path then Sys.getcwd () else ascend parent
    in
    ascend (Sys.getcwd ())

let with_env_restore keys f =
  let prev = List.map (fun key -> key, Sys.getenv_opt key) keys in
  Fun.protect
    ~finally:(fun () ->
      List.iter
        (fun (key, value) ->
          match value with
          | Some v -> Unix.putenv key v
          | None -> Unix.putenv key "")
        prev)
    f

(* ================================================================ *)
(* TOML parser tests                                                 *)
(* ================================================================ *)

let test_parse_empty () =
  match TL.parse_toml "" with
  | Ok doc -> check int "empty doc" 0 (List.length doc)
  | Error e -> fail e

let test_parse_comments_and_blanks () =
  let input = {|
# This is a comment
   # indented comment

  |} in
  match TL.parse_toml input with
  | Ok doc -> check int "no entries" 0 (List.length doc)
  | Error e -> fail e

let test_parse_string_value () =
  let input = {|key = "hello world"|} in
  match TL.parse_toml input with
  | Ok doc ->
    (match List.assoc_opt "key" doc with
     | Some (TL.Toml_string s) -> check string "string value" "hello world" s
     | _ -> fail "expected Toml_string")
  | Error e -> fail e

let test_parse_string_escapes () =
  let input = {|key = "line1\nline2\ttab"|} in
  match TL.parse_toml input with
  | Ok doc ->
    (match List.assoc_opt "key" doc with
     | Some (TL.Toml_string s) -> check string "escapes" "line1\nline2\ttab" s
     | _ -> fail "expected Toml_string")
  | Error e -> fail e

let test_parse_literal_string () =
  match TL.parse_toml "key = 'keeper\\path'" with
  | Ok doc ->
    (match List.assoc_opt "key" doc with
     | Some (TL.Toml_string s) -> check string "literal string" "keeper\\path" s
     | _ -> fail "expected Toml_string")
  | Error e -> fail e

let test_parse_unicode_and_control_escapes () =
  match TL.parse_toml {|key = "\u0041\b\f"|} with
  | Ok doc ->
    (match List.assoc_opt "key" doc with
     | Some (TL.Toml_string s) -> check string "unicode/control escapes" "A\b\012" s
     | _ -> fail "expected Toml_string")
  | Error e -> fail e

let test_parse_quoted_and_dotted_keys_do_not_collide () =
  let input = "\"a.b\" = \"literal\"\na.b = \"nested\"" in
  match TL.parse_toml input with
  | Ok doc ->
    (match List.assoc_opt {|"a.b"|} doc with
     | Some (TL.Toml_string s) -> check string "literal dotted key" "literal" s
     | _ -> fail "expected quoted literal dotted key");
    (match List.assoc_opt "a.b" doc with
     | Some (TL.Toml_string s) -> check string "nested dotted key" "nested" s
     | _ -> fail "expected nested dotted key")
  | Error e -> fail e

let test_parse_int_value () =
  let input = "count = 42" in
  match TL.parse_toml input with
  | Ok doc ->
    (match List.assoc_opt "count" doc with
     | Some (TL.Toml_int i) -> check int "int value" 42 i
     | _ -> fail "expected Toml_int")
  | Error e -> fail e

let test_parse_negative_int () =
  let input = "offset = -10" in
  match TL.parse_toml input with
  | Ok doc ->
    (match List.assoc_opt "offset" doc with
     | Some (TL.Toml_int i) -> check int "negative int" (-10) i
     | _ -> fail "expected Toml_int")
  | Error e -> fail e

let test_parse_float_value () =
  let input = "ratio = 0.75" in
  match TL.parse_toml input with
  | Ok doc ->
    (match List.assoc_opt "ratio" doc with
     | Some (TL.Toml_float f) ->
       check (float 0.001) "float value" 0.75 f
     | _ -> fail "expected Toml_float")
  | Error e -> fail e

let test_parse_bool_values () =
  let input = "enabled = true\ndisabled = false" in
  match TL.parse_toml input with
  | Ok doc ->
    (match List.assoc_opt "enabled" doc with
     | Some (TL.Toml_bool b) -> check bool "true" true b
     | _ -> fail "expected true");
    (match List.assoc_opt "disabled" doc with
     | Some (TL.Toml_bool b) -> check bool "false" false b
     | _ -> fail "expected false")
  | Error e -> fail e

let test_parse_string_array () =
  let input = {|tags = ["alpha", "beta", "gamma"]|} in
  match TL.parse_toml input with
  | Ok doc ->
    (match List.assoc_opt "tags" doc with
     | Some (TL.Toml_string_array xs) ->
       check int "array length" 3 (List.length xs);
       check string "first" "alpha" (List.nth xs 0);
       check string "second" "beta" (List.nth xs 1);
       check string "third" "gamma" (List.nth xs 2)
     | _ -> fail "expected Toml_string_array")
  | Error e -> fail e

let test_parse_string_array_escaped_quotes () =
  let input = {|tags = ["a\"b", "c\\d"]|} in
  match TL.parse_toml input with
  | Ok doc ->
    (match List.assoc_opt "tags" doc with
     | Some (TL.Toml_string_array xs) ->
       check int "array length" 2 (List.length xs);
       check string "escaped quote" "a\"b" (List.nth xs 0);
       check string "escaped backslash" "c\\d" (List.nth xs 1)
     | _ -> fail "expected Toml_string_array")
  | Error e -> fail e

let test_parse_empty_array () =
  let input = "items = []" in
  match TL.parse_toml input with
  | Ok doc ->
    (match List.assoc_opt "items" doc with
     | Some (TL.Toml_string_array xs) ->
       check int "empty array" 0 (List.length xs)
     | _ -> fail "expected empty Toml_string_array")
  | Error e -> fail e

let test_parse_general_array () =
  match TL.parse_toml {|items = [1, "two", true]|} with
  | Ok doc ->
    (match List.assoc_opt "items" doc with
     | Some
         (TL.Toml_array
           [ TL.Toml_int 1; TL.Toml_string "two"; TL.Toml_bool true ]) -> ()
     | _ -> fail "expected mixed Toml_array")
  | Error e -> fail e

let test_parse_inline_table () =
  (match TL.parse_toml {|point = { x = 1, label = "origin" }|} with
   | Ok doc ->
     check (option int) "point.x" (Some 1)
       (match List.assoc_opt "point.x" doc with
        | Some (TL.Toml_int value) -> Some value
        | _ -> None);
     check (option string) "point.label" (Some "origin")
       (match List.assoc_opt "point.label" doc with
        | Some (TL.Toml_string value) -> Some value
        | _ -> None);
     check bool "unflattened container key absent" true
       (Option.is_none (List.assoc_opt "point" doc))
   | Error e -> fail e);
  match TL.parse_toml {|points = [{ x = 1, label = "origin" }]|} with
  | Ok doc ->
    (match List.assoc_opt "points" doc with
     | Some (TL.Toml_array [ TL.Toml_inline_table fields ]) ->
       check (option int) "array element x" (Some 1)
         (match List.assoc_opt "x" fields with
          | Some (TL.Toml_int value) -> Some value
          | _ -> None);
       check (option string) "array element label" (Some "origin")
         (match List.assoc_opt "label" fields with
          | Some (TL.Toml_string value) -> Some value
          | _ -> None)
     | _ -> fail "expected Toml_array containing Toml_inline_table")
  | Error e -> fail e

let test_parse_datetime_values () =
  let input = "offset = 1979-05-27T07:32:00Z\ndate = 1979-05-27" in
  match TL.parse_toml input with
  | Ok doc ->
    (match List.assoc_opt "offset" doc with
     | Some (TL.Toml_offset_datetime value) ->
       check string "offset datetime" "1979-05-27T07:32:00Z" value
     | _ -> fail "expected Toml_offset_datetime");
    (match List.assoc_opt "date" doc with
     | Some (TL.Toml_local_date value) -> check string "local date" "1979-05-27" value
     | _ -> fail "expected Toml_local_date")
  | Error e -> fail e

let test_parse_table_array () =
  let input = "[[products]]\nname = \"hammer\"\n[[products]]\nname = \"nail\"" in
  match TL.parse_toml input with
  | Ok doc ->
    (match List.assoc_opt "products" doc with
     | Some (TL.Toml_table_array [ TL.Toml_table first; TL.Toml_table second ]) ->
       check bool "first table" true
         (List.mem ("name", TL.Toml_string "hammer") first);
       check bool "second table" true
         (List.mem ("name", TL.Toml_string "nail") second)
     | _ -> fail "expected Toml_table_array")
  | Error e -> fail e

let test_parse_table () =
  let input = {|
[keeper]
goal = "test goal"
count = 5
|} in
  match TL.parse_toml input with
  | Ok doc ->
    (match List.assoc_opt "keeper.goal" doc with
     | Some (TL.Toml_string s) -> check string "table key" "test goal" s
     | _ -> fail "expected keeper.goal");
    (match List.assoc_opt "keeper.count" doc with
     | Some (TL.Toml_int i) -> check int "table int" 5 i
     | _ -> fail "expected keeper.count")
  | Error e -> fail e

let test_parse_inline_comment () =
  let input = {|key = "value" # this is a comment|} in
  match TL.parse_toml input with
  | Ok doc ->
    (match List.assoc_opt "key" doc with
     | Some (TL.Toml_string s) -> check string "value with comment" "value" s
     | _ -> fail "expected Toml_string")
  | Error e -> fail e

let test_parse_multiline_basic_string () =
  let input = "[keeper]\ninstructions = \"\"\"\nline one\nline two\nline three\n\"\"\"" in
  match TL.parse_toml input with
  | Ok doc ->
    (match List.assoc_opt "keeper.instructions" doc with
     | Some (TL.Toml_string s) ->
       check string "multiline content" "line one\nline two\nline three\n" s
     | _ -> fail "expected Toml_string for multiline")
  | Error e -> fail ("multiline parse failed: " ^ e)

let test_parse_multiline_single_line () =
  let input = {|key = """inline multiline"""|} in
  match TL.parse_toml input with
  | Ok doc ->
    (match List.assoc_opt "key" doc with
     | Some (TL.Toml_string s) ->
       check string "inline multiline" "inline multiline" s
     | _ -> fail "expected Toml_string")
  | Error e -> fail ("inline multiline failed: " ^ e)

let test_parse_multiline_empty () =
  let input = "key = \"\"\"\n\"\"\"" in
  match TL.parse_toml input with
  | Ok doc ->
    (match List.assoc_opt "key" doc with
     | Some (TL.Toml_string s) ->
       check string "empty multiline" "" s
     | _ -> fail "expected Toml_string")
  | Error e -> fail ("empty multiline failed: " ^ e)

let test_parse_multiline_unterminated () =
  let input = "key = \"\"\"\nunterminated content" in
  match TL.parse_toml input with
  | Ok _ -> fail "expected parse error for unterminated multiline"
  | Error _ -> ()

let test_parse_multiline_with_escapes () =
  let input = "key = \"\"\"\nfirst\\nsecond\n\"\"\"" in
  match TL.parse_toml input with
  | Ok doc ->
    (match List.assoc_opt "key" doc with
     | Some (TL.Toml_string s) ->
       check string "multiline with escape" "first\nsecond\n" s
     | _ -> fail "expected Toml_string")
  | Error e -> fail ("multiline escape failed: " ^ e)

let test_parse_multiline_with_values_after () =
  let input = "[keeper]\ninstructions = \"\"\"\nsome text\n\"\"\"\ngoal = \"test\"" in
  match TL.parse_toml input with
  | Ok doc ->
    (match List.assoc_opt "keeper.instructions" doc with
     | Some (TL.Toml_string s) ->
       check string "multiline" "some text\n" s
     | _ -> fail "expected instructions");
    (match List.assoc_opt "keeper.goal" doc with
     | Some (TL.Toml_string s) ->
       check string "goal after multiline" "test" s
     | _ -> fail "expected goal after multiline")
  | Error e -> fail ("multiline with values after failed: " ^ e)

let test_parse_multiline_preserves_leading_spaces () =
  let input = "key = \"\"\"  keep-leading-space\nnext line\n\"\"\"" in
  match TL.parse_toml input with
  | Ok doc ->
    (match List.assoc_opt "key" doc with
     | Some (TL.Toml_string s) ->
       check string "multiline preserves spaces" "  keep-leading-space\nnext line\n" s
     | _ -> fail "expected Toml_string")
  | Error e -> fail ("multiline whitespace preservation failed: " ^ e)

let test_parse_multiline_allows_escaped_triple_quotes () =
  let input = "key = \"\"\"\ncontains \\\"\\\"\\\" quotes\n\"\"\"" in
  match TL.parse_toml input with
  | Ok doc ->
    (match List.assoc_opt "key" doc with
     | Some (TL.Toml_string s) ->
       check string "escaped triple quotes" "contains \"\"\" quotes\n" s
     | _ -> fail "expected Toml_string")
  | Error e -> fail ("escaped triple quotes failed: " ^ e)

let test_parse_multiline_rejects_trailing_garbage () =
  let inputs =
    [
      "key = \"\"\"inline\"\"\" garbage";
      "key = \"\"\"\nline\n\"\"\" garbage";
    ]
  in
  List.iter
    (fun input ->
      match TL.parse_toml input with
      | Ok _ -> fail "expected parse error for trailing garbage after multiline close"
      | Error _ -> ())
    inputs

let test_parse_multiline_normalizes_crlf () =
  let input = "key = \"\"\"\r\nfirst\r\nsecond\r\n\"\"\"" in
  match TL.parse_toml input with
  | Ok doc ->
    (match List.assoc_opt "key" doc with
     | Some (TL.Toml_string s) ->
       check string "crlf normalized" "first\nsecond\n" s
     | _ -> fail "expected Toml_string")
  | Error e -> fail ("multiline CRLF failed: " ^ e)

(* TOML spec: up to two `"` immediately after closing `"""` are content. *)
let test_parse_multiline_single_trailing_quote_inline () =
  (* Inline multiline string with one trailing quote kept as content. *)
  let input = {|key = """"one quote""""|} in
  match TL.parse_toml input with
  | Ok doc ->
    (match List.assoc_opt "key" doc with
     | Some (TL.Toml_string s) ->
       check string "single trailing quote inline" "\"one quote\"" s
     | _ -> fail "expected Toml_string")
  | Error e -> fail ("single trailing quote inline failed: " ^ e)

let test_parse_multiline_double_trailing_quote_inline () =
  (* Inline multiline string with two trailing quotes kept as content. *)
  let input = {|key = """""two quotes"""""|} in
  match TL.parse_toml input with
  | Ok doc ->
    (match List.assoc_opt "key" doc with
     | Some (TL.Toml_string s) ->
       check string "double trailing quote inline" "\"\"two quotes\"\"" s
     | _ -> fail "expected Toml_string")
  | Error e -> fail ("double trailing quote inline failed: " ^ e)

let test_parse_multiline_trailing_quote_on_close_line () =
  (* Multiline string with one trailing quote on the closing line. *)
  let input = "key = \"\"\"\nsome content\n\"\"\"\"" in
  match TL.parse_toml input with
  | Ok doc ->
    (match List.assoc_opt "key" doc with
     | Some (TL.Toml_string s) ->
       check string "trailing quote multiline" "some content\n\"" s
     | _ -> fail "expected Toml_string")
  | Error e -> fail ("trailing quote multiline failed: " ^ e)

let test_parse_multiline_line_ending_backslash () =
  (* Line-ending backslash joins the next non-whitespace content. *)
  let input = "key = \"\"\"\nfirst \\\n    second\n\"\"\"" in
  match TL.parse_toml input with
  | Ok doc ->
    (match List.assoc_opt "key" doc with
     | Some (TL.Toml_string s) ->
       check string "line ending backslash" "first second\n" s
     | _ -> fail "expected Toml_string")
  | Error e -> fail ("line ending backslash failed: " ^ e)

let test_parse_error_unterminated_table () =
  let input = "[missing_bracket" in
  match TL.parse_toml input with
  | Ok _ -> fail "expected parse error"
  | Error _ -> ()

let test_parse_error_no_equals () =
  let input = "no_equals_here" in
  match TL.parse_toml input with
  | Ok _ -> fail "expected parse error"
  | Error _ -> ()

(* ================================================================ *)
(* Multi-line array tests                                            *)
(* ================================================================ *)

let test_parse_multiline_array () =
  let input = "tags = [\n  \"alpha\",\n  \"beta\",\n  \"gamma\",\n]" in
  match TL.parse_toml input with
  | Ok doc ->
    (match List.assoc_opt "tags" doc with
     | Some (TL.Toml_string_array xs) ->
       check int "array length" 3 (List.length xs);
       check string "first" "alpha" (List.nth xs 0);
       check string "second" "beta" (List.nth xs 1);
       check string "third" "gamma" (List.nth xs 2)
     | _ -> fail "expected Toml_string_array")
  | Error e -> fail e

let test_parse_multiline_array_no_trailing_comma () =
  let input = "tags = [\n  \"one\",\n  \"two\"\n]" in
  match TL.parse_toml input with
  | Ok doc ->
    (match List.assoc_opt "tags" doc with
     | Some (TL.Toml_string_array xs) ->
       check int "array length" 2 (List.length xs);
       check string "first" "one" (List.nth xs 0);
       check string "second" "two" (List.nth xs 1)
     | _ -> fail "expected Toml_string_array")
  | Error e -> fail e

let test_parse_multiline_array_with_comments () =
  let input = "tags = [\n  \"a\", # first\n  \"b\", # second\n]" in
  match TL.parse_toml input with
  | Ok doc ->
    (match List.assoc_opt "tags" doc with
     | Some (TL.Toml_string_array xs) ->
       check int "array length" 2 (List.length xs);
       check string "first" "a" (List.nth xs 0);
       check string "second" "b" (List.nth xs 1)
     | _ -> fail "expected Toml_string_array")
  | Error e -> fail e

let test_parse_multiline_array_empty () =
  let input = "tags = [\n]" in
  match TL.parse_toml input with
  | Ok doc ->
    (match List.assoc_opt "tags" doc with
     | Some (TL.Toml_string_array xs) ->
       check int "empty array" 0 (List.length xs)
     | _ -> fail "expected empty Toml_string_array")
  | Error e -> fail e

let test_parse_multiline_array_single_element () =
  let input = "tags = [\n  \"only\"\n]" in
  match TL.parse_toml input with
  | Ok doc ->
    (match List.assoc_opt "tags" doc with
     | Some (TL.Toml_string_array xs) ->
       check int "array length" 1 (List.length xs);
       check string "only" "only" (List.nth xs 0)
     | _ -> fail "expected Toml_string_array")
  | Error e -> fail e

let test_parse_multiline_array_unterminated () =
  let input = "tags = [\n  \"a\"\n" in
  match TL.parse_toml input with
  | Ok _ -> fail "expected parse error for unterminated multiline array"
  | Error _ -> ()

let test_parse_multiline_array_comment_only_lines () =
  let input = "tags = [\n  \"x\",\n  # comment line\n  \"y\"\n]" in
  match TL.parse_toml input with
  | Ok doc ->
    (match List.assoc_opt "tags" doc with
     | Some (TL.Toml_string_array xs) ->
       check int "array length" 2 (List.length xs);
       check string "first" "x" (List.nth xs 0);
       check string "second" "y" (List.nth xs 1)
     | _ -> fail "expected Toml_string_array")
  | Error e -> fail e

let test_parse_multiline_array_bracket_in_string () =
  let input = "tags = [\n  \"a]\",\n  \"[b\"\n]" in
  match TL.parse_toml input with
  | Ok doc ->
    (match List.assoc_opt "tags" doc with
     | Some (TL.Toml_string_array xs) ->
       check int "array length" 2 (List.length xs);
       check string "first" "a]" (List.nth xs 0);
       check string "second" "[b" (List.nth xs 1)
     | _ -> fail "expected Toml_string_array")
  | Error e -> fail e

(* ================================================================ *)
(* Profile defaults conversion tests                                 *)
(* ================================================================ *)

let test_profile_rejects_unknown_key () =
  let input = "[keeper]\ntypo_field = true\n" in
  match TL.parse_toml input with
  | Error error -> fail error
  | Ok doc ->
    (match KTP.profile_defaults_of_toml doc with
     | Ok _ -> fail "unknown Keeper field must fail closed"
     | Error detail ->
       check bool "generic unknown-key error" true
         (String_util.contains_substring detail "unknown keeper TOML keys");
       check bool "names unknown key" true
         (String_util.contains_substring detail "keeper.typo_field"))

(* A profile written before #34392 carries [autoboot_enabled] and
   [proactive_enabled]. Naming those two as unknown is not enough to act on:
   21 profiles failed to load and the operator had to read commit history to
   find [activation_mode] (#34602). The message names the keys the loader
   does accept, so the replacement is in the same line as the rejection, and
   no removed key name lives in the code. *)
let test_unknown_key_error_names_the_accepted_keys () =
  let input = "[keeper]\nautoboot_enabled = true\nproactive_enabled = true\n" in
  match TL.parse_toml input with
  | Error error -> fail error
  | Ok doc ->
    (match KTP.profile_defaults_of_toml doc with
     | Ok _ -> fail "removed Keeper keys must fail closed"
     | Error detail ->
       check bool "names both removed keys" true
         (String_util.contains_substring detail "keeper.autoboot_enabled"
          && String_util.contains_substring detail "keeper.proactive_enabled");
       check bool "names the accepted list" true
         (String_util.contains_substring detail "accepted keys:");
       check bool "the replacement is in the message" true
         (String_util.contains_substring detail "keeper.activation_mode");
       check bool "names the agent_core_env prefix" true
         (String_util.contains_substring detail "keeper.agent_core_env."))

(* Every key of [keeper.tools] is declared, so the table is closed: a typo
   such as [tools.nativ] fails the load instead of leaving the runtime on its
   default posture with nothing said. *)
let test_profile_rejects_a_typo_in_the_tools_table () =
  List.iter
    (fun (input, typo) ->
       match TL.parse_toml input with
       | Error error -> fail error
       | Ok doc ->
         (match KTP.profile_defaults_of_toml doc with
          | Ok _ ->
            fail (Printf.sprintf "%s must fail closed, not read as a default" typo)
          | Error detail ->
            check bool
              (Printf.sprintf "%s is named as unknown" typo)
              true
              (String_util.contains_substring detail typo)))
    [ "[keeper.tools]\nnativ = \"read\"\n", "keeper.tools.nativ"
    ; "[keeper.tools]\ngroup = [\"execute\"]\n", "keeper.tools.group"
    ; "[keeper.tools]\nnative_posture = \"read\"\n", "keeper.tools.native_posture"
    ]

(* Each declared kind must reject a value of another kind. Paired with
   [keeper_toml_fields], where a key cannot exist without a kind, this covers a
   newly added key too: it has to pick one of these four, and each is shown to
   fail the load rather than fall through to [Keeper_toml_loader], where a
   wrong-typed value and an absent one produce the same default (#26622). *)
let test_each_keeper_field_kind_rejects_a_wrong_typed_value () =
  List.iter
    (fun (field, wrong, expected_kind) ->
       let input = Printf.sprintf "[keeper]\n%s = %s\n" field wrong in
       match TL.parse_toml input with
       | Error error -> failf "fixture for %s did not parse: %s" field error
       | Ok doc ->
         (match KTP.profile_defaults_of_toml doc with
          | Ok _ -> failf "%s accepted a wrong-typed value" field
          | Error detail ->
            check bool
              (field ^ " names the field")
              true
              (String_util.contains_substring detail ("keeper." ^ field));
            check bool
              (field ^ " names the expected kind")
              true
              (String_util.contains_substring detail expected_kind)))
    [ "name", "true", "string"
    ; "activation_mode", "true", "string"
    ; "max_context_override", "\"128001\"", "integer"
    ; "mention_targets", "true", "string array"
    ; "board_interests", "true", "string array"
    ; "tools.deny", "true", "string array"
    ]

(* [keeper.tools] now carries three keys ([native], [attached_allow],
   [deny]). The declared kind list makes any sibling an unknown key, so a
   typo cannot silently keep the runtime's default posture. *)
let test_profile_parses_tools_native () =
  List.iter
    (fun (raw, expected) ->
       let input = Printf.sprintf "[keeper.tools]\nnative = %S\n" raw in
       match TL.parse_toml input with
       | Error error -> fail error
       | Ok doc ->
         (match KTP.profile_defaults_of_toml doc with
          | Error e -> fail e
          | Ok d ->
            check bool
              (Printf.sprintf "native %s parses" raw)
              true
              (d.native_tool_posture = Some expected)))
    [ "none", Runtime_native_tools.Native_none
    ; "read", Runtime_native_tools.Native_read
    ; "full", Runtime_native_tools.Native_full
    ]




let test_profile_absent_tools_native_is_none () =
  let input = "[keeper]\nactivation_mode = \"autonomous\"\n" in
  match TL.parse_toml input with
  | Error error -> fail error
  | Ok doc ->
    (match KTP.profile_defaults_of_toml doc with
     | Error e -> fail e
     | Ok d ->
       check bool "absent native is None" true (d.native_tool_posture = None))

let test_profile_parses_voice_always_allow () =
  let input = "[keeper]\nvoice_always_allow = true\n" in
  match TL.parse_toml input with
  | Error error -> fail error
  | Ok doc ->
    (match KTP.profile_defaults_of_toml doc with
     | Error e -> fail e
     | Ok d ->
       check bool "voice_always_allow parses" true (d.voice_always_allow = Some true))

(* [keeper.meter] holds one of two names. Absent carries no meter; any
   other value fails the load and names the allowed ones, so a typo does not
   leave the Keeper without a meter it was meant to see. *)
let test_profile_parses_meter () =
  List.iter
    (fun (label, input, expected) ->
       match TL.parse_toml input with
       | Error error -> failf "%s: parse_toml: %s" label error
       | Ok doc ->
         (match KTP.profile_defaults_of_toml doc with
          | Error e -> failf "%s: profile_defaults_of_toml: %s" label e
          | Ok d -> check bool label true (d.meter = expected)))
    [ "every_round", "[keeper]\nmeter = \"every_round\"\n", Some Masc.Keeper_turn_meter.Every_round
    ; "first_round", "[keeper]\nmeter = \"first_round\"\n", Some Masc.Keeper_turn_meter.First_round
    ; "absent", "[keeper]\nactivation_mode = \"autonomous\"\n", None
    ]

let test_profile_rejects_invalid_meter () =
  List.iter
    (fun input ->
       match TL.parse_toml input with
       | Error error -> failf "fixture did not parse: %s" error
       | Ok doc ->
         (match KTP.profile_defaults_of_toml doc with
          | Ok _ -> failf "accepted %S" input
          | Error detail ->
            check bool "names the key" true (String_util.contains_substring detail "invalid meter");
            check bool "names the allowed values" true
              (String_util.contains_substring detail "every_round, first_round")))
    [ "[keeper]\nmeter = \"off\"\n"; "[keeper]\nmeter = \"\"\n"; "[keeper]\nmeter = \"Every_round\"\n" ]

let test_profile_rejects_a_wrong_typed_meter () =
  match TL.parse_toml "[keeper]\nmeter = true\n" with
  | Error error -> fail error
  | Ok doc ->
    (match KTP.profile_defaults_of_toml doc with
     | Ok _ -> fail "accepted meter = true"
     | Error detail ->
       check bool "names the field" true (String_util.contains_substring detail "keeper.meter"))

let test_profile_parses_tools_masc_enabled () =
  List.iter
    (fun (label, input, expected) ->
       match TL.parse_toml input with
       | Error error -> failf "%s: parse_toml: %s" label error
       | Ok doc ->
         (match KTP.profile_defaults_of_toml doc with
          | Error e -> failf "%s: profile_defaults_of_toml: %s" label e
          | Ok d ->
            check (option bool) label expected d.masc_tools_enabled))
    [ "tools.masc_enabled = false", "[keeper.tools]\nmasc_enabled = false\n", Some false
    ; "tools.masc_enabled = true", "[keeper.tools]\nmasc_enabled = true\n", Some true
    ; "absent tools.masc_enabled", "[keeper]\n", None
    ];
  match TL.parse_toml "[keeper.tools]\nmasc_enabled = \"false\"\n" with
  | Error error -> fail error
  | Ok doc ->
    (match KTP.profile_defaults_of_toml doc with
     | Ok _ -> fail "non-bool tools.masc_enabled should fail"
     | Error _ -> ())


let test_profile_rejects_invalid_tools_native () =
  let input = "[keeper.tools]\nnative = \"yolo\"\n" in
  match TL.parse_toml input with
  | Error error -> fail error
  | Ok doc ->
    (match KTP.profile_defaults_of_toml doc with
     | Ok _ -> fail "invalid keeper.tools.native must fail closed"
     | Error detail ->
       check bool "names the key" true
         (String_util.contains_substring detail "keeper.tools.native");
       check bool "lists allowed values" true
         (String_util.contains_substring detail "none, read, full"))

let test_profile_rejects_unknown_tools_sibling_key () =
  let input = "[keeper.tools]\ngroups = [\"board\"]\n" in
  match TL.parse_toml input with
  | Error error -> fail error
  | Ok doc ->
    (match KTP.profile_defaults_of_toml doc with
     | Ok _ -> fail "unknown [keeper.tools] key must fail closed"
     | Error detail ->
       check bool "generic unknown-key error" true
         (String_util.contains_substring detail "unknown keeper TOML keys");
       check bool "names unknown key" true
         (String_util.contains_substring detail "keeper.tools.groups"))

let test_profile_accepts_inline_tables () =
  let inline_input =
    {|
[keeper]
name = "alpha"
tools = { native = "none", deny = ["masc_board_post"] }
skills = { names = ["a", "b"] }
|}
  in
  let table_input =
    {|
[keeper]
name = "alpha"

[keeper.tools]
native = "none"
deny = ["masc_board_post"]

[keeper.skills]
names = ["a", "b"]
|}
  in
  let inline_doc =
    match TL.parse_toml inline_input with
    | Ok doc -> doc
    | Error e -> fail e
  in
  let table_doc =
    match TL.parse_toml table_input with
    | Ok doc -> doc
    | Error e -> fail e
  in
  check (list string) "inline table produces no unknown keys" []
    (KTP.detect_unknown_keeper_toml_keys inline_doc);
  let inline_defaults =
    match KTP.profile_defaults_of_toml inline_doc with
    | Ok defaults -> defaults
    | Error e -> fail e
  in
  let table_defaults =
    match KTP.profile_defaults_of_toml table_doc with
    | Ok defaults -> defaults
    | Error e -> fail e
  in
  check bool "inline tables match [keeper.tools]/[keeper.skills] defaults" true
    (inline_defaults = table_defaults);
  check bool "native posture is Native_none" true
    (inline_defaults.native_tool_posture = Some Runtime_native_tools.Native_none);
  check (list string) "deny list parsed" [ "masc_board_post" ]
    inline_defaults.tool_deny;
  check (option (list string)) "skills.names parsed" (Some [ "a"; "b" ])
    inline_defaults.skill_names;
  let typo_doc =
    match TL.parse_toml "[keeper]\ntools = { nativ = \"none\" }\n" with
    | Ok doc -> doc
    | Error e -> fail e
  in
  check (list string) "unknown key inside inline table is surfaced"
    [ "keeper.tools.nativ" ]
    (KTP.detect_unknown_keeper_toml_keys typo_doc);
  let wrong_type_doc =
    match TL.parse_toml "[keeper]\ntools = { native = 42 }\n" with
    | Ok doc -> doc
    | Error e -> fail e
  in
  match KTP.profile_defaults_of_toml wrong_type_doc with
  | Ok _ -> fail "wrong-typed field inside inline table must fail closed"
  | Error detail ->
    check bool "wrong-typed inline field names keeper.tools.native" true
      (String_util.contains_substring detail "keeper.tools.native")



let test_skill_names_preserve_absent_empty_and_exact_values () =
  let parse input =
    match TL.parse_toml input with
    | Error error -> fail error
    | Ok doc ->
      (match KTP.profile_defaults_of_toml doc with
       | Ok defaults -> defaults
       | Error detail -> fail detail)
  in
  let absent = parse "[keeper]\ninstructions = \"test\"\n" in
  check (option (list string)) "absent means all" None absent.KTP.skill_names;
  let empty = parse "[keeper]\ninstructions = \"test\"\n[keeper.skills]\nnames = []\n" in
  check (option (list string)) "explicit empty means none" (Some []) empty.KTP.skill_names;
  let exact =
    parse
      "[keeper]\ninstructions = \"test\"\n[keeper.skills]\nnames = [\"guide\", \"Guide\", \"guide\"]\n"
  in
  check
    (option (list string))
    "exact values are deduplicated without case normalization"
    (Some [ "guide"; "Guide" ])
    exact.KTP.skill_names
;;

let test_board_interests_default_off_and_canonical () =
  let parse input =
    match TL.parse_toml input with
    | Error error -> fail error
    | Ok doc ->
      (match KTP.profile_defaults_of_toml doc with
       | Ok defaults -> defaults
       | Error detail -> fail detail)
  in
  let absent = parse "[keeper]\ninstructions = \"test\"\n" in
  check (list string) "omission turns targetless discovery off" []
    absent.KTP.board_interests;
  let exact =
    parse
      "[keeper]\nboard_interests = [\" Memory \", \"Board\", \"Memory\"]\n"
  in
  check (list string) "interests are canonical" [ "Board"; "Memory" ]
    exact.KTP.board_interests
;;

let test_tool_deny_parses_absent_empty_and_exact_values () =
  let parse input =
    match TL.parse_toml input with
    | Error error -> fail error
    | Ok doc ->
      (match KTP.profile_defaults_of_toml doc with
       | Ok defaults -> defaults
       | Error detail -> fail detail)
  in
  let absent = parse "[keeper]\ninstructions = \"test\"\n" in
  check (list string) "absent denies nothing" [] absent.KTP.tool_deny;
  let empty = parse "[keeper.tools]\ndeny = []\n" in
  check (list string) "explicit empty denies nothing" [] empty.KTP.tool_deny;
  let exact =
    parse
      "[keeper.tools]\ndeny = [\"keeper_job_start\", \"masc_keeper_delegate\", \"keeper_job_start\"]\n"
  in
  check
    (list string)
    "values are deduplicated in order"
    [ "keeper_job_start"; "masc_keeper_delegate" ]
    exact.KTP.tool_deny
;;

let test_activation_modes () =
  List.iter (fun (wire, restores, spontaneous) ->
    let doc = match TL.parse_toml (Printf.sprintf "[keeper]\nactivation_mode = %S\n" wire) with
      | Ok doc -> doc | Error error -> fail error in
    let defaults = match KTP.profile_defaults_of_toml doc with
      | Ok defaults -> defaults | Error error -> fail error in
    match defaults.activation_mode with
    | None -> fail "declared mode disappeared"
    | Some mode ->
      check string "round trip" wire (Masc.Keeper_activation_mode.to_string mode);
      check bool "owner restoration" restores (Masc.Keeper_activation_mode.restore_owner mode);
      check bool "spontaneous initiative" spontaneous (Masc.Keeper_activation_mode.spontaneous mode))
    ["manual", false, false; "on_demand", true, false; "autonomous", true, true];
  List.iter (fun body ->
    let doc = match TL.parse_toml ("[keeper]\n" ^ body ^ "\n") with
      | Ok doc -> doc | Error error -> fail error in
    match KTP.profile_defaults_of_toml doc with
    | Error _ -> () | Ok _ -> fail "unknown mode or removed boolean was accepted")
    ["activation_mode = \"automatic\""; "activation_mode = true"
    ; "autoboot_enabled = true"; "proactive_enabled = false"]
;;

let test_profile_full () =
  let input = {|
[keeper]
mention_targets = ["sherlock", "log-analyzer"]
board_interests = [" Memory ", "Board", "Memory"]
activation_mode = "manual"
max_context_override = 128001
|} in
  match TL.parse_toml input with
  | Error e -> fail e
  | Ok doc ->
    match KTP.profile_defaults_of_toml doc with
    | Error e -> fail e
    | Ok d ->
      check int "mention_targets" 2 (List.length d.mention_targets);
      check (list string) "canonical board interests" [ "Board"; "Memory" ]
        d.board_interests;
      check (option string) "activation mode" (Some "manual")
        (Option.map Masc.Keeper_activation_mode.to_string d.activation_mode);
      check (option int) "max_context_override" (Some 128_001)
        d.max_context_override

let test_profile_rejects_wrong_known_field_shape () =
  let input =
    {|
[keeper]
activation_mode = [true, false]
|}
  in
  match TL.parse_toml input with
  | Error error -> fail error
  | Ok doc ->
    (match KTP.profile_defaults_of_toml doc with
     | Ok _ -> fail "known scalar field must not silently use its default"
     | Error message ->
       check bool "names field" true
         (String_util.contains_substring message "keeper.activation_mode");
       check bool "names expected type" true
         (String_util.contains_substring message "string"))

let test_profile_rejects_invalid_max_context_override () =
  let input =
    {|
[keeper]
max_context_override = 0
|}
  in
  match TL.parse_toml input with
  | Error error -> fail error
  | Ok doc ->
    (match KTP.profile_defaults_of_toml doc with
     | Ok _ -> fail "expected invalid max_context_override error"
     | Error message ->
       check bool "names max_context_override" true
         (String_util.contains_substring message "max_context_override"))

(* ================================================================ *)
(* File loading tests                                                *)
(* ================================================================ *)

let test_load_from_file () =
  (* Write a temp file *)
  let tmp = Filename.temp_file "keeper_toml_test" ".toml" in
  let content = {|
[keeper]
name = "test-keeper"
|} in
  let oc = open_out tmp in
  output_string oc content;
  close_out oc;
  (match KTP.load_keeper_toml tmp with
   | Error e -> fail (KTP.keeper_toml_load_error_to_string e)
   | Ok (name, defaults) ->
     check string "name from toml" "test-keeper" name;
     check (option string) "instructions" None defaults.instructions;
     check (option string) "manifest" (Some tmp) defaults.manifest_path);
  Sys.remove tmp

let test_load_name_from_filename () =
  let tmp_dir = Filename.get_temp_dir_name () in
  let path = Filename.concat tmp_dir "my-analyzer.toml" in
  let content = {|
[keeper]
|} in
  let oc = open_out path in
  output_string oc content;
  close_out oc;
  (match KTP.load_keeper_toml path with
   | Error e -> fail (KTP.keeper_toml_load_error_to_string e)
   | Ok (name, _) ->
     check string "name from filename" "my-analyzer" name);
  Sys.remove path

let test_load_invalid_name () =
  let tmp = Filename.temp_file "keeper_toml_test" ".toml" in
  let content = {|
[keeper]
name = "invalid name with spaces"
|} in
  let oc = open_out tmp in
  output_string oc content;
  close_out oc;
  (match KTP.load_keeper_toml tmp with
   | Ok _ -> fail "expected error for invalid name"
   | Error _ -> ());
  Sys.remove tmp

(* ================================================================ *)
(* Discovery tests                                                   *)
(* ================================================================ *)

let test_discover_empty_dir () =
  let tmp_dir = Filename.temp_file "keeper_discover" "" in
  Sys.remove tmp_dir;
  Unix.mkdir tmp_dir 0o755;
  let result = KTP.discover_keepers_toml tmp_dir in
  check int "empty dir" 0 (List.length result);
  Unix.rmdir tmp_dir

let test_discover_with_files () =
  let tmp_dir = Filename.temp_file "keeper_discover" "" in
  Sys.remove tmp_dir;
  Unix.mkdir tmp_dir 0o755;
  (* Create two TOML files *)
  let write_file name content =
    let path = Filename.concat tmp_dir name in
    let oc = open_out path in
    output_string oc content;
    close_out oc
  in
  write_file "alpha.toml" {|
[keeper]
instructions = "alpha instructions"
|};
  write_file "beta.toml" {|
[keeper]
instructions = "beta instructions"
|};
  write_file "not-toml.json" {|{"ignored": true}|};
  let result = KTP.discover_keepers_toml tmp_dir in
  check int "two keepers" 2 (List.length result);
  let names = List.map KTP.keeper_toml_discovery_name result in
  check bool "has alpha" true (List.mem "alpha" names);
  check bool "has beta" true (List.mem "beta" names);
  (* Cleanup *)
  Array.iter
    (fun f -> Sys.remove (Filename.concat tmp_dir f))
    (Sys.readdir tmp_dir);
  Unix.rmdir tmp_dir

let test_discover_nonexistent_dir () =
  let result = KTP.discover_keepers_toml "/nonexistent/path/keepers" in
  check int "nonexistent dir" 0 (List.length result)

let test_discover_retains_invalid_files () =
  let tmp_dir = Filename.temp_file "keeper_discover" "" in
  Sys.remove tmp_dir;
  Unix.mkdir tmp_dir 0o755;
  let write_file name content =
    let path = Filename.concat tmp_dir name in
    let oc = open_out path in
    output_string oc content;
    close_out oc
  in
  write_file "good.toml" {|
[keeper]
activation_mode = "manual"
|};
  write_file "bad.toml" "[broken";
  let result = KTP.discover_keepers_toml tmp_dir in
  check int "valid and invalid keepers remain visible" 2 (List.length result);
  let names = List.map KTP.keeper_toml_discovery_name result in
  check (list string) "configured names" [ "bad"; "good" ] names;
  (match List.hd result with
   | KTP.Invalid { keeper_name; error } ->
     check string "invalid keeper name comes from file" "bad" keeper_name;
     check bool "invalid file keeps parse kind" true
       (error.kind = KTP.Parse_error)
   | KTP.Loaded _ -> fail "expected bad.toml to remain as Invalid");
  Array.iter
    (fun f -> Sys.remove (Filename.concat tmp_dir f))
    (Sys.readdir tmp_dir);
  Unix.rmdir tmp_dir

let read_text_file path =
  let channel = open_in_bin path in
  Fun.protect
    ~finally:(fun () -> close_in_noerr channel)
    (fun () -> really_input_string channel (in_channel_length channel))
;;

(* Every keeper TOML this repo ships has to load, and presets/ counts:
   scripts/seed-team.sh copies those files verbatim into a live config dir, so a
   value the parser rejects there produces a keeper that never starts.

   The check runs the real loader rather than matching field spellings, so the
   whole field domain is covered rather than one key at a time.

   Both counts are asserted before the walk. A path typo would otherwise iterate
   an empty list and pass forever. *)
let test_shipped_keeper_profiles_load () =
  let repo = repo_root () in
  let toml_files dir =
    if Sys.file_exists dir && Sys.is_directory dir
    then
      Sys.readdir dir
      |> Array.to_list
      |> List.filter (fun file -> Filename.check_suffix file ".toml")
      |> List.map (Filename.concat dir)
      |> List.sort String.compare
    else []
  in
  let preset_files =
    let presets_dir = Filename.concat repo "presets" in
    if Sys.file_exists presets_dir && Sys.is_directory presets_dir
    then
      Sys.readdir presets_dir
      |> Array.to_list
      |> List.sort String.compare
      |> List.concat_map (fun preset ->
           toml_files
             (Filename.concat presets_dir (Filename.concat preset "keepers")))
    else []
  in
  (* The roster a fresh workspace is seeded with. It reaches an operator who
     has authored nothing, so it is the one set where an unloadable profile is
     met before there is anything to compare it against. *)
  let default_roster_files = toml_files (Filename.concat repo "config/keepers-default") in
  check bool "config/keepers-default holds the fresh-install roster" true
    (default_roster_files <> []);
  check bool "presets hold keeper TOMLs" true (preset_files <> []);
  List.iter
    (fun path ->
      let contents = read_text_file path in
      match TL.parse_toml contents with
      | Error error -> fail (path ^ ": " ^ error)
      | Ok doc ->
        (match KTP.profile_defaults_of_toml doc with
         | Ok _ -> ()
         | Error detail -> fail (path ^ ": " ^ detail)))
    (default_roster_files @ preset_files)

(* The fresh-install roster reaches a host with no model and no sandbox: that
   is the state a fresh install is in. A Keeper that autoboots there fails on
   first start, which is what excluding [config/keepers] from the seed was
   written for after 2026-09-05. Shipping one Keeper is only safe while it
   waits to be started. *)
let test_default_roster_does_not_autoboot () =
  let repo = repo_root () in
  let dir = Filename.concat repo "config/keepers-default" in
  let files =
    Sys.readdir dir
    |> Array.to_list
    |> List.filter (fun file -> Filename.check_suffix file ".toml")
    |> List.sort String.compare
  in
  check bool "fresh-install roster is non-empty" true (files <> []);
  List.iter
    (fun file ->
      let path = Filename.concat dir file in
      match TL.parse_toml (read_text_file path) with
      | Error error -> fail (path ^ ": " ^ error)
      | Ok doc ->
        (match KTP.profile_defaults_of_toml doc with
         | Error detail -> fail (path ^ ": " ^ detail)
         | Ok defaults ->
           check
             (option bool)
             (file ^ " autoboot_enabled")
             (Some false)
             (Option.map Masc.Keeper_activation_mode.restore_owner defaults.KTP.activation_mode)))
    files

let concrete_keeper_inventory_path repo =
  Filename.concat repo "test/fixtures/concrete-keeper-identities.txt"
;;

let concrete_keeper_inventory repo =
  read_text_file (concrete_keeper_inventory_path repo)
  |> String.split_on_char '\n'
  |> List.map String.trim
  |> List.filter (fun line -> line <> "" && not (String.starts_with ~prefix:"#" line))
;;

let rec ocaml_source_files path =
  if Sys.is_directory path
  then
    Sys.readdir path
    |> Array.to_list
    |> List.concat_map (fun name -> ocaml_source_files (Filename.concat path name))
  else if Filename.check_suffix path ".ml" || Filename.check_suffix path ".mli"
  then [ path ]
  else []
;;

(* Every string literal in an OCaml source, lowercased and joined, and
   nothing else.

   What this guard is for is written in its own failure message: a fixture
   needs a name, and an ordinary word eventually picks a live Keeper's. A
   name a fixture uses is a literal. Reading the whole file caught the
   comments too, and a comment naming the Keeper a measurement was taken on
   -- lib/types/prompt_block_id.mli counts turns on one, and four more cite
   an incident by the Keeper it happened to -- is provenance for the
   sentence around it, not a fixture that will couple a test to live state.
   Seven of the thirteen it reported were that.

   Quoted-string literals ({|...|}) count, and their bodies are taken
   verbatim. Comments are skipped, and they nest: a quoted name inside one
   is provenance, not a fixture. A string inside a comment is skipped too,
   so a close-comment token in one does not end the comment early. *)
let string_literals_of_ocaml source =
  let n = String.length source in
  let buf = Buffer.create 256 in
  (* A char literal is 'X' or '\X'; a type variable 'a is not. Returns the
     index just past the closing quote, or i when this is not a char literal.
     Without this, a char literal holding a quote -- '"' -- opens a string
     that runs to the next quote in the file. *)
  let char_literal_end i =
    if i + 2 < n && source.[i] = '\'' && source.[i + 2] = '\''
    then i + 3
    else if i + 3 < n && source.[i] = '\'' && source.[i + 1] = '\\' && source.[i + 3] = '\''
    then i + 4
    else i
  in
  let rec scan i =
    if i >= n
    then ()
    else if i + 1 < n && source.[i] = '(' && source.[i + 1] = '*'
    then comment (i + 2) 1
    else if source.[i] = '"'
    then quoted (i + 1)
    else if i + 1 < n && source.[i] = '{' && source.[i + 1] = '|'
    then braced (i + 2)
    else if char_literal_end i > i
    then scan (char_literal_end i)
    else scan (i + 1)
  and comment i depth =
    if i >= n
    then ()
    else if i + 1 < n && source.[i] = '*' && source.[i + 1] = ')'
    then if depth = 1 then scan (i + 2) else comment (i + 2) (depth - 1)
    else if i + 1 < n && source.[i] = '(' && source.[i + 1] = '*'
    then comment (i + 2) (depth + 1)
    else if source.[i] = '"'
    then comment_quoted (i + 1) depth
    else if char_literal_end i > i
    then comment (char_literal_end i) depth
    else comment (i + 1) depth
  and comment_quoted i depth =
    if i >= n
    then ()
    else if source.[i] = '\\' && i + 1 < n
    then comment_quoted (i + 2) depth
    else if source.[i] = '"'
    then comment (i + 1) depth
    else comment_quoted (i + 1) depth
  and quoted i =
    if i >= n
    then ()
    else if source.[i] = '\\' && i + 1 < n
    then quoted (i + 2)
    else if source.[i] = '"'
    then (
      Buffer.add_char buf '\n';
      scan (i + 1))
    else (
      Buffer.add_char buf (Char.lowercase_ascii source.[i]);
      quoted (i + 1))
  and braced i =
    if i >= n
    then ()
    else if i + 1 < n && source.[i] = '|' && source.[i + 1] = '}'
    then (
      Buffer.add_char buf '\n';
      scan (i + 2))
    else (
      Buffer.add_char buf (Char.lowercase_ascii source.[i]);
      braced (i + 1))
  in
  scan 0;
  Buffer.contents buf
;;

let test_ocaml_sources_exclude_declared_concrete_keeper_identities () =
  let repo = repo_root () in
  let identities = concrete_keeper_inventory repo in
  check bool "concrete Keeper inventory is declared" true (identities <> []);
  let source_files =
    [ "bin"; "lib"; "packages"; "test" ]
    |> List.concat_map (fun root -> ocaml_source_files (Filename.concat repo root))
  in
  (* Every violation, not the first. [failf] inside the loop stopped at one
     file, so four of the five that had accumulated by 2026-08-24 stayed
     invisible until the one ahead of them was cleared -- and each round of
     that costs a full CI build to learn the next name. *)
  let violations =
    source_files
    |> List.concat_map (fun path ->
         let source = string_literals_of_ocaml (read_text_file path) in
         identities
         |> List.filter (fun identity ->
              String_util.contains_substring source (String.lowercase_ascii identity))
         |> List.map (fun identity -> Printf.sprintf "%s: %S" path identity))
  in
  if violations <> []
  then
    failf
      "concrete Keeper identities remain in OCaml source (%d):\n  %s\n\nA fixture needs a name, and an ordinary word eventually picks a live Keeper's. Rename it to one absent from %s. Three fixtures in one file hit this on 2026-08-25, each from an unrelated PR, because nothing tells an author which words are taken until CI does."
      (List.length violations)
      (String.concat "\n  " violations)
      (concrete_keeper_inventory_path repo)
;;

(* The scanner's contract, pinned directly. discovery 17 exercises it over
   the whole tree, but only where the tree happens to hold such a pattern;
   this says it for the scanner itself. The token is deliberately not a
   concrete Keeper identity: this file is part of the tree discovery 17
   reads, so a real name here would be the very collision it forbids. *)
let test_string_literals_of_ocaml_lexing () =
  check string "a comment is skipped" ""
    (string_literals_of_ocaml "(* \"example\" *)");
  check string "a nested comment is skipped" ""
    (string_literals_of_ocaml "(* outer (* \"example\" *) still *)");
  check string "a string in a comment does not end it early" ""
    (string_literals_of_ocaml "(* \"*)\" \"example\" *)");
  check string "a literal outside a comment is read" "example\n"
    (string_literals_of_ocaml "let x = \"example\"");
  check string "a braced literal is read" "example\n"
    (string_literals_of_ocaml "let x = {|example|}");
  check string "a comment between literals is skipped" "a\nb\n"
    (string_literals_of_ocaml "let a = \"a\" (* \"example\" *) let b = \"b\"");
  (* A char literal holding a quote must not open a string that runs to the
     next quote in the file. *)
  check string "a char literal in a comment does not open a string" "example\n"
    (string_literals_of_ocaml "(* '\"' *) \"example\"");
  check string "a char literal outside a comment is skipped" "example\n"
    (string_literals_of_ocaml "let c = '\"' in \"example\"")
;;

let with_temp_dir prefix f =
  let dir = Filename.temp_file prefix "" in
  Sys.remove dir;
  Unix.mkdir dir 0o755;
  let rec rm_rf path =
    if Sys.file_exists path then
      if Sys.is_directory path then begin
        Sys.readdir path |> Array.iter (fun name -> rm_rf (Filename.concat path name));
        Unix.rmdir path
      end else
        Sys.remove path
  in
  Fun.protect ~finally:(fun () -> rm_rf dir) (fun () -> f dir)

let rec mkdir_p dir =
  if dir = "" || dir = "." || dir = "/" then ()
  else if Sys.file_exists dir then ()
  else begin
    mkdir_p (Filename.dirname dir);
    Unix.mkdir dir 0o755
  end

let write_file path content =
  let oc = open_out path in
  output_string oc content;
  close_out oc

let test_typed_keeper_toml_edits_preserve_unrelated_fields () =
  with_temp_dir "keeper-toml-edits" @@ fun dir ->
  let path = Filename.concat dir "probe.toml" in
  write_file path
    {|
# operator comment
[keeper]
name = "probe"
"activation_mode"	= "autonomous"
max_context_override	= 200000

[keeper.agent_core_env]
AGENT_CORE_OPENAI_BASE_URL = "http://127.0.0.1:1"
|};
  (match
     TL.edit_keeper_toml_fields_strict_staged
       ~path
       [ "activation_mode", TL.Set (TL.Toml_string "manual")
       ; "sandbox_image", TL.Set (TL.Toml_string "keeper:test")
       ; "mention_targets", TL.Set (TL.Toml_string_array [ "/tmp/a"; "/tmp/b" ])
       ; "max_context_override", TL.Remove
       ]
   with
   | Error error -> fail (Fs_compat.atomic_replace_failure_to_string error)
   | Ok () -> ());
  let content =
    match Safe_ops.read_file_safe path with
    | Error error -> fail error
    | Ok content -> content
  in
  check bool "comment survives" true
    (String_util.contains_substring content "# operator comment");
  match TL.parse_toml content with
  | Error error -> fail error
  | Ok doc ->
    check (option string) "activation mode updated" (Some "manual")
      (TL.toml_string_opt doc "keeper.activation_mode");
    check (option string) "sandbox image inserted" (Some "keeper:test")
      (TL.toml_string_opt doc "keeper.sandbox_image");
    check (list string) "list inserted" [ "/tmp/a"; "/tmp/b" ]
      (TL.toml_string_list doc "keeper.mention_targets");
    check (option int) "context override removed" None
      (TL.toml_int_opt doc "keeper.max_context_override");
    check (option string) "unrelated table survives"
      (Some "http://127.0.0.1:1")
      (TL.toml_string_opt doc "keeper.agent_core_env.AGENT_CORE_OPENAI_BASE_URL")

let test_keeper_toml_writer_rejects_table_assignment_shapes () =
  with_temp_dir "keeper-toml-invalid-writer-shape" @@ fun dir ->
  let shapes =
    [ "table", TL.Toml_table [ "nested", TL.Toml_string "value" ]
    ; "table array", TL.Toml_table_array []
    ]
  in
  List.iter
    (fun (label, value) ->
      let path = Filename.concat dir (String.map (function ' ' -> '-' | c -> c) label ^ ".toml") in
      match TL.create_keeper_toml_file_strict_staged ~path [ "invalid", value ] with
      | Ok () -> failf "%s must not be rendered as a key assignment" label
      | Error failure ->
        let message = Fs_compat.atomic_replace_failure_to_string failure in
        check bool (label ^ " error is explicit") true
          (String_util.contains_substring message "cannot be rendered");
        check bool (label ^ " file is not created") false (Sys.file_exists path))
    shapes

let test_keeper_toml_writer_round_trips_control_escapes () =
  with_temp_dir "keeper-toml-control-escapes" @@ fun dir ->
  let path = Filename.concat dir "control.toml" in
  write_file path "[keeper]\ninstructions = \"old\"\n";
  let value =
    "before"
    ^ String.make 1 (Char.chr 8)
    ^ String.make 1 (Char.chr 12)
    ^ "after"
  in
  (match
     TL.edit_keeper_toml_fields_strict_staged
       ~path
       [ "instructions", TL.Set (TL.Toml_string value) ]
   with
   | Error error -> fail (Fs_compat.atomic_replace_failure_to_string error)
   | Ok () -> ());
  match Safe_ops.read_file_safe path with
  | Error error -> fail error
  | Ok content ->
    (match TL.parse_toml content with
     | Error error -> fail ("writer emitted invalid TOML: " ^ error)
     | Ok doc ->
       check (option string) "control escapes survive writer round-trip"
         (Some value)
         (TL.toml_string_opt doc "keeper.instructions"))

let test_keeper_toml_writer_edits_multiline_assignments () =
  with_temp_dir "keeper-toml-multiline-edits" @@ fun dir ->
  let fixture () =
    "[keeper]\n"
    ^ "instructions = \"\"\"\n"
    ^ "line one\n"
    ^ "line two\n"
    ^ "\"\"\"\n"
    ^ "mention_targets = [\n"
    ^ "  \"/tmp/old-a\",\n"
    ^ "  \"/tmp/old-b\",\n"
    ^ "]\n"
  in
  let update_path = Filename.concat dir "update.toml" in
  write_file update_path (fixture ());
  (match
     TL.edit_keeper_toml_fields_strict_staged
       ~path:update_path
       [ "instructions", TL.Set (TL.Toml_string "updated\ninstructions")
       ; "mention_targets", TL.Set (TL.Toml_string_array [ "/tmp/new-a" ])
       ]
   with
   | Error error -> fail (Fs_compat.atomic_replace_failure_to_string error)
   | Ok () -> ());
  (match Safe_ops.read_file_safe update_path with
   | Error error -> fail error
   | Ok content ->
     match TL.parse_toml content with
     | Error error -> fail ("multiline update emitted invalid TOML: " ^ error)
     | Ok doc ->
       check (option string) "multiline string replaced"
         (Some "updated\ninstructions")
         (TL.toml_string_opt doc "keeper.instructions");
       check (list string) "multiline array replaced" [ "/tmp/new-a" ]
         (TL.toml_string_list doc "keeper.mention_targets"));
  let remove_path = Filename.concat dir "remove.toml" in
  write_file remove_path (fixture ());
  (match
     TL.edit_keeper_toml_fields_strict_staged
       ~path:remove_path
       [ "instructions", TL.Remove ]
   with
   | Error error -> fail (Fs_compat.atomic_replace_failure_to_string error)
   | Ok () -> ());
  match Safe_ops.read_file_safe remove_path with
  | Error error -> fail error
  | Ok content ->
    (match TL.parse_toml content with
     | Error error -> fail ("multiline removal emitted invalid TOML: " ^ error)
     | Ok doc ->
       check (option string) "multiline string removed" None
         (TL.toml_string_opt doc "keeper.instructions"))

let with_profile_base f =
  with_env_restore [ "MASC_CONFIG_DIR" ] @@ fun () ->
  Unix.putenv "MASC_CONFIG_DIR" "";
  Config_dir_resolver.reset ();
  with_temp_dir "keeper-profile-base" @@ fun base_path ->
  let config_dir = Filename.concat (Filename.concat base_path ".masc") "config" in
  let keepers_dir = Filename.concat config_dir "keepers" in
  mkdir_p keepers_dir;
  f ~base_path ~config_dir ~keepers_dir

let expect_profile_load_error ~base_path ~keeper_name ~kind ~failing_path =
  match
    KTP.load_keeper_profile_defaults_result_for_base_path
      ~base_path
      keeper_name
  with
  | Ok _ -> failf "expected %s profile to fail closed" keeper_name
  | Error error ->
    check bool "typed load error kind" true (error.kind = kind);
    check string "failing path" failing_path error.failing_path;
    error

let test_invalid_child_profile_fails_closed_before_dispatch () =
  with_profile_base @@ fun ~base_path ~config_dir:_ ~keepers_dir ->
  let keeper_path = Filename.concat keepers_dir "broken.toml" in
  write_file keeper_path
    "[keeper]\ngoal = [\n";
  let error =
    expect_profile_load_error
      ~base_path
      ~keeper_name:"broken"
      ~kind:KTP.Parse_error
      ~failing_path:keeper_path
  in
  check string "keeper path" keeper_path error.keeper_path;
  match
    Masc.Keeper_unified_turn_pre_dispatch.load_profile_defaults
      ~base_path
      ~keeper_name:"broken"
  with
  | Ok _ -> fail "invalid profile reached runtime execution construction"
  | Error
      (Agent_core.Error.Config
         (Agent_core.Error.InvalidConfig { field; detail })) ->
    check string "typed agent-core config field" "keeper.profile" field;
    check bool "agent-core error retains failing path" true
      (String_util.contains_substring detail keeper_path)
  | Error err ->
    failf "expected typed InvalidConfig, got %s" (Agent_core.Error.to_string err)

let test_default_source_snapshot_uses_explicit_base_path () =
  with_profile_base @@ fun ~base_path ~config_dir:_ ~keepers_dir ->
  let keeper_path = Filename.concat keepers_dir "snapshot-broken.toml" in
  write_file keeper_path "[broken";
  let snapshot =
    KTP.keeper_default_source_snapshot ~base_path "snapshot-broken"
  in
  check (option string) "invalid source is not projected" None snapshot.source_kind;
  match snapshot.config_error with
  | None -> fail "expected explicit-base snapshot to retain config error"
  | Some error ->
    check bool "snapshot parse kind" true (error.kind = KTP.Parse_error);
    check string "snapshot keeper path" keeper_path error.keeper_path;
    check string "snapshot failing path" keeper_path error.failing_path

(* Proves F386 at the loader: a keeper nothing declares is refused with
   [Declaration_not_found] naming the keeper and the path the loader looked
   at. On origin/main the same call answered with empty defaults, so every
   reader downstream ran on a profile no file had written. *)
let test_absent_profile_is_declaration_not_found () =
  with_profile_base @@ fun ~base_path ~config_dir:_ ~keepers_dir ->
  let expected_path = Filename.concat keepers_dir "absent.toml" in
  let error =
    expect_profile_load_error
      ~base_path
      ~keeper_name:"absent"
      ~kind:(KTP.Declaration_not_found "absent")
      ~failing_path:expected_path
  in
  check string "keeper path is the expected declaration" expected_path
    error.keeper_path;
  check bool "detail names the keeper and the path" true
    (String_util.contains_substring error.detail "absent"
     && String_util.contains_substring error.detail expected_path)

(* Proves F087: a deny list naming a tool no descriptor offers the model
   fails the load with [Unknown_deny_tool] -- at the loader, in the snapshot
   and on the pre-dispatch path alike -- and a model-visible name still
   loads. On origin/main the file loaded and turn setup logged a WARN row
   while the surface denied nothing. *)
let test_unknown_deny_tool_refuses_load () =
  with_profile_base @@ fun ~base_path ~config_dir:_ ~keepers_dir ->
  let path = Filename.concat keepers_dir "denier.toml" in
  let declaration deny =
    Printf.sprintf
      "[keeper]\ninstructions = \"Answer the question.\"\n\n[keeper.tools]\ndeny = [%s]\n"
      (String.concat ", " (List.map (Printf.sprintf "%S") deny))
  in
  let known =
    match
      Masc.Keeper_tool_descriptor.model_visible_descriptors ()
      |> List.concat_map Masc.Keeper_tool_descriptor.keeper_model_names
    with
    | name :: _ -> name
    | [] -> fail "no descriptor is model-visible"
  in
  write_file path (declaration [ known; "no-such-tool" ]);
  let error =
    expect_profile_load_error
      ~base_path
      ~keeper_name:"denier"
      ~kind:(KTP.Unknown_deny_tool [ "no-such-tool" ])
      ~failing_path:path
  in
  check bool "detail names the unnamed entry" true
    (String_util.contains_substring error.detail "no-such-tool");
  check (list string) "unknown_deny_tools keeps only the unnamed entry"
    [ "no-such-tool" ]
    (KTP.unknown_deny_tools [ known; "no-such-tool" ]);
  check (list string) "qualified detached Add-on deny stays valid; empty selector does not"
    [ "addon:" ]
    (KTP.unknown_deny_tools [ "addon:machine_press"; "addon:" ]);
  let snapshot = KTP.read_keeper_profile_snapshot ~base_path in
  (match KTP.snapshot_profile_defaults snapshot "denier" with
   | Ok _ -> fail "snapshot admitted the unnamed deny entry"
   | Error captured ->
     check bool "snapshot preserves the refusal" true (captured = error));
  (match
     Masc.Keeper_unified_turn_pre_dispatch.load_profile_defaults
       ~base_path
       ~keeper_name:"denier"
   with
   | Ok _ -> fail "unnamed deny entry reached runtime execution construction"
   | Error (Agent_core.Error.Config (Agent_core.Error.InvalidConfig { field; _ }))
     ->
     check string "typed agent-core config field" "keeper.profile" field
   | Error err ->
     failf "expected typed InvalidConfig, got %s" (Agent_core.Error.to_string err));
  write_file path (declaration [ known ]);
  match
    KTP.load_keeper_profile_defaults_result_for_base_path ~base_path "denier"
  with
  | Error error -> fail (KTP.keeper_toml_load_error_to_string error)
  | Ok defaults ->
    check (list string) "a model-visible name loads" [ known ]
      defaults.KTP.tool_deny

let test_keeper_config_directory_probe_is_typed () =
  let path = Filename.temp_file "keeper-config-not-dir" ".toml" in
  Fun.protect
    ~finally:(fun () -> if Sys.file_exists path then Sys.remove path)
    (fun () ->
      match KTP.keeper_toml_config_errors_in_dir_result path with
      | Ok _ -> fail "expected non-directory config path to fail the probe"
      | Error error ->
        check bool "closed probe kind" true
          (error.kind = KTP.Not_a_directory);
        check (option string) "probe path" (Some path) error.directory_path;
        let json = KTP.keeper_config_probe_error_to_json error in
        let open Yojson.Safe.Util in
        check string "projected probe kind" "not_a_directory"
          (json |> member "kind" |> to_string))

let restore_env name = function
  | Some value -> Unix.putenv name value
  | None ->
      (* OCaml 5.5 adds [Unix.unsetenv], but the supported 5.4 floor used here
         does not expose it. Config_dir_resolver normalizes empty env values to
         [None], so this restores the effective resolver state for these tests. *)
      Unix.putenv name ""

let with_config_dir f =
  with_temp_dir "keeper-config" @@ fun config_dir ->
  mkdir_p (Filename.concat config_dir "prompts");
  let original = Sys.getenv_opt "MASC_CONFIG_DIR" in
  Fun.protect
    ~finally:(fun () ->
      restore_env "MASC_CONFIG_DIR" original;
      Config_dir_resolver.reset ())
    (fun () ->
      Unix.putenv "MASC_CONFIG_DIR" config_dir;
      Config_dir_resolver.reset ();
      f config_dir)

let test_profile_defaults_materializable_for_name_uses_base_path () =
  let original_config = Sys.getenv_opt "MASC_CONFIG_DIR" in
  let original_base_path = Sys.getenv_opt "MASC_BASE_PATH" in
  Fun.protect
    ~finally:(fun () ->
      restore_env "MASC_CONFIG_DIR" original_config;
      restore_env "MASC_BASE_PATH" original_base_path;
      Config_dir_resolver.reset ())
    (fun () ->
      Unix.putenv "MASC_CONFIG_DIR" "";
      Unix.putenv "MASC_BASE_PATH" "";
      Config_dir_resolver.reset ();
      with_temp_dir "keeper-materializable" @@ fun base_path ->
      let config_dir =
        Filename.concat (Filename.concat base_path ".masc") "config"
      in
      let keepers_dir = Filename.concat config_dir "keepers" in
      mkdir_p keepers_dir;
      write_file (Filename.concat config_dir "runtime.toml") "";
      write_file
        (Filename.concat keepers_dir "runtime.toml")
        "[keeper]\nactivation_mode = \"autonomous\"\ninstructions = \"runtime keeper\"\n";
      check bool
        "explicit autoboot keeper is materializable"
        true
        (KTP.keeper_profile_defaults_materializable_for_name ~base_path
           "runtime"))

(* ================================================================ *)
(* Unknown-key detection                                             *)
(* ================================================================ *)

let test_detect_unknown_keys_empty_when_all_canonical () =
  let input = {|
[keeper]
mention_targets = ["a", "b"]
activation_mode = "manual"
|} in
  match TL.parse_toml input with
  | Error e -> fail e
  | Ok doc ->
    let unknown = KTP.detect_unknown_keeper_toml_keys doc in
    check (list string) "no unknown keys" [] unknown

let test_detect_unknown_keys_flags_provider_health_table () =
  let input = {|
[keeper]
mention_targets = ["a"]

[provider_health]
ttfrc_degraded_ms = 5000.0
timeout_count_5m_unhealthy = 3
|} in
  match TL.parse_toml input with
  | Error e -> fail e
  | Ok doc ->
    let unknown = KTP.detect_unknown_keeper_toml_keys doc in
    check (list string) "provider health table is not keeper config"
      [ "provider_health.timeout_count_5m_unhealthy"
      ; "provider_health.ttfrc_degraded_ms"
      ]
      (List.sort String.compare unknown)

let test_agent_core_env_parses_allowed_keys () =
  let input = {|
[keeper]
[keeper.agent_core_env]
AGENT_CORE_DEFAULT_MODEL = "provider-a/fast"
AGENT_CORE_MAX_TOKENS_DEFAULT = 16384
|} in
  match TL.parse_toml input with
  | Error e -> fail e
  | Ok doc ->
    match KTP.profile_defaults_of_toml doc with
    | Error e -> fail e
    | Ok d ->
      check int "agent_core_env count" 2 (List.length d.agent_core_env);
      check string "default model value"
        "provider-a/fast" (List.assoc "AGENT_CORE_DEFAULT_MODEL" d.agent_core_env);
      check string "max tokens default value"
        "16384" (List.assoc "AGENT_CORE_MAX_TOKENS_DEFAULT" d.agent_core_env)

let test_agent_core_env_drops_non_agent_core_prefix () =
  (* Guards against ambient env injection via keeper TOML: arbitrary keys
     outside the audited allowlist are silently dropped. *)
  let input = {|
[keeper]
[keeper.agent_core_env]
PATH = "/evil/bin:/usr/bin"
LD_PRELOAD = "/tmp/hack.so"
AGENT_CORE_DEFAULT_MODEL = "provider-a/fast"
MASC_KEEPER_UNLISTED_SETTING = "9999"
RANDOM_VAR = "nope"
|} in
  match TL.parse_toml input with
  | Error e -> fail e
  | Ok doc ->
    match KTP.profile_defaults_of_toml doc with
    | Error e -> fail e
    | Ok d ->
      check int "only allowed AGENT_CORE_* survives" 1 (List.length d.agent_core_env);
      check string "allowed AGENT_CORE key survives"
        "provider-a/fast" (List.assoc "AGENT_CORE_DEFAULT_MODEL" d.agent_core_env);
      check bool "PATH dropped" false (List.mem_assoc "PATH" d.agent_core_env);
      check bool "LD_PRELOAD dropped" false (List.mem_assoc "LD_PRELOAD" d.agent_core_env);
      check bool "unlisted keeper key dropped" false
        (List.mem_assoc "MASC_KEEPER_UNLISTED_SETTING" d.agent_core_env);
      check bool "RANDOM_VAR dropped" false (List.mem_assoc "RANDOM_VAR" d.agent_core_env)

let test_agent_core_env_absent_means_empty () =
  let input = {|
[keeper]
|} in
  match TL.parse_toml input with
  | Error e -> fail e
  | Ok doc ->
    match KTP.profile_defaults_of_toml doc with
    | Error e -> fail e
    | Ok d ->
      check int "no table → empty list" 0 (List.length d.agent_core_env)

let test_agent_core_env_not_flagged_as_unknown () =
  let input = {|
[keeper]
[keeper.agent_core_env]
AGENT_CORE_DEFAULT_MODEL = "provider-a/fast"
|} in
  match TL.parse_toml input with
  | Error e -> fail e
  | Ok doc ->
    let unknown = KTP.detect_unknown_keeper_toml_keys doc in
    check int "agent_core_env keys whitelisted" 0 (List.length unknown)

let test_agent_core_env_coerces_bool_to_string () =
  (* Bools in TOML become "1"/"0" strings for active AGENT_CORE boolean env knobs. *)
  let input = {|
[keeper]
[keeper.agent_core_env]
AGENT_CORE_ALLOW_TEST_PROVIDERS = true
AGENT_CORE_DELTA_CHECKPOINT = false
|} in
  match TL.parse_toml input with
  | Error e -> fail e
  | Ok doc ->
    match KTP.profile_defaults_of_toml doc with
    | Error e -> fail e
    | Ok d ->
      check string "true → 1" "1"
        (List.assoc "AGENT_CORE_ALLOW_TEST_PROVIDERS" d.agent_core_env);
      check string "false → 0" "0"
        (List.assoc "AGENT_CORE_DELTA_CHECKPOINT" d.agent_core_env)

let test_load_keeper_toml_rejects_unknown_keys () =
  let tmp = Filename.temp_file "keeper_unknown" ".toml" in
  write_file tmp "[keeper]\ntypo_field = 42\n";
  match KTP.load_keeper_toml tmp with
  | Ok _ ->
    Sys.remove tmp;
    fail "unknown Keeper TOML key must fail closed"
  | Error error ->
    Sys.remove tmp;
    check bool "profile error" true (error.kind = KTP.Profile_error);
    check bool "generic unknown-key error" true
      (String_util.contains_substring error.detail "unknown keeper TOML keys");
    check bool "unknown key retained" true
      (String_util.contains_substring error.detail "keeper.typo_field")

let test_keeper_toml_unknown_keys_in_dir_reports_files () =
  with_temp_dir "keeper-unknown-dir" @@ fun dir ->
  write_file (Filename.concat dir "alpha.toml")
    {|
[keeper]
name = "alpha"
typo_field = "unexpected"
|};
  write_file (Filename.concat dir "beta.toml")
    {|
[keeper]
name = "beta"
|};
  write_file (Filename.concat dir "bad.toml")
    {|
[keeper
name = "bad"
|};
  let rows = KTP.keeper_toml_unknown_keys_in_dir dir in
  match rows with
  | [ row ] ->
    check string "keeper name" "alpha" row.KTP.keeper_name;
    check string "path"
      (Filename.concat dir "alpha.toml")
      row.KTP.path;
    check (list string) "unknown keys"
      [ "keeper.typo_field" ]
      row.KTP.unknown_keys
  | _ ->
    fail
      (Printf.sprintf "expected one unknown-key row, got %d"
         (List.length rows))

let test_health_json_surfaces_keeper_toml_unknown_keys () =
  with_config_dir @@ fun config_dir ->
  let keepers_dir = Filename.concat config_dir "keepers" in
  mkdir_p keepers_dir;
  write_file (Filename.concat keepers_dir "alpha.toml")
    {|
[keeper]
name = "alpha"
sandbox_profile = "docker"
sandbox_image = "base"
typo_field = "unexpected"
|};
  let request = health_request () in
  let json =
    Runtime.make_health_json
      ~request_authority:(request_authority_exn request)
      request
  in
  let open Yojson.Safe.Util in
  let listener = json |> member "http_listener" in
  check bool "health exposes http listener diagnostics" true
    (match listener with `Assoc _ -> true | _ -> false);
  check bool "health listener status is surfaced" true
    (match listener |> member "status" with `String _ -> true | _ -> false);
  check bool "health listener active connections surfaced" true
    (match listener |> member "active_connections" with
    | `Int _ -> true
    | _ -> false);
  check int "unknown key count" 1
    (json |> member "keeper_config_unknown_key_count" |> to_int);
  check string "schema status" "blocked"
    (json |> member "keeper_config_schema_status" |> to_string);
  check bool "schema blocks" true
    (json |> member "keeper_config_schema_blocking" |> to_bool);
  check string "schema terminal reason" "config_invalid"
    (json |> member "keeper_config_schema_terminal_reason" |> to_string);
  check bool "operator action required" true
    (json |> member "keeper_config_operator_action_required" |> to_bool);
  let rows = json |> member "keeper_config_unknown_keys" |> to_list in
  (match rows with
   | [ row ] ->
     check string "keeper" "alpha" (row |> member "keeper" |> to_string);
     check string "terminal reason" "config_unknown_keys"
       (row |> member "terminal_reason" |> to_string);
     check string "severity" "error" (row |> member "severity" |> to_string);
     check string "row next action" "remove_unknown_keeper_toml_keys"
       (row |> member "next_action" |> to_string);
     check (list string) "unknown keys"
       [ "keeper.typo_field" ]
       (row |> member "unknown_keys" |> to_list |> List.map to_string)
   | _ ->
     fail
       (Printf.sprintf "expected one health unknown-key row, got %d"
          (List.length rows)));
  ()

let test_health_json_surfaces_typed_keeper_config_error () =
  with_config_dir @@ fun config_dir ->
  let keepers_dir = Filename.concat config_dir "keepers" in
  mkdir_p keepers_dir;
  let keeper_path = Filename.concat keepers_dir "broken.toml" in
  (* Unreadable keeper TOML: the path exists with a .toml suffix but cannot be
     read, so the loader reports Read_error against the keeper file itself. *)
  Unix.mkdir keeper_path 0o755;
  let request = health_request () in
  let json =
    Runtime.make_health_json
      ~request_authority:(request_authority_exn request)
      request
  in
  let open Yojson.Safe.Util in
  check int "config error count" 1
    (json |> member "keeper_config_error_count" |> to_int);
  check string "schema terminal reason" "config_invalid"
    (json |> member "keeper_config_schema_terminal_reason" |> to_string);
  check bool "config schema blocks dispatch" true
    (json |> member "keeper_config_schema_blocking" |> to_bool);
  let rows = json |> member "keeper_config_errors" |> to_list in
  match rows with
  | [ row ] ->
    check string "keeper" "broken" (row |> member "keeper" |> to_string);
    check string "typed kind" "read_error" (row |> member "kind" |> to_string);
    check string "child path" keeper_path
      (row |> member "keeper_path" |> to_string);
    check string "failing path" keeper_path
      (row |> member "failing_path" |> to_string);
    check string "terminal reason" "config_invalid"
      (row |> member "terminal_reason" |> to_string);
    check string "repair action" "fix_keeper_toml_config"
      (row |> member "next_action" |> to_string)
  | _ -> failf "expected one typed config error row, got %d" (List.length rows)

let test_health_json_build_exposes_runtime_binary_identity () =
  with_config_dir @@ fun _config_dir ->
  let request = health_request () in
  let json =
    Runtime.make_health_json
      ~request_authority:(request_authority_exn request)
      request
  in
  let open Yojson.Safe.Util in
  let build = json |> member "build" in
  check bool "build binary version populated" true
    (String.length (build |> member "binary_version" |> to_string) > 0);
  check bool "build commit source field present" true
    (match build |> member "commit_source" with `Null | `String _ -> true | _ -> false);
  check bool "build binary commit field present" true
    (match build |> member "binary_commit" with `Null | `String _ -> true | _ -> false);
  check bool "build repo head commit field present" true
    (match build |> member "repo_head_commit" with `Null | `String _ -> true | _ -> false);
  check bool "build executable path populated" true
    (String.length (build |> member "executable_path" |> to_string) > 0);
  check bool "build executable dir populated" true
    (String.length (build |> member "executable_dir" |> to_string) > 0);
  check bool "build repo_root field present" true
    (match build |> member "repo_root" with `Null | `String _ -> true | _ -> false)
  ;
  check bool "host build identity does not claim the separately loaded worker core" true
    (build |> member "ocaml_dos_core" = `Null)

(* ================================================================ *)
(* Test suite                                                        *)
(* ================================================================ *)

let snapshot_defaults_exn snapshot name =
  match KTP.snapshot_profile_defaults snapshot name with
  | Ok defaults -> defaults
  | Error error -> fail (KTP.keeper_toml_load_error_to_string error)

let test_projection_profile_snapshot_freshness () =
  with_profile_base @@ fun ~base_path ~config_dir:_ ~keepers_dir ->
  let a = Filename.concat keepers_dir "snapshot-a.toml" in
  let b = Filename.concat keepers_dir "snapshot-b.toml" in
  let declaration enabled = Printf.sprintf
      "[keeper]\ninstructions = \"Answer the question.\"\nactivation_mode = %S\n" (if enabled then "autonomous" else "manual") in
  write_file a (declaration true);
  let before = KTP.read_keeper_profile_snapshot ~base_path in
  write_file a (declaration false);
  write_file b (declaration true);
  check (option bool) "same projection keeps its captured declaration" (Some true)
    (Option.map Masc.Keeper_activation_mode.restore_owner (snapshot_defaults_exn before "snapshot-a").activation_mode);
  check (list string) "same projection does not discover later additions" ["snapshot-a"]
    (KTP.snapshot_configured_keeper_names before);
  let after = KTP.read_keeper_profile_snapshot ~base_path in
  check (option bool) "next projection observes edit immediately" (Some false)
    (Option.map Masc.Keeper_activation_mode.restore_owner (snapshot_defaults_exn after "snapshot-a").activation_mode);
  check (list string) "next projection observes added file" ["snapshot-a"; "snapshot-b"]
    (KTP.snapshot_configured_keeper_names after);
  Sys.remove a;
  let removed = KTP.read_keeper_profile_snapshot ~base_path in
  check (list string) "next projection observes deletion" ["snapshot-b"]
    (KTP.snapshot_configured_keeper_names removed);
  match KTP.snapshot_profile_defaults removed "snapshot-a" with
  | Ok _ -> fail "deleted declaration must not load as empty defaults"
  | Error error ->
    check bool "deleted declaration is not found" true
      (error.kind = KTP.Declaration_not_found "snapshot-a")

let test_projection_profile_snapshot_error_parity () =
  with_profile_base @@ fun ~base_path ~config_dir:_ ~keepers_dir ->
  write_file (Filename.concat keepers_dir "malformed.toml") "[keeper]\ngoal = [\n";
  write_file (Filename.concat keepers_dir "uninstructed.toml") "[keeper]\nactivation_mode = \"autonomous\"\n";
  let snapshot = KTP.read_keeper_profile_snapshot ~base_path in
  List.iter (fun name ->
    match KTP.snapshot_profile_defaults snapshot name,
          KTP.load_keeper_profile_defaults_result_for_base_path ~base_path name with
    | Error captured, Error live -> check bool "same error kind/path/detail" true (captured = live)
    | _ -> fail "snapshot must preserve malformed and missing-instruction errors")
    ["malformed"; "uninstructed"];
  check (list string) "invalid declarations remain configured" ["malformed"; "uninstructed"]
    (KTP.snapshot_configured_keeper_names snapshot)

(* Proves F386 at the snapshot: a declaration whose keeper.name differs from
   its file name is refused under both names, so the roster -- which asks by
   keeper.name -- classifies it Declaration_invalid. On origin/main the
   keeper.name lookup missed the filename index and answered with empty
   defaults, and the roster called the declaration fine. *)
let test_projection_profile_snapshot_refuses_name_mismatch () =
  with_profile_base @@ fun ~base_path ~config_dir:_ ~keepers_dir ->
  let path = Filename.concat keepers_dir "file-key.toml" in
  write_file path
    "[keeper]\nname = \"declared-key\"\ninstructions = \"Answer the question.\"\nactivation_mode = \"manual\"\n";
  let snapshot = KTP.read_keeper_profile_snapshot ~base_path in
  check (list string) "discovery uses declared name" ["declared-key"]
    (KTP.snapshot_configured_keeper_names snapshot);
  List.iter (fun name ->
    match KTP.snapshot_profile_defaults snapshot name with
    | Ok _ -> failf "mismatched declaration loaded under %s" name
    | Error error ->
      check bool "mismatch is an invalid name" true (error.kind = KTP.Invalid_name);
      check string "mismatch names the file" path error.failing_path;
      check bool "detail names both spellings" true
        (String_util.contains_substring error.detail "declared-key"
         && String_util.contains_substring error.detail "file-key"))
    ["file-key"; "declared-key"];
  (match KTP.snapshot_profile_defaults snapshot "file-key",
         KTP.load_keeper_profile_defaults_result_for_base_path ~base_path "file-key" with
   | Error captured, Error live ->
     check bool "per-file load refuses mismatched file with identical error" true
       (captured = live)
   | _ -> fail "per-file loader must refuse a declaration whose keeper.name differs from its file name");
  (match KTP.keeper_toml_config_errors_in_dir_result keepers_dir with
   | Ok [ row ] ->
     check string "config error row names the file stem" "file-key" row.KTP.keeper_name;
     check bool "config error row kind is Invalid_name" true (row.KTP.kind = KTP.Invalid_name);
     check string "config error row failing path" path row.KTP.failing_path
   | Ok rows -> failf "expected one config error row, got %d" (List.length rows)
   | Error _ -> fail "expected config errors scan to succeed");
  match Masc.Keeper_declared_roster.missing ~base_path ~persisted_names:[] with
  | [ row ] ->
    check string "roster row carries the declared name" "declared-key"
      row.Masc.Keeper_declared_roster.name;
    check bool "roster classifies the mismatch as invalid" true
      (List.mem Masc.Keeper_declared_roster.Declaration_invalid
         row.Masc.Keeper_declared_roster.requirements)
  | rows -> failf "expected one roster row, got %d" (List.length rows)

(* Proves F386 at the snapshot: asking a snapshot for a basename it holds no
   declaration for is [Declaration_not_found] naming the expected path, and
   the live loader says the same. On origin/main the snapshot answered with
   empty defaults. *)
let test_projection_profile_snapshot_missing_name_is_not_found () =
  with_profile_base @@ fun ~base_path ~config_dir:_ ~keepers_dir ->
  write_file (Filename.concat keepers_dir "present.toml")
    "[keeper]\ninstructions = \"Answer the question.\"\n";
  let snapshot = KTP.read_keeper_profile_snapshot ~base_path in
  ignore (snapshot_defaults_exn snapshot "present");
  match KTP.snapshot_profile_defaults snapshot "absent" with
  | Ok _ -> fail "snapshot answered a missing basename with defaults"
  | Error error ->
    check bool "kind names the keeper" true
      (error.kind = KTP.Declaration_not_found "absent");
    check string "failing path is the expected declaration"
      (Filename.concat keepers_dir "absent.toml") error.failing_path;
    (match
       KTP.load_keeper_profile_defaults_result_for_base_path ~base_path "absent"
     with
     | Ok _ -> fail "live load answered a missing declaration with defaults"
     | Error live -> check bool "snapshot and live agree" true (error = live))

let test_projection_profile_snapshot_fleet_wiring () =
  with_profile_base @@ fun ~base_path ~config_dir:_ ~keepers_dir ->
  let path = Filename.concat keepers_dir "snapshot-fleet.toml" in
  write_file path "[keeper]\ninstructions = \"Answer the question.\"\nactivation_mode = \"autonomous\"\n";
  let config = Masc.Workspace.default_config base_path in
  let profile_snapshot = KTP.read_keeper_profile_snapshot ~base_path in
  Sys.remove path;
  let captured = Server_routes_http_runtime_fleet_scan.keeper_fleet_meta_scan
      (Server_routes_http_runtime_fleet_scan.read_keeper_metas ~profile_snapshot config) in
  check (list string) "fleet uses captured lookup without reopening removed file"
    ["snapshot-fleet"] captured.bootable_names;
  let next = KTP.read_keeper_profile_snapshot ~base_path in
  let refreshed = Server_routes_http_runtime_fleet_scan.keeper_fleet_meta_scan
      (Server_routes_http_runtime_fleet_scan.read_keeper_metas ~profile_snapshot:next config) in
  check (list string) "next fleet projection sees removal" [] refreshed.bootable_names

(* The light dashboard shell captures a profile snapshot on every 2-second
   tick (#44549). Exact bytes preserve parse reuse while allowing edits and
   permission changes with identical metadata. Set mtimes explicitly so these
   cases do not depend on the file system's clock resolution. *)
let set_mtime path seconds = Unix.utimes path seconds seconds

let declaration_with_instructions text =
  Printf.sprintf "[keeper]\ninstructions = %S\n" text

let test_projection_profile_snapshot_cancellation ~during ~expected_reads () =
  with_profile_base @@ fun ~base_path ~config_dir:_ ~keepers_dir ->
  let first = Filename.concat keepers_dir "a.toml" in
  let second = Filename.concat keepers_dir "b.toml" in
  let original = declaration_with_instructions "original" in
  List.iter (fun path -> write_file path original) [first; second];
  let held = KTP.read_keeper_profile_snapshot ~base_path in
  write_file first (declaration_with_instructions "changed");
  let opened = Atomic.make [] in
  let entered, signal = Eio.Promise.create () in
  let release = Semaphore.Binary.make false in
  let after_read path =
    if Eio_guard.is_eio_fiber () then fail "profile read ran on the scheduler";
    let name = Filename.basename path in
    Atomic.set opened (name :: Atomic.get opened);
    if String.equal name during then (
      Eio.Promise.resolve signal ();
      Semaphore.Binary.acquire release)
  in
  let outcome =
    Eio_main.run (fun _ ->
      Eio.Switch.run (fun sw ->
        let context, bind = Eio.Promise.create () in
        let job = Eio.Fiber.fork_promise ~sw (fun () ->
          Eio.Cancel.sub (fun cc ->
            Eio.Promise.resolve bind cc;
            KTP.For_testing.read_keeper_profile_snapshot ~after_read ~base_path))
        in
        let cc = Eio.Promise.await context in
        Eio.Fiber.first
          (fun () -> Eio.Promise.await entered)
          (fun () ->
            match Eio.Promise.await job with
            | Error error -> raise error
            | Ok _ -> fail "capture finished before the selected file was read");
        Fun.protect ~finally:(fun () -> Semaphore.Binary.release release)
          (fun () -> Eio.Cancel.cancel cc Exit);
        Eio.Promise.await job))
  in
  (match outcome with
   | Error (Eio.Cancel.Cancelled Exit) -> ()
   | Error error -> raise error
   | Ok _ -> fail "cancelled capture returned a snapshot");
  check (list string) "files opened before cancellation" expected_reads
    (List.rev (Atomic.get opened));
  write_file first original;
  check bool "cancelled capture kept the previous snapshot" true
    (held == KTP.read_keeper_profile_snapshot ~base_path)

let test_projection_profile_snapshot_reuses_unchanged_capture () =
  with_profile_base @@ fun ~base_path ~config_dir:_ ~keepers_dir ->
  write_file (Filename.concat keepers_dir "held-a.toml")
    (declaration_with_instructions "Answer the question.");
  write_file (Filename.concat keepers_dir "held-b.toml") "[keeper]\ngoal = [\n";
  let first = KTP.read_keeper_profile_snapshot ~base_path in
  let second = KTP.read_keeper_profile_snapshot ~base_path in
  check bool "unchanged files return the held capture" true (first == second);
  check bool "held declaration is the parsed value itself" true
    (snapshot_defaults_exn first "held-a" == snapshot_defaults_exn second "held-a");
  match KTP.snapshot_profile_defaults second "held-b" with
  | Ok _ -> fail "held capture must keep the parse error"
  | Error error -> check bool "held error keeps its kind" true (error.kind = KTP.Parse_error)

let test_projection_profile_snapshot_sees_same_size_edit () =
  with_profile_base @@ fun ~base_path ~config_dir:_ ~keepers_dir ->
  let path = Filename.concat keepers_dir "edited.toml" in
  write_file path (declaration_with_instructions "first answer");
  set_mtime path 1_000_000.0;
  let before = KTP.read_keeper_profile_snapshot ~base_path in
  write_file path (declaration_with_instructions "later answer");
  set_mtime path 1_000_000.0;
  let after = KTP.read_keeper_profile_snapshot ~base_path in
  check (option string) "next capture reads the edited bytes" (Some "later answer")
    (snapshot_defaults_exn after "edited").instructions;
  check (option string) "earlier capture keeps what it read" (Some "first answer")
    (snapshot_defaults_exn before "edited").instructions

let test_projection_profile_snapshot_sees_atomic_replacement () =
  with_profile_base @@ fun ~base_path ~config_dir:_ ~keepers_dir ->
  let path = Filename.concat keepers_dir "replaced.toml" in
  write_file path (declaration_with_instructions "first answer");
  set_mtime path 1_000_000.0;
  let before = KTP.read_keeper_profile_snapshot ~base_path in
  let replacement = path ^ ".replacement" in
  write_file replacement (declaration_with_instructions "later answer");
  set_mtime replacement 1_000_000.0;
  Unix.rename replacement path;
  let after = KTP.read_keeper_profile_snapshot ~base_path in
  check (option string) "same metadata replacement supplies the next capture" (Some "later answer")
    (snapshot_defaults_exn after "replaced").instructions;
  check (option string) "replacement cannot change an earlier capture" (Some "first answer")
    (snapshot_defaults_exn before "replaced").instructions

let test_profile_discovery_consumes_captured_bytes () =
  with_profile_base @@ fun ~base_path:_ ~config_dir:_ ~keepers_dir ->
  let path = Filename.concat keepers_dir "captured.toml" in
  write_file path (declaration_with_instructions "first answer");
  let captured = Masc.Keeper_types_profile_toml.read_keeper_toml_content path in
  write_file path (declaration_with_instructions "later answer");
  (match Masc.Keeper_types_profile_toml.inspect_keeper_toml path with
   | Error _ -> fail "new live declaration must load"
   | Ok (_, defaults) ->
     check (option string) "warm the newer live bytes" (Some "later answer") defaults.instructions);
  (match Masc.Keeper_types_profile_toml.discover_keeper_toml_read ~path captured with
   | KTP.Invalid _ -> fail "captured declaration must load"
   | KTP.Loaded { defaults; _ } ->
     check (option string) "discovery uses captured bytes despite newer cached bytes"
       (Some "first answer") defaults.instructions);
  match Masc.Keeper_types_profile_toml.inspect_keeper_toml path with
  | Error _ -> fail "later path read must still load"
  | Ok (_, defaults) ->
    check (option string) "live read rejects an older captured cache entry"
      (Some "later answer") defaults.instructions

let test_captured_profile_cache_keeps_path_identity () =
  with_profile_base @@ fun ~base_path:_ ~config_dir:_ ~keepers_dir ->
  let first = Filename.concat keepers_dir "first-path.toml" in
  let second = Filename.concat keepers_dir "second-path.toml" in
  let content = declaration_with_instructions "Answer the question." in
  (match Masc.Keeper_types_profile_toml.inspect_keeper_toml_content ~path:first content with
   | Error _ -> fail "first captured declaration must load without a file"
   | Ok (name, _) -> check string "first fallback name" "first-path" name);
  match Masc.Keeper_types_profile_toml.discover_keeper_toml_read ~path:second (Ok content) with
  | KTP.Invalid _ -> fail "second captured declaration must load without a file"
  | KTP.Loaded { keeper_name; defaults } ->
    check string "same bytes keep the second path's name" "second-path" keeper_name;
    check (option string) "same bytes keep the second source path" (Some second) defaults.manifest_path

let test_captured_profile_error_does_not_use_cached_success () =
  with_profile_base @@ fun ~base_path:_ ~config_dir:_ ~keepers_dir ->
  let path = Filename.concat keepers_dir "refused.toml" in
  let content = declaration_with_instructions "Answer the question." in
  (match Masc.Keeper_types_profile_toml.inspect_keeper_toml_content ~path content with
   | Ok _ -> ()
   | Error _ -> fail "warm captured declaration must load");
  let error : KTP.keeper_toml_load_error =
    { keeper_path = path; failing_path = path; kind = KTP.Read_error; detail = "captured read refused" }
  in
  (match Masc.Keeper_types_profile_toml.discover_keeper_toml_read ~path (Error error) with
   | KTP.Loaded _ -> fail "captured read failure must not use an earlier successful parse"
   | KTP.Invalid { keeper_name; error = observed } ->
     check string "read failure keeps the file name" "refused" keeper_name;
     check bool "read failure is preserved exactly" true (observed = error));
  (match Masc.Keeper_types_profile_toml.discover_keeper_toml_read
           ~path (Ok "[keeper]\ninstructions = [\n") with
   | KTP.Loaded _ -> fail "invalid captured bytes must not use an earlier successful parse"
   | KTP.Invalid { error; _ } ->
     check bool "invalid captured bytes retain Parse_error" true (error.kind = KTP.Parse_error));
  match Masc.Keeper_types_profile_toml.discover_keeper_toml_read ~path (Ok content) with
  | KTP.Invalid _ -> fail "a read or parse error must not poison later valid bytes"
  | KTP.Loaded { defaults; _ } ->
    check (option string) "valid captured bytes remain usable" (Some "Answer the question.") defaults.instructions

let test_projection_profile_snapshot_sees_listing_changes () =
  with_profile_base @@ fun ~base_path ~config_dir:_ ~keepers_dir ->
  let a = Filename.concat keepers_dir "listed-a.toml" in
  let b = Filename.concat keepers_dir "listed-b.toml" in
  let declaration = declaration_with_instructions "Answer the question." in
  write_file a declaration;
  set_mtime a 1_000_000.0;
  ignore (snapshot_defaults_exn (KTP.read_keeper_profile_snapshot ~base_path) "listed-a");
  (* The added file has the same size and mtime as the held one: only the
     listing differs. *)
  write_file b declaration;
  set_mtime b 1_000_000.0;
  let added = KTP.read_keeper_profile_snapshot ~base_path in
  check (list string) "next capture sees the added file" [ "listed-a"; "listed-b" ]
    (KTP.snapshot_configured_keeper_names added);
  ignore (snapshot_defaults_exn added "listed-b");
  Sys.remove a;
  let removed = KTP.read_keeper_profile_snapshot ~base_path in
  check (list string) "next capture sees the removal" [ "listed-b" ]
    (KTP.snapshot_configured_keeper_names removed);
  match KTP.snapshot_profile_defaults removed "listed-a" with
  | Ok _ -> fail "removed declaration must not come back from the held capture"
  | Error error ->
    check bool "removed declaration is not found" true
      (error.kind = KTP.Declaration_not_found "listed-a")

let test_projection_profile_snapshot_unreadable_file_is_not_held_success () =
  with_profile_base @@ fun ~base_path ~config_dir:_ ~keepers_dir ->
  let path = Filename.concat keepers_dir "blocked.toml" in
  let declaration = declaration_with_instructions "Answer the question." in
  write_file path declaration;
  ignore (snapshot_defaults_exn (KTP.read_keeper_profile_snapshot ~base_path) "blocked");
  (* A directory under the declaration's name is listed but cannot be read
     as a file, for any user. *)
  Sys.remove path;
  Unix.mkdir path 0o755;
  let blocked = KTP.read_keeper_profile_snapshot ~base_path in
  let live_error =
    match KTP.discover_keepers_toml keepers_dir with
    | [ KTP.Invalid { error; _ } ] -> error
    | _ -> fail "uncached discovery must refuse the unreadable declaration"
  in
  (match KTP.snapshot_profile_defaults blocked "blocked" with
   | Ok _ -> fail "unreadable declaration must not load from the held capture"
   | Error captured ->
     check bool "unreadable declaration is a read error" true
       (captured.kind = KTP.Read_error);
     check bool "same error as an uncached discovery" true (captured = live_error));
  Unix.rmdir path;
  write_file path declaration;
  ignore (snapshot_defaults_exn (KTP.read_keeper_profile_snapshot ~base_path) "blocked")

let test_projection_profile_snapshot_drops_held_capture_on_invalidate () =
  with_profile_base @@ fun ~base_path ~config_dir:_ ~keepers_dir ->
  let path = Filename.concat keepers_dir "rewritten.toml" in
  write_file path (declaration_with_instructions "first answer");
  set_mtime path 1_000_000.0;
  ignore (KTP.read_keeper_profile_snapshot ~base_path);
  (* A rewrite within the mtime resolution keeps the same size and mtime; the
     in-process writers call the invalidation after they publish a
     declaration. *)
  write_file path (declaration_with_instructions "later answer");
  set_mtime path 1_000_000.0;
  KTP.invalidate_keeper_profile_snapshots ();
  check (option string) "capture after invalidation reads the new bytes"
    (Some "later answer")
    (snapshot_defaults_exn (KTP.read_keeper_profile_snapshot ~base_path) "rewritten")
      .instructions

(* A read failure is an I/O event, not a function of the file's bytes, so it
   must be retried on every capture. chmod changes neither mtime nor size;
   capture must recheck readability even when metadata matches. Root reads
   through mode 000. *)
let with_unreadable path f =
  Unix.chmod path 0o000;
  Fun.protect ~finally:(fun () -> Unix.chmod path 0o644) f

let check_same_file_metadata path ~mtime ~size =
  let stats = Unix.stat path in
  check (float 0.0) "mode change keeps mtime" mtime stats.Unix.st_mtime;
  check int "mode change keeps size" size stats.Unix.st_size

let test_projection_profile_snapshot_read_failure_is_not_held () =
  if Unix.geteuid () = 0 then skip ();
  with_profile_base @@ fun ~base_path ~config_dir:_ ~keepers_dir ->
  let path = Filename.concat keepers_dir "flaky.toml" in
  write_file path (declaration_with_instructions "Answer the question.");
  set_mtime path 1_000_000.0;
  let size = (Unix.stat path).Unix.st_size in
  let failed =
    with_unreadable path (fun () -> KTP.read_keeper_profile_snapshot ~base_path)
  in
  (match KTP.snapshot_profile_defaults failed "flaky" with
   | Ok _ -> fail "a declaration that cannot be read must not load"
   | Error error ->
     check bool "read failure is a read error" true (error.kind = KTP.Read_error));
  check_same_file_metadata path ~mtime:1_000_000.0 ~size;
  ignore (snapshot_defaults_exn (KTP.read_keeper_profile_snapshot ~base_path) "flaky")

let test_projection_profile_snapshot_rechecks_held_readability () =
  if Unix.geteuid () = 0 then skip ();
  with_profile_base @@ fun ~base_path ~config_dir:_ ~keepers_dir ->
  let path = Filename.concat keepers_dir "readable.toml" in
  write_file path (declaration_with_instructions "Answer the question.");
  set_mtime path 1_000_000.0;
  let size = (Unix.stat path).Unix.st_size in
  ignore (snapshot_defaults_exn (KTP.read_keeper_profile_snapshot ~base_path) "readable");
  let failed = with_unreadable path (fun () -> KTP.read_keeper_profile_snapshot ~base_path) in
  (match KTP.snapshot_profile_defaults failed "readable" with
   | Ok _ -> fail "a held success cannot hide a new read failure"
   | Error error -> check bool "current readability is authoritative" true (error.kind = KTP.Read_error));
  check_same_file_metadata path ~mtime:1_000_000.0 ~size;
  ignore (snapshot_defaults_exn (KTP.read_keeper_profile_snapshot ~base_path) "readable")

(* The declaration of a person's Keeper is reviewed as bytes here, through the
   loader the engine itself uses, so a value the loader refuses cannot reach a
   person's [keepers/<engine_name>.toml] from a hand-written fixture that
   happened to agree with the renderer. *)
let test_person_keeper_declaration_loads () =
  let path = "kp-person-declaration.toml" in
  let content = Masc.Person_keeper_declaration.content () in
  match Masc.Keeper_types_profile_toml.inspect_keeper_toml_content ~path content with
  | Error error ->
    fail
      ("the declaration of a person's Keeper does not load: "
       ^ Masc.Keeper_types_profile_toml.keeper_toml_load_error_to_string error)
  | Ok (name, (defaults : KTP.keeper_profile_defaults)) ->
    check string "the loader takes the name from the file name" "kp-person-declaration" name;
    check
      (option string)
      "the person's Keeper runs when the person writes to it"
      (Some "on_demand")
      (Option.map Masc.Keeper_activation_mode.to_string defaults.activation_mode);
    check (option bool) "the person's Keeper has no MASC tool" (Some false) defaults.masc_tools_enabled;
    check
      (option string)
      "the sandbox profile is the shipped default"
      (Some "docker")
      (Option.map Masc.Keeper_types_profile.sandbox_profile_to_string defaults.sandbox_profile);
    check
      (option string)
      "the network mode is the shipped default"
      (Some "inherit")
      (Option.map Masc.Keeper_types_profile.network_mode_to_string defaults.network_mode);
    check
      bool
      "the instructions are not blank"
      true
      (match defaults.instructions with
       | Some text -> String.trim text <> ""
       | None -> false)
;;

(* The writer is the request path that creates a person's Keeper: it knows a
   [base_path] and nothing else. The cases below are the promises the caller
   relies on — one write, a retry that answers the same thing, a different
   declaration that is refused rather than replaced, and bytes the loader would
   refuse that never reach the disk. *)
let test_person_keeper_declaration_write_creates_and_reads_back () =
  with_profile_base @@ fun ~base_path ~config_dir:_ ~keepers_dir:_ ->
  let content = Masc.Person_keeper_declaration.content () in
  (match
     Masc.Person_keeper_declaration.commit
       ~base_path
       ~engine_name:"kp-created"
       ~content
       ~replace:false
   with
   | Ok Masc.Person_keeper_declaration.Created -> ()
   | Ok Masc.Person_keeper_declaration.Already_present ->
     fail "a fresh base path cannot already hold the declaration"
   | Ok Masc.Person_keeper_declaration.Replaced ->
     fail "a fresh base path has nothing to replace"
   | Error error -> fail (Masc.Person_keeper_declaration.error_message error));
  let path =
    match Masc.Person_keeper_declaration.path_for ~base_path ~engine_name:"kp-created" with
    | Ok path -> path
    | Error error -> fail (Masc.Person_keeper_declaration.error_message error)
  in
  check string "the bytes on disk are the bytes asked for" content (Fs_compat.load_file path);
  (match Masc.Keeper_types_profile_toml.inspect_keeper_toml path with
   | Error error ->
     fail
       ("the written declaration does not load: "
        ^ Masc.Keeper_types_profile_toml.keeper_toml_load_error_to_string error)
   | Ok (name, _) -> check string "the file name is the engine name" "kp-created" name)
;;

let test_person_keeper_declaration_write_retry_is_the_same_answer () =
  with_profile_base @@ fun ~base_path ~config_dir:_ ~keepers_dir:_ ->
  let content = Masc.Person_keeper_declaration.content () in
  let commit () =
    Masc.Person_keeper_declaration.commit
      ~base_path
      ~engine_name:"kp-retried"
      ~content
      ~replace:false
  in
  (match commit () with
   | Ok Masc.Person_keeper_declaration.Created -> ()
   | Ok _ -> fail "the first write has to create the declaration"
   | Error error -> fail (Masc.Person_keeper_declaration.error_message error));
  let path =
    match Masc.Person_keeper_declaration.path_for ~base_path ~engine_name:"kp-retried" with
    | Ok path -> path
    | Error error -> fail (Masc.Person_keeper_declaration.error_message error)
  in
  let before = Fs_compat.load_file path in
  (match commit () with
   | Ok Masc.Person_keeper_declaration.Already_present -> ()
   | Ok _ -> fail "a retry of the same creation request has to answer Already_present"
   | Error error -> fail (Masc.Person_keeper_declaration.error_message error));
  check string "a retry does not rewrite the file" before (Fs_compat.load_file path)
;;

let test_person_keeper_declaration_write_refuses_a_different_declaration () =
  with_profile_base @@ fun ~base_path ~config_dir:_ ~keepers_dir:_ ->
  let content = Masc.Person_keeper_declaration.content () in
  (match
     Masc.Person_keeper_declaration.commit
       ~base_path
       ~engine_name:"kp-refused"
       ~content
       ~replace:false
   with
   | Ok Masc.Person_keeper_declaration.Created -> ()
   | Ok _ -> fail "the first write has to create the declaration"
   | Error error -> fail (Masc.Person_keeper_declaration.error_message error));
  let edited = content ^ "\n# an operator edit\n" in
  (match
     Masc.Person_keeper_declaration.commit
       ~base_path
       ~engine_name:"kp-refused"
       ~content:edited
       ~replace:false
   with
   | Error (Masc.Person_keeper_declaration.Different_declaration_present _) -> ()
   | Ok _ -> fail "a different declaration must not be replaced without the option"
   | Error error -> fail ("expected a refusal, got: " ^ Masc.Person_keeper_declaration.error_message error));
  let path =
    match Masc.Person_keeper_declaration.path_for ~base_path ~engine_name:"kp-refused" with
    | Ok path -> path
    | Error error -> fail (Masc.Person_keeper_declaration.error_message error)
  in
  check string "the refused write left the bytes alone" content (Fs_compat.load_file path);
  (match
     Masc.Person_keeper_declaration.commit
       ~base_path
       ~engine_name:"kp-refused"
       ~content:edited
       ~replace:true
   with
   | Ok Masc.Person_keeper_declaration.Replaced -> ()
   | Ok _ -> fail "an explicit replace has to report Replaced"
   | Error error -> fail (Masc.Person_keeper_declaration.error_message error));
  check string "an explicit replace writes the new bytes" edited (Fs_compat.load_file path)
;;

let test_person_keeper_declaration_write_refuses_a_name_that_is_not_a_component () =
  with_profile_base @@ fun ~base_path ~config_dir:_ ~keepers_dir:_ ->
  let content = Masc.Person_keeper_declaration.content () in
  List.iter
    (fun name ->
       match
         Masc.Person_keeper_declaration.commit ~base_path ~engine_name:name ~content ~replace:false
       with
       | Error (Masc.Person_keeper_declaration.Name_not_a_file_component refused) ->
         check string "the refused name is the one asked for" name refused
       | Ok _ -> failf "%S must not name a file" name
       | Error error -> fail (Masc.Person_keeper_declaration.error_message error))
    [ "../escaped"; "nested/name"; ".."; "."; "" ]
;;

let test_person_keeper_declaration_write_refuses_bytes_the_loader_refuses () =
  with_profile_base @@ fun ~base_path ~config_dir:_ ~keepers_dir:_ ->
  let refusing = "[keeper]\nname = \"another\"\n" in
  (match
     Masc.Person_keeper_declaration.commit
       ~base_path
       ~engine_name:"kp-unloadable"
       ~content:refusing
       ~replace:false
   with
   | Error (Masc.Person_keeper_declaration.Declaration_refused _) -> ()
   | Ok _ -> fail "a declaration the loader refuses must not be written"
   | Error error -> fail ("expected a refusal, got: " ^ Masc.Person_keeper_declaration.error_message error));
  let path =
    match Masc.Person_keeper_declaration.path_for ~base_path ~engine_name:"kp-unloadable" with
    | Ok path -> path
    | Error error -> fail (Masc.Person_keeper_declaration.error_message error)
  in
  check bool "nothing reached the disk" true (not (Sys.file_exists path))
;;

let () =
  run "Keeper TOML Loader"
    [
      ( "parser",
        [
          test_case "empty" `Quick test_parse_empty;
          test_case "comments and blanks" `Quick test_parse_comments_and_blanks;
          test_case "string value" `Quick test_parse_string_value;
          test_case "string escapes" `Quick test_parse_string_escapes;
          test_case "literal string" `Quick test_parse_literal_string;
          test_case "unicode and control escapes" `Quick
            test_parse_unicode_and_control_escapes;
          test_case "quoted and dotted keys do not collide" `Quick
            test_parse_quoted_and_dotted_keys_do_not_collide;
          test_case "int value" `Quick test_parse_int_value;
          test_case "negative int" `Quick test_parse_negative_int;
          test_case "float value" `Quick test_parse_float_value;
          test_case "bool values" `Quick test_parse_bool_values;
          test_case "string array" `Quick test_parse_string_array;
          test_case "string array escaped quotes" `Quick
            test_parse_string_array_escaped_quotes;
          test_case "empty array" `Quick test_parse_empty_array;
          test_case "general array" `Quick test_parse_general_array;
          test_case "inline table" `Quick test_parse_inline_table;
          test_case "datetime values" `Quick test_parse_datetime_values;
          test_case "table array" `Quick test_parse_table_array;
          test_case "table" `Quick test_parse_table;
          test_case "inline comment" `Quick test_parse_inline_comment;
          test_case "multiline basic string" `Quick test_parse_multiline_basic_string;
          test_case "multiline single line" `Quick test_parse_multiline_single_line;
          test_case "multiline empty" `Quick test_parse_multiline_empty;
          test_case "multiline unterminated" `Quick test_parse_multiline_unterminated;
          test_case "multiline with escapes" `Quick test_parse_multiline_with_escapes;
          test_case "multiline with values after" `Quick test_parse_multiline_with_values_after;
          test_case "multiline preserves leading spaces" `Quick
            test_parse_multiline_preserves_leading_spaces;
          test_case "multiline allows escaped triple quotes" `Quick
            test_parse_multiline_allows_escaped_triple_quotes;
          test_case "multiline rejects trailing garbage" `Quick
            test_parse_multiline_rejects_trailing_garbage;
          test_case "multiline normalizes CRLF" `Quick
            test_parse_multiline_normalizes_crlf;
          test_case "multiline single trailing quote inline" `Quick
            test_parse_multiline_single_trailing_quote_inline;
          test_case "multiline double trailing quote inline" `Quick
            test_parse_multiline_double_trailing_quote_inline;
          test_case "multiline trailing quote on close line" `Quick
            test_parse_multiline_trailing_quote_on_close_line;
          test_case "multiline line-ending backslash" `Quick
            test_parse_multiline_line_ending_backslash;
          test_case "error: unterminated table" `Quick test_parse_error_unterminated_table;
          test_case "error: no equals" `Quick test_parse_error_no_equals;
          test_case "multiline array" `Quick test_parse_multiline_array;
          test_case "multiline array no trailing comma" `Quick
            test_parse_multiline_array_no_trailing_comma;
          test_case "multiline array with comments" `Quick
            test_parse_multiline_array_with_comments;
          test_case "multiline array empty" `Quick test_parse_multiline_array_empty;
          test_case "multiline array single element" `Quick
            test_parse_multiline_array_single_element;
          test_case "multiline array unterminated" `Quick
            test_parse_multiline_array_unterminated;
          test_case "multiline array comment-only lines" `Quick
            test_parse_multiline_array_comment_only_lines;
          test_case "multiline array bracket in string" `Quick
            test_parse_multiline_array_bracket_in_string;
        ] );
      ( "profile_defaults",
        [
          test_case "rejects unknown key" `Quick
            test_profile_rejects_unknown_key;
          test_case "unknown-key error names the accepted keys" `Quick
            test_unknown_key_error_names_the_accepted_keys;
          test_case "parses tools.native postures" `Quick
            test_profile_parses_tools_native;
        Alcotest.test_case "a typo in [keeper.tools] fails the load" `Quick
            test_profile_rejects_a_typo_in_the_tools_table;
          test_case "absent tools.native is None" `Quick
            test_profile_absent_tools_native_is_none;
          test_case "parses voice_always_allow" `Quick
            test_profile_parses_voice_always_allow;
          test_case "parses tools.masc_enabled" `Quick
            test_profile_parses_tools_masc_enabled;
          test_case "parses meter" `Quick test_profile_parses_meter;
          test_case "rejects an invalid meter" `Quick test_profile_rejects_invalid_meter;
          test_case "rejects a wrong-typed meter" `Quick test_profile_rejects_a_wrong_typed_meter;
          test_case "rejects invalid tools.native" `Quick
            test_profile_rejects_invalid_tools_native;
          test_case "rejects unknown [keeper.tools] sibling" `Quick
            test_profile_rejects_unknown_tools_sibling_key;
          test_case "accepts inline tables for [keeper.tools] and [keeper.skills]" `Quick
            test_profile_accepts_inline_tables;
          test_case "activation modes" `Quick test_activation_modes;
          test_case "full" `Quick test_profile_full;
          test_case "rejects wrong known-field shape" `Quick
            test_profile_rejects_wrong_known_field_shape;
          test_case "rejects invalid max_context_override" `Quick
            test_profile_rejects_invalid_max_context_override;
        ] );
      ( "writer",
        [
          test_case "typed edits preserve unrelated fields" `Quick
            test_typed_keeper_toml_edits_preserve_unrelated_fields;
          test_case "rejects table assignment shapes" `Quick
            test_keeper_toml_writer_rejects_table_assignment_shapes;
          test_case "round-trips control escapes" `Quick
            test_keeper_toml_writer_round_trips_control_escapes;
          test_case "edits multiline assignments" `Quick
            test_keeper_toml_writer_edits_multiline_assignments;
        ] );
      ( "unknown_keys",
        [
          test_case "empty when all canonical" `Quick
            test_detect_unknown_keys_empty_when_all_canonical;
          test_case "flags provider_health table as unknown" `Quick
            test_detect_unknown_keys_flags_provider_health_table;
          test_case "agent_core_env keys not flagged as unknown" `Quick
            test_agent_core_env_not_flagged_as_unknown;
          test_case "load_keeper_toml rejects unknown keys" `Quick
            test_load_keeper_toml_rejects_unknown_keys;
          test_case "unknown-key scanner reports files" `Quick
            test_keeper_toml_unknown_keys_in_dir_reports_files;
          test_case "health JSON surfaces unknown keys" `Quick
            test_health_json_surfaces_keeper_toml_unknown_keys;
          test_case "health JSON surfaces typed config errors" `Quick
            test_health_json_surfaces_typed_keeper_config_error;
          test_case "health JSON build exposes runtime binary identity" `Quick
            test_health_json_build_exposes_runtime_binary_identity;
        ] );
      ( "agent_core_env",
        [
          test_case "parses allowed AGENT_CORE_* keys" `Quick
            test_agent_core_env_parses_allowed_keys;
          test_case "drops non-AGENT_CORE_* keys (ambient injection guard)" `Quick
            test_agent_core_env_drops_non_agent_core_prefix;
          test_case "empty when table absent" `Quick
            test_agent_core_env_absent_means_empty;
          test_case "coerces bool → \"1\"/\"0\" string" `Quick
            test_agent_core_env_coerces_bool_to_string;
        ] );
      ( "file_loading",
        [
          test_case "load from file" `Quick test_load_from_file;
          test_case "name from filename" `Quick test_load_name_from_filename;
          test_case "invalid name" `Quick test_load_invalid_name;
          test_case "invalid child blocks before dispatch" `Quick
            test_invalid_child_profile_fails_closed_before_dispatch;
          test_case "default source snapshot uses explicit base path" `Quick
            test_default_source_snapshot_uses_explicit_base_path;
          test_case "absent profile is Declaration_not_found" `Quick
            test_absent_profile_is_declaration_not_found;
          test_case "unnamed deny entry refuses the load" `Quick
            test_unknown_deny_tool_refuses_load;
          test_case "config directory probe is typed" `Quick
            test_keeper_config_directory_probe_is_typed;
          test_case "a person's Keeper declaration loads" `Quick
            test_person_keeper_declaration_loads;
          test_case "a person's Keeper declaration is written once" `Quick
            test_person_keeper_declaration_write_creates_and_reads_back;
          test_case "a creation retry answers the same thing" `Quick
            test_person_keeper_declaration_write_retry_is_the_same_answer;
          test_case "a different declaration is refused, an explicit replace is not" `Quick
            test_person_keeper_declaration_write_refuses_a_different_declaration;
          test_case "an engine name that is not a path component is refused" `Quick
            test_person_keeper_declaration_write_refuses_a_name_that_is_not_a_component;
          test_case "bytes the loader refuses never reach the disk" `Quick
            test_person_keeper_declaration_write_refuses_bytes_the_loader_refuses;
        ] );
      ( "discovery",
        [
          test_case "fleet projection shares captured declarations" `Quick test_projection_profile_snapshot_fleet_wiring;
          test_case "projection snapshot sees changes on next capture" `Quick test_projection_profile_snapshot_freshness;
          test_case "projection snapshot preserves profile errors" `Quick test_projection_profile_snapshot_error_parity;
          test_case "projection snapshot refuses a keeper.name/file mismatch" `Quick
            test_projection_profile_snapshot_refuses_name_mismatch;
          test_case "projection snapshot missing basename is Declaration_not_found" `Quick
            test_projection_profile_snapshot_missing_name_is_not_found;
          test_case "projection snapshot reuses an unchanged capture" `Quick
            test_projection_profile_snapshot_reuses_unchanged_capture;
          test_case "cancelling a capture stops before the next file" `Quick
            (test_projection_profile_snapshot_cancellation ~during:"a.toml" ~expected_reads:["a.toml"]);
          test_case "cancelling the last read keeps the previous snapshot" `Quick
            (test_projection_profile_snapshot_cancellation ~during:"b.toml" ~expected_reads:["a.toml"; "b.toml"]);
          test_case "projection snapshot sees a same-size edit" `Quick
            test_projection_profile_snapshot_sees_same_size_edit;
          test_case "projection snapshot sees same metadata atomic replacement" `Quick
            test_projection_profile_snapshot_sees_atomic_replacement;
          test_case "profile discovery parses the captured bytes" `Quick
            test_profile_discovery_consumes_captured_bytes;
          test_case "captured profile parsing keeps each source path" `Quick
            test_captured_profile_cache_keeps_path_identity;
          test_case "captured read and parse errors reject cached success" `Quick
            test_captured_profile_error_does_not_use_cached_success;
          test_case "held profile success does not hide unreadability" `Quick
            test_projection_profile_snapshot_rechecks_held_readability;
          test_case "projection snapshot sees added and removed files" `Quick
            test_projection_profile_snapshot_sees_listing_changes;
          test_case "projection snapshot does not hold success for an unreadable file" `Quick
            test_projection_profile_snapshot_unreadable_file_is_not_held_success;
          test_case "projection snapshot drops held captures on invalidate" `Quick
            test_projection_profile_snapshot_drops_held_capture_on_invalidate;
          test_case "projection snapshot does not hold a read failure" `Quick
            test_projection_profile_snapshot_read_failure_is_not_held;
          test_case "empty dir" `Quick test_discover_empty_dir;
          test_case "with files" `Quick test_discover_with_files;
          test_case "nonexistent dir" `Quick test_discover_nonexistent_dir;
          test_case "retains invalid files" `Quick
            test_discover_retains_invalid_files;
          test_case "each field kind rejects a wrong-typed value" `Quick
            test_each_keeper_field_kind_rejects_a_wrong_typed_value;
          test_case "Skill names preserve three-state selection" `Quick
            test_skill_names_preserve_absent_empty_and_exact_values;
          test_case "Board interests default off and are canonical" `Quick
            test_board_interests_default_off_and_canonical;
          test_case "tool deny parses absent, empty and exact values" `Quick
            test_tool_deny_parses_absent_empty_and_exact_values;
          test_case "materializable helper uses base path" `Quick
            test_profile_defaults_materializable_for_name_uses_base_path;
          test_case "every shipped keeper TOML loads" `Quick
            test_shipped_keeper_profiles_load;
          test_case "fresh-install roster does not autoboot" `Quick
            test_default_roster_does_not_autoboot;
          test_case "OCaml sources exclude concrete Keeper identities" `Quick
            test_ocaml_sources_exclude_declared_concrete_keeper_identities;
          test_case "string literal scanner skips comments and char literals" `Quick
            test_string_literals_of_ocaml_lexing;
        ] );
    ]
