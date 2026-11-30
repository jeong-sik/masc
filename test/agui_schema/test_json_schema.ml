open Agui_json_schema

let json text =
  match Json_value.parse text with
  | Ok value -> value
  | Error e -> Alcotest.fail (Json_value.parse_error_to_string e)

let document body = {|{"$schema": "https://json-schema.org/draft/2020-12/schema", |} ^ body ^ "}"

let compiled body =
  match Json_schema.compile (json (document body)) with
  | Ok schema -> schema
  | Error e -> Alcotest.fail (Json_schema.compile_error_to_string e)

let label (violation : Json_schema.violation) =
  let detail =
    match violation.kind with
    | Unevaluated_properties names | Additional_properties names -> "(" ^ String.concat "," names ^ ")"
    | Missing_required name -> "(" ^ name ^ ")"
    | One_of_mismatch matched -> "(" ^ string_of_int matched ^ ")"
    | Type_mismatch _ | Const_mismatch | Enum_mismatch | Below_minimum _ | Above_maximum _
    | Too_few_items _ | Pattern_mismatch _ | Not_matched | False_schema ->
      ""
  in
  Json_schema.kind_keyword violation.kind ^ detail ^ "@" ^ violation.at

let expect schema cases () =
  List.iter (fun (instance, expected) ->
    Alcotest.(check (list string)) instance expected
      (List.map label (Json_schema.validate schema (json instance))))
    cases

let integer_is_a_number_without_fraction =
  expect (compiled {|"type": "integer"|})
    [ ("13", []); ("13.0", []); ("13.25", [ "type@" ]); ("true", [ "type@" ]); ({|"13"|}, [ "type@" ]) ]

let bounds_compare_exactly =
  expect (compiled {|"type": "integer", "minimum": -9007199254740991, "maximum": 9007199254740991|})
    [ ("9007199254740991", []);
      ("9007199254740992", [ "maximum@" ]);
      ("-9007199254740992", [ "minimum@" ]);
      ("123456789012345678901234567890", [ "maximum@" ]) ]

let failing_all_of_branch_leaves_members_unevaluated =
  expect
    (compiled
       {|"$defs": {"Base": {"type": "object", "properties": {"a": {"type": "integer"}}}},
         "allOf": [{"$ref": "#/$defs/Base"}],
         "properties": {"b": {"type": "string"}},
         "unevaluatedProperties": false|})
    [ ({|{"a": 1, "b": "x"}|}, []);
      ({|{"a": 1, "b": "x", "c": 0}|}, [ "unevaluatedProperties(c)@" ]);
      ({|{"a": 1.5, "b": "x"}|}, [ "type@/a"; "unevaluatedProperties(a)@" ]) ]

let additional_properties_true_evaluates_the_rest =
  expect
    (compiled {|"properties": {"a": {}}, "additionalProperties": true, "unevaluatedProperties": false|})
    [ ({|{"a": 1, "z": 2}|}, []) ]

let one_of_needs_exactly_one =
  expect (compiled {|"oneOf": [{"type": "integer"}, {"type": "number"}]|})
    [ ("1.5", []); ("1", [ "oneOf(2)@" ]); ({|"s"|}, [ "oneOf(0)@" ]) ]

let not_inverts = expect (compiled {|"not": {"type": "null"}|}) [ ("null", [ "not@" ]); ("1", []) ]

let const_and_enum_use_json_equality =
  expect (compiled {|"const": {"a": [1, true], "b": null}|})
    [ ({|{"b": null, "a": [1.0, true]}|}, []); ({|{"a": [1, 1], "b": null}|}, [ "const@" ]) ]

let a_boolean_is_not_a_number = expect (compiled {|"enum": [1, "x"]|}) [ ("true", [ "enum@" ]); ("1.0", []) ]

let required_reports_each_missing_member =
  expect (compiled {|"required": ["x", "y"]|})
    [ ("{}", [ "required(x)@"; "required(y)@" ]); ("1", []) ]

let pattern_searches_the_string =
  expect (compiled {|"pattern": "^(/([^/~]|~[01])*)*$"|})
    [ ({|"/a/b~0c"|}, []); ({|""|}, []); ({|"/한글"|}, []); ({|"/a~2"|}, [ "pattern@" ]); ("1", []) ]

let items_and_min_items =
  expect (compiled {|"type": "array", "minItems": 1, "items": {"type": "string"}|})
    [ ("[]", [ "minItems@" ]); ({|["a", 1]|}, [ "type@/1" ]) ]

let pointers_escape_member_names =
  expect (compiled {|"properties": {"a/b~c": {"type": "string"}}|}) [ ({|{"a/b~c": 1}|}, [ "type@/a~1b~0c" ]) ]

let false_schema_rejects = expect (compiled {|"properties": {"a": false}|}) [ ({|{"a": 1}|}, [ "false@/a" ]) ]

(* A oneOf that passes keeps only its validating branch's members. *)
let passing_one_of_drops_the_failing_branch =
  expect
    (compiled
       {|"oneOf": [{"properties": {"a": {"type": "string"}}, "required": ["a"]},
                   {"properties": {"b": {"type": "integer"}}, "required": ["b"]}],
         "unevaluatedProperties": false|})
    [ ({|{"b": 1}|}, []); ({|{"a": 1, "b": 1}|}, [ "unevaluatedProperties(a)@" ]) ]

let not_adds_no_members =
  expect (compiled {|"not": {"not": {"properties": {"a": {}}}}, "unevaluatedProperties": false|})
    [ ({|{"a": 1}|}, [ "unevaluatedProperties(a)@" ]); ("{}", []) ]

let ref_applies_beside_its_siblings =
  expect
    (compiled
       {|"$defs": {"A": {"properties": {"a": {"type": "integer"}}}},
         "$ref": "#/$defs/A", "required": ["a"], "unevaluatedProperties": false|})
    [ ({|{"a": 1}|}, []); ({|{"a": "x"}|}, [ "type@/a"; "unevaluatedProperties(a)@" ]); ("{}", [ "required(a)@" ]) ]

let additional_properties_schema_rejects =
  expect (compiled {|"properties": {"a": {}}, "additionalProperties": {"type": "string"}|})
    [ ({|{"a": 1, "b": "x"}|}, []); ({|{"a": 1, "b": 2, "c": 3}|}, [ "additionalProperties(b,c)@" ]) ]

let numbers_compare_across_forms =
  expect (compiled {|"enum": [1, 100, 12345678901234567890123], "minimum": -1e300|})
    [ ("1.0", []); ("1e2", []); ("-0.0", [ "enum@" ]); ("12345678901234567890123", []);
      ("12345678901234567890124", [ "enum@" ]); ("-1e301", [ "enum@"; "minimum@" ]) ]

let fractions_order_against_integers =
  expect (compiled {|"minimum": -2.5, "maximum": 4611686018427387904|})
    [ ("-2.5", []); ("-3", [ "minimum@" ]); ("-2", []); ("4611686018427387904", []);
      ("4611686018427387905", [ "maximum@" ]); ("4611686018427387903.5", []); ("1e19", [ "maximum@" ]) ]

let patterns_match_code_points =
  expect (compiled {|"pattern": "^[^a]{2}$|^x.y$|^\\/-[\\--z]$"|})
    [ ({|"ê한"|}, []); ({|"ab"|}, [ "pattern@" ]); ({|"x한y"|}, []); ({|"x\ny"|}, [ "pattern@" ]); ({|"x\u2028y"|}, [ "pattern@" ]);
      ({|"/-q"|}, []); ({|"/-!"|}, [ "pattern@" ]) ]

let refuses text expected () =
  match Json_schema.compile (json text) with
  | Ok _ -> Alcotest.fail "compiled"
  | Error { at; problem } ->
    Alcotest.(check (pair string string)) text expected
      (at, Json_schema.compile_error_to_string { at; problem })

let refusals =
  [ (document {|"anyOf": [true]|}, ("/anyOf", {|schema "/anyOf": keyword "anyOf" is not supported|}));
    ( document {|"$ref": "#/$defs/Missing"|},
      ("/$ref", {|schema "/$ref": $ref names "Missing", which $defs does not define|}) );
    ( document {|"$ref": "other.json#/$defs/A"|},
      ("/$ref", {|schema "/$ref": $ref "other.json#/$defs/A" is not #/$defs/<name>|}) );
    ( document {|"properties": {"a": {"$defs": {}}}|},
      ("/properties/a/$defs", {|schema "/properties/a/$defs": keyword "$defs" is not supported|}) );
    ({|{"type": "string"}|}, ("", {|schema "": the root has no $schema|}));
    ( {|{"$schema": "http://json-schema.org/draft-07/schema#"}|},
      ( "/$schema",
        {|schema "/$schema": $schema "http://json-schema.org/draft-07/schema#" is not https://json-schema.org/draft/2020-12/schema|}
      ) );
    ( document {|"pattern": "^\\w+$"|},
      ("/pattern", {|schema "/pattern": pattern "^\\w+$": at code point 1: only a syntax character or / may follow \|}) );
    ( document {|"pattern": "[[:alpha:]]"|},
      ("/pattern", {|schema "/pattern": pattern "[[:alpha:]]": at code point 1: escape [ inside a class|}) );
    ( document {|"pattern": "(?:a)"|},
      ("/pattern", {|schema "/pattern": pattern "(?:a)": at code point 0: (? groups are not supported|}) );
    ( document {|"pattern": "a*?"|},
      ("/pattern", {|schema "/pattern": pattern "a*?": at code point 2: lazy quantifiers are not supported|}) );
    ( document {|"pattern": "a{2"|},
      ("/pattern", {|schema "/pattern": pattern "a{2": at code point 3: expected } or , in {n,m}|}) );
    ( document {|"pattern": "[a-]"|},
      ("/pattern", {|schema "/pattern": pattern "[a-]": at code point 2: escape - inside a class unless it joins a range|}) );
    ( document {|"pattern": "a{100001}"|},
      ("/pattern", {|schema "/pattern": pattern "a{100001}": expands to more than 100000 states|}) );
    ( document {|"pattern": "((){999999}){999}"|},
      ("/pattern", {|schema "/pattern": pattern "((){999999}){999}": expands to more than 100000 states|}) );
    ( document {|"pattern": "^*"|},
      ("/pattern", {|schema "/pattern": pattern "^*": at code point 1: an anchor cannot be repeated|}) );
    ( document {|"$defs": {"A": {"allOf": [{"$ref": "#/$defs/B"}]}, "B": {"$ref": "#/$defs/A"}}|},
      ("/$defs/A", {|schema "/$defs/A": $ref cycle without an instance step: A -> B -> A|}) );
    (document {|"type": "int"|}, ("/type", {|schema "/type": "type" has a value that keyword does not take|}));
    ( document {|"required": ["a", "a"]|},
      ("/required", {|schema "/required": "required" has a value that keyword does not take|}) ) ]
  |> List.map (fun (text, expected) -> Alcotest.test_case (fst expected) `Quick (refuses text expected))

let parse_refuses text expected () =
  match Json_value.parse text with
  | Ok _ -> Alcotest.fail "parsed"
  | Error e -> Alcotest.(check string) (String.escaped text) expected (Json_value.parse_error_to_string e)

let blank_is_a_syntax_error () =
  match Json_value.parse " " with
  | Error (Syntax _) -> ()
  | Ok _ | Error (Not_utf_8 _ | Unescaped_control _ | Comment _ | Non_finite_number _ | Duplicate_member _) ->
    Alcotest.fail "expected Yojson's syntax error"

(* A long integer literal is read exactly, beyond binary64. *)
let long_integer_literals_are_exact =
  let ten_to_400 = "1" ^ String.make 400 '0' in
  expect (compiled {|"type": "integer", "maximum": 1e300|})
    [ (ten_to_400, [ "maximum@" ]); ("-" ^ ten_to_400, []); ("1e300", []) ]

(* An escaped lone low surrogate is one code point, as ECMA-262 reads it,
   not three U+FFFD. *)
let lone_surrogates_are_one_code_point () =
  expect (compiled {|"pattern": "^.$"|}) [ ({|"\udc00"|}, []); ({|"\udc00\udc00"|}, [ "pattern@" ]) ] ();
  expect (compiled {|"pattern": "^[\udc00]$"|})
    [ ({|"\udc00"|}, []); ({|"\ufffd"|}, [ "pattern@" ]) ] ()

(* Each of these took time exponential in the repeat count or the string
   length when matching backtracked; one pass over the automaton is linear
   in the string. *)
let patterns_run_in_linear_time () =
  expect (compiled {|"pattern": "^(|){60}x"|}) [ ({|""|}, [ "pattern@" ]) ] ();
  expect (compiled {|"pattern": "^(a|a)*$"|})
    [ ({|"|} ^ String.make 40 'a' ^ {|b"|}, [ "pattern@" ]); ({|"|} ^ String.make 40 'a' ^ {|"|}, []) ] ();
  let pointer = "/" ^ String.make 1_000_000 'a' in
  expect (compiled {|"pattern": "^(/([^/~]|~[01])*)*$"|})
    [ ({|"|} ^ pointer ^ {|"|}, []); ({|"|} ^ pointer ^ {|~"|}, [ "pattern@" ]) ] ()

let wide_objects_parse () =
  let members = List.init 100_000 (fun i -> Printf.sprintf {|"k%d": %d|} i i) in
  match Json_value.parse ("{" ^ String.concat ", " members ^ "}") with
  | Ok (Object members) -> Alcotest.(check int) "members" 100_000 (List.length members)
  | Ok (Null | Bool _ | Number _ | String _ | Array _) -> Alcotest.fail "not an object"
  | Error e -> Alcotest.fail (Json_value.parse_error_to_string e)

(* The pinned copy compiles, and a frame differs from its 1.0 definition
   exactly as RFC-agui-1-0-conformance §1.1 counts: a float timestamp fails
   BaseEvent, so BaseEvent's members are unevaluated too. *)
let pinned_schema () =
  let schema =
    match
      Json_schema.compile
        (json (In_channel.with_open_bin "../../apps/fixtures/agui-1.0/schema.json" In_channel.input_all))
    with
    | Ok schema -> schema
    | Error e -> Alcotest.fail (Json_schema.compile_error_to_string e)
  in
  let against name frame =
    match Json_schema.find_def schema name with
    | Some def -> List.map label (Json_schema.validate_def def (json frame))
    | None -> Alcotest.failf "$defs has no %s" name
  in
  let check frame own event =
    Alcotest.(check (list string)) frame own (against "RunStartedEvent" frame);
    Alcotest.(check (list string)) frame event (against "Event" frame)
  in
  Alcotest.(check bool) "unknown def" true (Option.is_none (Json_schema.find_def schema "NoSuchEvent"));
  check {|{"type": "RUN_STARTED", "threadId": "t", "runId": "r", "timestamp": 1795821563250}|} [] [];
  check {|{"type": "RUN_STARTED", "threadId": "t", "runId": "r", "timestamp": 1795821563.25}|}
    [ "type@/timestamp"; "unevaluatedProperties(timestamp)@" ]
    [ "oneOf(0)@" ];
  check {|{"type": "RUN_STARTED", "threadId": "t"}|} [ "required(runId)@" ] [ "oneOf(0)@" ]

let () =
  Alcotest.run "agui_json_schema"
    [ ( "validate",
        [ Alcotest.test_case "integer has no fraction" `Quick integer_is_a_number_without_fraction;
          Alcotest.test_case "bounds compare exactly" `Quick bounds_compare_exactly;
          Alcotest.test_case "failing allOf branch" `Quick failing_all_of_branch_leaves_members_unevaluated;
          Alcotest.test_case "additionalProperties true" `Quick additional_properties_true_evaluates_the_rest;
          Alcotest.test_case "oneOf" `Quick one_of_needs_exactly_one;
          Alcotest.test_case "not" `Quick not_inverts;
          Alcotest.test_case "const" `Quick const_and_enum_use_json_equality;
          Alcotest.test_case "enum" `Quick a_boolean_is_not_a_number;
          Alcotest.test_case "required" `Quick required_reports_each_missing_member;
          Alcotest.test_case "pattern" `Quick pattern_searches_the_string;
          Alcotest.test_case "items" `Quick items_and_min_items;
          Alcotest.test_case "pointer escape" `Quick pointers_escape_member_names;
          Alcotest.test_case "false schema" `Quick false_schema_rejects;
          Alcotest.test_case "passing oneOf drops a failing branch" `Quick passing_one_of_drops_the_failing_branch;
          Alcotest.test_case "not adds no members" `Quick not_adds_no_members;
          Alcotest.test_case "$ref beside siblings" `Quick ref_applies_beside_its_siblings;
          Alcotest.test_case "additionalProperties schema" `Quick additional_properties_schema_rejects;
          Alcotest.test_case "numbers across forms" `Quick numbers_compare_across_forms;
          Alcotest.test_case "fractions against integers" `Quick fractions_order_against_integers;
          Alcotest.test_case "patterns over code points" `Quick patterns_match_code_points;
          Alcotest.test_case "long integer literals" `Quick long_integer_literals_are_exact;
          Alcotest.test_case "lone surrogates" `Quick lone_surrogates_are_one_code_point;
          Alcotest.test_case "patterns in linear time" `Quick patterns_run_in_linear_time;
          Alcotest.test_case "wide objects" `Quick wide_objects_parse ] );
      ("compile refuses", refusals);
      ( "parse refuses",
        [ Alcotest.test_case "NaN" `Quick
            (parse_refuses {|{"a": NaN}|} {|"/a": NaN, Infinity and fraction or exponent literals beyond binary64 are refused|});
          Alcotest.test_case "beyond binary64" `Quick
            (parse_refuses {|[1e400]|} {|"/0": NaN, Infinity and fraction or exponent literals beyond binary64 are refused|});
          Alcotest.test_case "raw control character" `Quick
            (parse_refuses "[\"a\tb\"]" "byte 3: a string escapes every character below U+0020 (RFC 8259 section 7)");
          Alcotest.test_case "not UTF-8" `Quick
            (parse_refuses "[\"\xff\"]" "byte 2: JSON text is UTF-8 (RFC 8259 section 8.1)");
          Alcotest.test_case "raw surrogate bytes" `Quick
            (parse_refuses "[\"\xed\xb0\x80\"]" "byte 2: JSON text is UTF-8 (RFC 8259 section 8.1)");
          Alcotest.test_case "comment" `Quick (parse_refuses {|[1 /* " */]|} "byte 3: JSON has no comments");
          Alcotest.test_case "blank" `Quick blank_is_a_syntax_error;
          Alcotest.test_case "repeated member" `Quick
            (parse_refuses {|{"a": 1, "a": 2}|} {|"": member "a" appears more than once|}) ] );
      ("pinned schema", [ Alcotest.test_case "RUN_STARTED" `Quick pinned_schema ]) ]
