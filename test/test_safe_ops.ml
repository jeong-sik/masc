(** Safe_ops Module Tests *)

open Alcotest

let test_int_of_string_safe_valid () =
  let open Safe_ops in
  check (option int) "parses valid int" (Some 42) (int_of_string_safe "42")

let test_int_of_string_safe_invalid () =
  let open Safe_ops in
  check (option int) "None on invalid" None (int_of_string_safe "abc")

let test_int_of_string_with_default () =
  let open Safe_ops in
  check int "default on invalid" 0 (int_of_string_with_default ~default:0 "abc")

let test_float_of_string_safe_valid () =
  let open Safe_ops in
  check (option (float 0.001)) "parses valid float" (Some 3.14) (float_of_string_safe "3.14")

let test_float_of_string_safe_invalid () =
  let open Safe_ops in
  check (option (float 0.001)) "None on invalid" None (float_of_string_safe "abc")

let test_parse_json_safe_valid () =
  let open Safe_ops in
  let result = parse_json_safe ~context:"test" {|{"foo": "bar"}|} in
  check bool "Ok on valid JSON" true (Result.is_ok result)

let test_parse_json_safe_invalid () =
  let open Safe_ops in
  let result = parse_json_safe ~context:"test" "not json" in
  check bool "Error on invalid JSON" true (Result.is_error result)

let test_parse_json_with_repair_count () =
  let parse input =
    match Safe_ops.parse_json_off_fiber_with_repair_count ~context:"repair-count" input with
    | Ok (json, count) -> Yojson.Safe.Util.to_string json, count
    | Error message -> fail message
  in
  check (pair string int) "valid Unicode" ("한글", 0) (parse "\"한글\"");
  check (pair string int) "both damaged bytes are reported" ("a\u{fffd}b\u{fffd}", 2)
    (parse "\"a\xffb\xfe\"")

let test_parse_json_safe_repairs_invalid_utf8_inside_string () =
  let open Safe_ops in
  reset_persistence_utf8_repair_stats_for_tests ();
  let metric_before =
    Masc.Otel_metric_store.metric_value_or_zero
      Masc.Otel_metric_store.metric_persistence_utf8_repair
      ()
  in
  let replacement = "\xEF\xBF\xBD" in
  let result = parse_json_safe ~context:"utf8-fixture" "{\"msg\":\"ok\xffbad\"}" in
  match result with
  | Error msg -> fail msg
  | Ok json ->
    let msg = Yojson.Safe.Util.(json |> member "msg" |> to_string) in
    check string "invalid byte replaced" ("ok" ^ replacement ^ "bad") msg;
    let stats = persistence_utf8_repair_stats () in
    check int "one repaired read" 1 stats.repaired_reads;
    check int "one invalid byte" 1 stats.repaired_bytes;
    let metric_after =
      Masc.Otel_metric_store.metric_value_or_zero
        Masc.Otel_metric_store.metric_persistence_utf8_repair
        ()
    in
    check (float 0.0001) "UTF-8 repair counter +1"
      (metric_before +. 1.0)
      metric_after

let test_parse_json_safe_still_rejects_malformed_json_after_utf8_repair () =
  let open Safe_ops in
  reset_persistence_utf8_repair_stats_for_tests ();
  let result = parse_json_safe ~context:"utf8-malformed" ("{\xff:1}") in
  check bool "malformed json still rejected" true (Result.is_error result);
  let stats = persistence_utf8_repair_stats () in
  check int "repair was observed" 1 stats.repaired_reads

(* The parse reads the text through a lexer that refills a small buffer, so
   tokens that straddle a refill, comments, junk after the value and a cut
   document must come out as [Yojson.Safe.from_string] has them. *)
let test_parse_json_safe_reads_as_from_string () =
  let long = String.make 3000 'x' in
  let numbers = String.concat "," (List.init 700 (fun index -> string_of_int (index * 7919))) in
  let documents =
    [ {|{"foo": "bar", "n": [1, 2.5, -3e4, true, null]}|};
      Printf.sprintf {|{"long": "%s", "numbers": [%s], "tail": "\u00e9\n"}|} long numbers;
      "/* lead */ {\"a\": 1} // trail";
      "/* only a comment */";
      "{\"a\": 1} junk";
      "{\"a\": [1, 2";
      "[1, 2] [3]" ]
  in
  List.iter
    (fun document ->
      let expected =
        match Yojson.Safe.from_string document with
        | json -> Some json
        | exception Yojson.Json_error _ -> None
      in
      let actual = Result.to_option (Safe_ops.parse_json_safe ~context:"lexer" document) in
      check bool (Printf.sprintf "same reading for %S" (String.sub document 0 (Int.min 24 (String.length document))))
        true (Option.equal Yojson.Safe.equal expected actual))
    documents

(* [Lexing.from_string] copies its whole input into the lexer's buffer. A
   parse of a document made of small values allocates no block near the
   document's size unless something copies it whole. Every allocation is
   sampled. *)
let test_parse_json_safe_does_not_copy_the_text () =
  let document = "[" ^ String.concat "," (List.init 20_000 string_of_int) ^ "]" in
  let largest = ref 0 in
  let note (allocation : Gc.Memprof.allocation) =
    largest := Int.max !largest allocation.size;
    None
  in
  let profile =
    Gc.Memprof.start ~sampling_rate:1.0 ~callstack_size:0
      { Gc.Memprof.null_tracker with alloc_minor = note; alloc_major = note }
  in
  let parsed =
    Fun.protect
      ~finally:(fun () -> Gc.Memprof.stop (); Gc.Memprof.discard profile)
      (fun () -> Safe_ops.parse_json_safe ~context:"copy" document)
  in
  check bool "the document parses" true (Result.is_ok parsed);
  check bool "no block as large as the document" true
    (!largest * (Sys.word_size / 8) < String.length document)

let latest_log_seq () =
  match Log.Ring.recent ~limit:1 () with
  | (entry : Log.Ring.entry) :: _ -> entry.seq
  | [] -> -1

let has_prefix ~prefix value =
  let prefix_len = String.length prefix in
  String.length value >= prefix_len
  && String.equal prefix (String.sub value 0 prefix_len)

let test_parse_json_safe_rate_limits_repeated_utf8_repair_logs () =
  let open Safe_ops in
  reset_persistence_utf8_repair_stats_for_tests ();
  let baseline = latest_log_seq () in
  ignore (parse_json_safe ~context:"utf8-repeat" "{\"msg\":\"a\xff\"}");
  ignore (parse_json_safe ~context:"utf8-repeat" "{\"msg\":\"b\xff\"}");
  let logs =
    Log.Ring.recent ~limit:20 ~module_filter:"Misc" ~since_seq:baseline ()
    |> List.filter (fun (entry : Log.Ring.entry) ->
           has_prefix ~prefix:"[json] persistence UTF-8 repaired path=utf8-repeat"
             entry.message)
  in
  let stats = persistence_utf8_repair_stats () in
  check int "both repairs counted" 2 stats.repaired_reads;
  check int "duplicate repair warning suppressed" 1 (List.length logs)

let test_repair_utf8_text_with_stats_reports_changed_payload () =
  let open Safe_ops in
  reset_persistence_utf8_repair_stats_for_tests ();
  let replacement = "\xEF\xBF\xBD" in
  let result =
    repair_utf8_text_with_stats ~surface:"test" ~path:"with-stats"
      "left\xffright"
  in
  check bool "changed" true result.changed;
  check int "invalid byte count" 1 result.invalid_bytes;
  check string "text repaired" ("left" ^ replacement ^ "right") result.text;
  let stats = persistence_utf8_repair_stats () in
  check int "repair counted" 1 stats.repaired_reads

let test_repair_utf8_text_with_stats_keeps_clean_payload_unchanged () =
  let open Safe_ops in
  reset_persistence_utf8_repair_stats_for_tests ();
  let input = "already valid" in
  let result =
    repair_utf8_text_with_stats ~surface:"test" ~path:"clean" input
  in
  check bool "unchanged" false result.changed;
  check int "no invalid bytes" 0 result.invalid_bytes;
  check bool "text physically reused" true (result.text == input);
  let stats = persistence_utf8_repair_stats () in
  check int "repair not counted" 0 stats.repaired_reads

let test_sanitize_json_utf8_covers_safe_constructors () =
  let open Safe_ops in
  let replacement = "\xEF\xBF\xBD" in
  let sanitized =
    sanitize_json_utf8
      (`Assoc
        [
          ("bad\xffkey",
             `List
             [
               `String "bad\xfflist";
               `Float 1.25;
               `Assoc [ ("nested\xffkey", `String "bad\xffvalue") ];
             ]);
        ])
  in
  match sanitized with
  | `Assoc [ (key, `List [ `String list_value; `Float 1.25; `Assoc fields ]) ] ->
      check string "assoc key repaired" ("bad" ^ replacement ^ "key") key;
      check string "list string repaired" ("bad" ^ replacement ^ "list") list_value;
      let key, value =
        match fields with
        | [ field ] -> field
        | _ -> fail "expected one assoc field"
      in
      check string "nested key repaired" ("nested" ^ replacement ^ "key") key;
      check string "assoc value repaired" ("bad" ^ replacement ^ "value")
        (Yojson.Safe.Util.to_string value)
  | _ -> fail "unexpected sanitized JSON shape"


let test_sanitize_multilingual_json_boundaries () =
  let clean =
    `Assoc [ ("검증 key", `List [ `String "ASCII 한글 tail\t\n\r";
                                  `String "é e\xCC\x81 € 😀\xC2\x85" ]) ]
  in
  check bool "clean multilingual JSON is physically reused" true
    (Safe_ops.sanitize_json_utf8 clean == clean);
  let replacement = "\xEF\xBF\xBD" in
  (* A single byte between complete non-ASCII scalars cannot borrow a
     continuation byte from either neighbor. Cover every ASCII control and
     invalid standalone byte after an already validated multilingual prefix. *)
  for byte = 0 to 255 do
    let middle = String.make 1 (Char.chr byte) in
    let expected_middle =
      if byte >= 128 then replacement
      else if (byte < 32 && byte <> 9 && byte <> 10 && byte <> 13) || byte = 127
      then " "
      else middle
    in
    let input = "prefix 한글 " ^ middle ^ "끝 ASCII" in
    let expected = "prefix 한글 " ^ expected_middle ^ "끝 ASCII" in
    let label = Printf.sprintf "isolated byte %02x" byte in
    check string label expected (Safe_ops.sanitize_text_utf8 input)
  done;
  List.iter
    (fun (suffix, replacements) ->
       let input = "prefix 한글 " ^ suffix in
       let expected = "prefix 한글 " ^ String.concat "" (List.init replacements (fun _ -> replacement)) in
       check string "malformed suffix replaces each invalid byte" expected
         (Safe_ops.sanitize_text_utf8 input))
    [ "\xC0\xAF", 2; "\xE2\x82", 2; "\xED\xA0\x80", 3;
      "\xF0\x9F\x92", 3; "\xF4\x90\x80\x80", 4 ];
  let dirty = `Assoc [ ("한글\x7fkey", `String "prefix 검증\x00tail\xff") ] in
  let expected = `Assoc [ ("한글 key", `String ("prefix 검증 tail" ^ replacement)) ] in
  check string "nested key and value serialize to the same repaired JSON"
    (Yojson.Safe.to_string expected)
    (Yojson.Safe.to_string (Safe_ops.sanitize_json_utf8 dirty))

let test_utf8_repair_log_rate_limit_table_is_bounded () =
  let open Safe_ops in
  reset_persistence_utf8_repair_stats_for_tests ();
  let limit = persistence_utf8_repair_log_entry_limit_for_tests () in
  for i = 1 to limit + 32 do
    ignore
      (repair_utf8_text ~surface:"bounded"
         ~path:(Printf.sprintf "path-%04d" i)
         "\xff")
  done;
  let stats = persistence_utf8_repair_stats () in
  check int "all repairs counted" (limit + 32) stats.repaired_reads;
  check bool "rate-limit keys stay bounded" true
    (persistence_utf8_repair_log_key_count_for_tests () <= limit)

let test_read_file_safe_not_found () =
  let open Safe_ops in
  let result = read_file_safe "/nonexistent/path/file.txt" in
  check bool "Error on missing file" true (Result.is_error result)

(* JSON extraction tests *)
let sample_json = Yojson.Safe.from_string {|{"name": "test", "count": 42, "rate": 3.14, "active": true}|}

let test_json_string () =
  let open Safe_ops in
  check string "extracts string" "test" (json_string "name" sample_json)

let test_json_string_missing () =
  let open Safe_ops in
  check string "default on missing" "default" (json_string ~default:"default" "missing" sample_json)

let test_json_int () =
  let open Safe_ops in
  check int "extracts int" 42 (json_int "count" sample_json)

let test_json_float () =
  let open Safe_ops in
  check (float 0.001) "extracts float" 3.14 (json_float "rate" sample_json)

let test_json_bool () =
  let open Safe_ops in
  check bool "extracts bool" true (json_bool "active" sample_json)

let test_json_string_opt_present () =
  let open Safe_ops in
  check (option string) "Some on present" (Some "test") (json_string_opt "name" sample_json)

let test_json_string_opt_missing () =
  let open Safe_ops in
  check (option string) "None on missing" None (json_string_opt "missing" sample_json)

(* ================================================================
   Additional coverage tests for uncovered functions
   ================================================================ *)

(* float_of_string_with_default *)
let test_float_of_string_with_default_valid () =
  let open Safe_ops in
  check (float 0.001) "parses valid" 2.718
    (float_of_string_with_default ~default:0.0 "2.718")

let test_float_of_string_with_default_invalid () =
  let open Safe_ops in
  check (float 0.001) "default on invalid" 0.0
    (float_of_string_with_default ~default:0.0 "xyz")

(* list_dir_safe *)
let test_list_dir_safe_nonexistent () =
  let open Safe_ops in
  let result = list_dir_safe "/nonexistent/directory/path" in
  check bool "Error on nonexistent" true (Result.is_error result)

let test_list_dir_safe_not_a_dir () =
  let open Safe_ops in
  (* /dev/null exists but is not a directory *)
  let result = list_dir_safe "/dev/null" in
  check bool "Error on non-dir" true (Result.is_error result)

let test_list_dir_safe_valid () =
  let open Safe_ops in
  let result = list_dir_safe "/tmp" in
  check bool "Ok on valid dir" true (Result.is_ok result)

let with_two_entries f =
  let dir = Filename.temp_dir "test_safe_ops_list" "" in
  let touch name = close_out (open_out (Filename.concat dir name)) in
  Fun.protect
    ~finally:(fun () ->
      List.iter (fun name -> Sys.remove (Filename.concat dir name)) [ "b"; "a" ];
      Sys.rmdir dir)
    (fun () ->
      touch "b";
      touch "a";
      f dir)

let test_list_dir_safe_lists_sorted_names () =
  with_two_entries (fun dir ->
    check (result (list string) string) "names, sorted" (Ok [ "a"; "b" ])
      (Safe_ops.list_dir_safe dir))

(* On a fiber the listing runs on a system thread and returns the same names. *)
let test_list_dir_safe_lists_the_same_names_on_a_fiber () =
  with_two_entries (fun dir ->
    Eio_main.run (fun env ->
      Fs_compat.set_fs (Eio.Stdenv.fs env);
      check (result (list string) string) "names, sorted" (Ok [ "a"; "b" ])
        (Safe_ops.list_dir_safe dir);
      check bool "Error on nonexistent" true
        (Result.is_error (Safe_ops.list_dir_safe (Filename.concat dir "missing")))))

(* read_json_file_safe *)
let test_read_json_file_safe_nonexistent () =
  let open Safe_ops in
  let result = read_json_file_safe "/nonexistent/file.json" in
  check bool "Error on missing" true (Result.is_error result)

let test_read_json_file_safe_valid () =
  let open Safe_ops in
  (* Create a temp file with valid JSON *)
  let path = Filename.temp_file "test_safe_ops_" ".json" in
  let oc = open_out path in
  output_string oc {|{"key": "value"}|};
  close_out oc;
  let result = read_json_file_safe path in
  Sys.remove path;
  check bool "Ok on valid json file" true (Result.is_ok result)

let test_read_json_file_safe_invalid_json () =
  let open Safe_ops in
  let path = Filename.temp_file "test_safe_ops_" ".json" in
  let oc = open_out path in
  output_string oc "not json content";
  close_out oc;
  let result = read_json_file_safe path in
  Sys.remove path;
  check bool "Error on invalid json" true (Result.is_error result)

(* read_file_safe with existing file *)
let test_read_file_safe_valid () =
  let open Safe_ops in
  let path = Filename.temp_file "test_safe_ops_" ".txt" in
  let oc = open_out path in
  output_string oc "hello world";
  close_out oc;
  let result = read_file_safe path in
  Sys.remove path;
  match result with
  | Ok content -> check string "reads content" "hello world" content
  | Error e -> fail (Printf.sprintf "unexpected error: %s" e)

let test_get_env_bool_logged_missing () =
  let open Safe_ops in
  let result =
    get_env_bool_logged "MASC_TEST_NONEXISTENT_BOOL_VAR_12345" ~default:true
  in
  check bool "default on missing" true result

let test_get_env_bool_logged_true_tokens () =
  let open Safe_ops in
  Unix.putenv "MASC_TEST_BOOL_TRUE_VAR" "on";
  check bool "on parses true" true
    (get_env_bool_logged "MASC_TEST_BOOL_TRUE_VAR" ~default:false);
  Unix.putenv "MASC_TEST_BOOL_TRUE_VAR" "YES";
  check bool "YES parses true" true
    (get_env_bool_logged "MASC_TEST_BOOL_TRUE_VAR" ~default:false)

let test_get_env_bool_logged_false_tokens () =
  let open Safe_ops in
  Unix.putenv "MASC_TEST_BOOL_FALSE_VAR" "off";
  check bool "off parses false" false
    (get_env_bool_logged "MASC_TEST_BOOL_FALSE_VAR" ~default:true);
  Unix.putenv "MASC_TEST_BOOL_FALSE_VAR" "";
  check bool "empty parses false" false
    (get_env_bool_logged "MASC_TEST_BOOL_FALSE_VAR" ~default:true)

let test_get_env_bool_logged_invalid_uses_default () =
  let open Safe_ops in
  Unix.putenv "MASC_TEST_BOOL_BAD_VAR" "maybe";
  check bool "invalid uses true default" true
    (get_env_bool_logged "MASC_TEST_BOOL_BAD_VAR" ~default:true);
  check bool "invalid uses false default" false
    (get_env_bool_logged "MASC_TEST_BOOL_BAD_VAR" ~default:false)

let test_get_env_bool_logged_invalid_redacts_value () =
  let open Safe_ops in
  let baseline = latest_log_seq () in
  Unix.putenv "MASC_TEST_BOOL_SECRET_VAR" "secret-token-value";
  check bool "invalid uses default" true
    (get_env_bool_logged "MASC_TEST_BOOL_SECRET_VAR" ~default:true);
  let logs =
    Log.Ring.recent ~limit:20 ~module_filter:"Misc" ~since_seq:baseline ()
    |> List.filter (fun (entry : Log.Ring.entry) ->
      String_util.string_contains_substring ~needle:"MASC_TEST_BOOL_SECRET_VAR" entry.message)
  in
  check int "invalid bool warning emitted" 1 (List.length logs);
  let message =
    match logs with
    | [ entry ] -> entry.message
    | _ -> fail "expected exactly one invalid bool warning"
  in
  check bool "raw value is redacted" false
    (String_util.string_contains_substring ~needle:"secret-token-value" message);
  check bool "redaction is explicit" true
    (String_util.string_contains_substring ~needle:"value redacted" message)


(* json_int_opt *)
let test_json_int_opt_present () =
  let open Safe_ops in
  check (option int) "Some on present" (Some 42) (json_int_opt "count" sample_json)

let test_json_int_opt_missing () =
  let open Safe_ops in
  check (option int) "None on missing" None (json_int_opt "missing" sample_json)

let test_json_int_opt_null () =
  let open Safe_ops in
  let j = Yojson.Safe.from_string {|{"val": null}|} in
  check (option int) "None on null" None (json_int_opt "val" j)

let test_json_int_opt_wrong_type () =
  let open Safe_ops in
  check (option int) "None on string" None (json_int_opt "name" sample_json)

(* json_float_opt *)
let test_json_float_opt_present () =
  let open Safe_ops in
  check (option (float 0.001)) "Some on float" (Some 3.14) (json_float_opt "rate" sample_json)

let test_json_float_opt_from_int () =
  let open Safe_ops in
  check (option (float 0.001)) "Some from int" (Some 42.0) (json_float_opt "count" sample_json)

let test_json_float_opt_missing () =
  let open Safe_ops in
  check (option (float 0.001)) "None on missing" None (json_float_opt "missing" sample_json)

let test_json_float_opt_null () =
  let open Safe_ops in
  let j = Yojson.Safe.from_string {|{"val": null}|} in
  check (option (float 0.001)) "None on null" None (json_float_opt "val" j)

let test_json_float_opt_wrong_type () =
  let open Safe_ops in
  check (option (float 0.001)) "None on string" None (json_float_opt "name" sample_json)

(* Small-LLM coercion: stringified numerics parse into numeric getters.
   Field evidence 2026-04-17/18: keepers routinely send max_results:"0.0",
   offset:"100.0", etc. Missing coercion silently produced zero results
   across hundreds of tool_read_file / tool_search_files calls. *)
let test_json_int_coerces_stringified_int () =
  let open Safe_ops in
  let j = Yojson.Safe.from_string {|{"limit": "42"}|} in
  check int "parses stringified int" 42 (json_int ~default:0 "limit" j)

let test_json_int_coerces_stringified_float () =
  let open Safe_ops in
  let j = Yojson.Safe.from_string {|{"limit": "100.0"}|} in
  check int "parses stringified float by truncation" 100 (json_int ~default:0 "limit" j)

let test_json_int_falls_back_on_garbage_string () =
  let open Safe_ops in
  let j = Yojson.Safe.from_string {|{"limit": "abc"}|} in
  check int "default on unparseable string" 7 (json_int ~default:7 "limit" j)

let test_json_float_coerces_stringified_number () =
  let open Safe_ops in
  let j = Yojson.Safe.from_string {|{"rate": "0.25"}|} in
  check (float 0.001) "parses stringified float"
    0.25 (json_float ~default:0.0 "rate" j)

let test_json_bool_coerces_stringified_bool () =
  let open Safe_ops in
  let j = Yojson.Safe.from_string {|{"flag": "true", "off": "0"}|} in
  check bool "parses 'true'" true (json_bool ~default:false "flag" j);
  check bool "parses '0' as false" false (json_bool ~default:true "off" j)

let test_json_int_opt_coerces_stringified () =
  let open Safe_ops in
  let j = Yojson.Safe.from_string {|{"n": "13", "bad": "not a number"}|} in
  check (option int) "Some from string int" (Some 13) (json_int_opt "n" j);
  check (option int) "None from garbage" None (json_int_opt "bad" j)

(* json_string_list (Safe_ops version) *)
let test_json_string_list_present () =
  let open Safe_ops in
  let j = Yojson.Safe.from_string {|{"tags": ["a", "b", "c"]}|} in
  check (list string) "extracts list" ["a"; "b"; "c"] (json_string_list "tags" j)

let test_json_string_list_missing () =
  let open Safe_ops in
  check (list string) "empty on missing" [] (json_string_list "missing" sample_json)

let test_json_string_list_wrong_type () =
  let open Safe_ops in
  check (list string) "empty on non-list" [] (json_string_list "name" sample_json)

(* json_string_opt with null *)
let test_json_string_opt_null () =
  let open Safe_ops in
  let j = Yojson.Safe.from_string {|{"val": null}|} in
  check (option string) "None on null" None (json_string_opt "val" j)

(* json_bool with defaults *)
let test_json_bool_default () =
  let open Safe_ops in
  check bool "default on missing" false (json_bool "missing" sample_json)

let test_json_bool_custom_default () =
  let open Safe_ops in
  check bool "custom default" true (json_bool ~default:true "missing" sample_json)

(* json_int with default *)
let test_json_int_default () =
  let open Safe_ops in
  check int "default on missing" 0 (json_int "missing" sample_json)

let test_json_int_custom_default () =
  let open Safe_ops in
  check int "custom default" 99 (json_int ~default:99 "missing" sample_json)

(* json_float with default *)
let test_json_float_default () =
  let open Safe_ops in
  check (float 0.001) "default on missing" 0.0 (json_float "missing" sample_json)

(* parse_json_safe long input preview *)
let test_parse_json_safe_long_invalid () =
  let open Safe_ops in
  let long_str = String.make 100 'x' in
  let result = parse_json_safe ~context:"test" long_str in
  check bool "Error on long invalid" true (Result.is_error result)


(* [emit_persistence_utf8_repair_metric] runs the caller-installed hook
   inside the caller's fiber. It used to catch every exception and log,
   which absorbed [Eio.Cancel.Cancelled] and left the fiber running past a
   cancellation it was told to honour. The hook is reached through the
   public repair entry point, so the behaviour is testable from here. *)

let invalid_utf8 = "ok\xffbad"

let test_metric_hook_cancellation_propagates () =
  Safe_ops.set_persistence_utf8_repair_metric_hook (fun () ->
    raise (Eio.Cancel.Cancelled (Failure "probe")));
  let raised =
    match Safe_ops.repair_utf8_text_with_stats invalid_utf8 with
    | _ -> false
    | exception Eio.Cancel.Cancelled _ -> true
    | exception _ -> false
  in
  Safe_ops.set_persistence_utf8_repair_metric_hook (fun () -> ());
  check bool "Cancelled from the metric hook reaches the caller" true raised

let test_metric_hook_other_exception_is_absorbed () =
  Safe_ops.set_persistence_utf8_repair_metric_hook (fun () ->
    failwith "hook is broken");
  let completed =
    match Safe_ops.repair_utf8_text_with_stats invalid_utf8 with
    | _ -> true
    | exception _ -> false
  in
  Safe_ops.set_persistence_utf8_repair_metric_hook (fun () -> ());
  check bool "a broken hook still does not fail the repair" true completed

let () =
  run "Safe_ops" [
    "int_of_string_safe", [
      test_case "valid" `Quick test_int_of_string_safe_valid;
      test_case "invalid" `Quick test_int_of_string_safe_invalid;
      test_case "with default" `Quick test_int_of_string_with_default;
    ];
    "float_of_string_safe", [
      test_case "valid" `Quick test_float_of_string_safe_valid;
      test_case "invalid" `Quick test_float_of_string_safe_invalid;
    ];
    "float_of_string_with_default", [
      test_case "valid" `Quick test_float_of_string_with_default_valid;
      test_case "invalid" `Quick test_float_of_string_with_default_invalid;
    ];
    "parse_json_safe", [
      test_case "valid json" `Quick test_parse_json_safe_valid;
      test_case "UTF-8 repairs in the parsed document" `Quick test_parse_json_with_repair_count;
      test_case "invalid json" `Quick test_parse_json_safe_invalid;
      test_case "repairs invalid utf8 inside string" `Quick
        test_parse_json_safe_repairs_invalid_utf8_inside_string;
      test_case "malformed json still rejected after utf8 repair" `Quick
        test_parse_json_safe_still_rejects_malformed_json_after_utf8_repair;
      test_case "rate limits repeated utf8 repair logs" `Quick
        test_parse_json_safe_rate_limits_repeated_utf8_repair_logs;
      test_case "repair with stats reports changed payload" `Quick
        test_repair_utf8_text_with_stats_reports_changed_payload;
      test_case "repair with stats keeps clean payload unchanged" `Quick
        test_repair_utf8_text_with_stats_keeps_clean_payload_unchanged;
      test_case "sanitizes safe constructors" `Quick
        test_sanitize_json_utf8_covers_safe_constructors;
      test_case "sanitizes multilingual JSON byte boundaries" `Quick
        test_sanitize_multilingual_json_boundaries;
      test_case "bounds utf8 repair log rate-limit table" `Quick
        test_utf8_repair_log_rate_limit_table_is_bounded;
      test_case "long invalid" `Quick test_parse_json_safe_long_invalid;
      test_case "reads as Yojson from_string does" `Quick
        test_parse_json_safe_reads_as_from_string;
      test_case "does not copy the text whole" `Quick
        test_parse_json_safe_does_not_copy_the_text;
    ];
    "read_file_safe", [
      test_case "not found" `Quick test_read_file_safe_not_found;
      test_case "valid file" `Quick test_read_file_safe_valid;
    ];
    "read_json_file_safe", [
      test_case "nonexistent" `Quick test_read_json_file_safe_nonexistent;
      test_case "valid json file" `Quick test_read_json_file_safe_valid;
      test_case "invalid json file" `Quick test_read_json_file_safe_invalid_json;
    ];
    "list_dir_safe", [
      test_case "nonexistent" `Quick test_list_dir_safe_nonexistent;
      test_case "not a dir" `Quick test_list_dir_safe_not_a_dir;
      test_case "valid dir" `Quick test_list_dir_safe_valid;
      test_case "lists sorted names" `Quick test_list_dir_safe_lists_sorted_names;
      test_case "lists the same names on a fiber" `Quick
        test_list_dir_safe_lists_the_same_names_on_a_fiber;
    ];
    "get_env_bool_logged", [
      test_case "missing" `Quick test_get_env_bool_logged_missing;
      test_case "true tokens" `Quick test_get_env_bool_logged_true_tokens;
      test_case "false tokens" `Quick test_get_env_bool_logged_false_tokens;
      test_case "invalid uses default" `Quick
        test_get_env_bool_logged_invalid_uses_default;
      test_case "invalid redacts value" `Quick
        test_get_env_bool_logged_invalid_redacts_value;
    ];
    "json_extraction", [
      test_case "string" `Quick test_json_string;
      test_case "string missing" `Quick test_json_string_missing;
      test_case "int" `Quick test_json_int;
      test_case "int default" `Quick test_json_int_default;
      test_case "int custom default" `Quick test_json_int_custom_default;
      test_case "float" `Quick test_json_float;
      test_case "float default" `Quick test_json_float_default;
      test_case "bool" `Quick test_json_bool;
      test_case "bool default" `Quick test_json_bool_default;
      test_case "bool custom default" `Quick test_json_bool_custom_default;
      test_case "string_opt present" `Quick test_json_string_opt_present;
      test_case "string_opt missing" `Quick test_json_string_opt_missing;
      test_case "string_opt null" `Quick test_json_string_opt_null;
    ];
    "json_int_opt", [
      test_case "present" `Quick test_json_int_opt_present;
      test_case "missing" `Quick test_json_int_opt_missing;
      test_case "null" `Quick test_json_int_opt_null;
      test_case "wrong type" `Quick test_json_int_opt_wrong_type;
    ];
    "json_float_opt", [
      test_case "present" `Quick test_json_float_opt_present;
      test_case "from int" `Quick test_json_float_opt_from_int;
      test_case "missing" `Quick test_json_float_opt_missing;
      test_case "null" `Quick test_json_float_opt_null;
      test_case "wrong type" `Quick test_json_float_opt_wrong_type;
    ];
    "json_string_list", [
      test_case "present" `Quick test_json_string_list_present;
      test_case "missing" `Quick test_json_string_list_missing;
      test_case "wrong type" `Quick test_json_string_list_wrong_type;
    ];
    "metric hook", [
      test_case "Cancelled propagates" `Quick
        test_metric_hook_cancellation_propagates;
      test_case "other exceptions absorbed" `Quick
        test_metric_hook_other_exception_is_absorbed;
    ];
    "json_stringified_coercion", [
      test_case "int from stringified int" `Quick test_json_int_coerces_stringified_int;
      test_case "int from stringified float" `Quick test_json_int_coerces_stringified_float;
      test_case "int falls back on garbage" `Quick test_json_int_falls_back_on_garbage_string;
      test_case "float from stringified number" `Quick test_json_float_coerces_stringified_number;
      test_case "bool from stringified bool" `Quick test_json_bool_coerces_stringified_bool;
      test_case "int_opt from stringified" `Quick test_json_int_opt_coerces_stringified;
    ];
  ]
