(** Tests for [Server_utils.evict_oldest_if_full] — the bound that keeps
    client-keyed dashboard caches from growing without limit. *)

open Alcotest

(* Values are their own age, so [~age_of:Fun.id] makes the smallest float the
   "oldest" entry. *)
let age_of = Fun.id

let test_noop_below_cap () =
  let cache = Hashtbl.create 8 in
  Hashtbl.replace cache "a" 1.0;
  Hashtbl.replace cache "b" 2.0;
  Masc.Server_utils.evict_oldest_if_full ~max_entries:10 ~age_of cache;
  check int "no eviction below cap" 2 (Hashtbl.length cache);
  check bool "a kept" true (Hashtbl.mem cache "a");
  check bool "b kept" true (Hashtbl.mem cache "b")

let test_evicts_oldest_at_cap () =
  let cache = Hashtbl.create 8 in
  Hashtbl.replace cache "a" 10.0;
  Hashtbl.replace cache "b" 20.0;
  Hashtbl.replace cache "c" 30.0;
  Hashtbl.replace cache "d" 40.0;
  (* length (4) >= max_entries (4): evict the smallest-age entry ("a"). *)
  Masc.Server_utils.evict_oldest_if_full ~max_entries:4 ~age_of cache;
  check int "one entry evicted at cap" 3 (Hashtbl.length cache);
  check bool "oldest (a) removed" false (Hashtbl.mem cache "a");
  check bool "newest (d) kept" true (Hashtbl.mem cache "d");
  check bool "b kept" true (Hashtbl.mem cache "b");
  check bool "c kept" true (Hashtbl.mem cache "c")

(* Insert-on-miss with eviction-before-insert keeps the table at the cap no
   matter how many distinct keys arrive — the unbounded-growth scenario. *)
let test_stays_bounded_under_churn () =
  let cache = Hashtbl.create 8 in
  let max_entries = 16 in
  for i = 1 to max_entries + 500 do
    Masc.Server_utils.evict_oldest_if_full ~max_entries ~age_of cache;
    Hashtbl.replace cache (string_of_int i) (float_of_int i)
  done;
  check bool "bounded at or below cap" true
    (Hashtbl.length cache <= max_entries);
  (* The survivors are the most-recently-inserted keys (highest ages). *)
  check bool "latest key present" true
    (Hashtbl.mem cache (string_of_int (max_entries + 500)));
  check bool "earliest key evicted" false (Hashtbl.mem cache "1")

let test_empty_cache () =
  let cache : (string, float) Hashtbl.t = Hashtbl.create 8 in
  Masc.Server_utils.evict_oldest_if_full ~max_entries:4 ~age_of cache;
  check int "empty stays empty" 0 (Hashtbl.length cache)

let make_req target =
  Httpun.Request.create `GET target

let test_query_param_target () =
  let check_opt = Alcotest.(check (option string)) in
  let req_clean = make_req "/api/v1/keepers" in
  check_opt "no query param" None (Masc.Server_utils.query_param req_clean "limit");

  let req_params = make_req "/api/v1/keepers?limit=50&offset=100&flag&empty=" in
  check_opt "limit" (Some "50") (Masc.Server_utils.query_param req_params "limit");
  check_opt "offset" (Some "100") (Masc.Server_utils.query_param req_params "offset");
  check_opt "flag bare" (Some "") (Masc.Server_utils.query_param req_params "flag");
  check_opt "empty" (Some "") (Masc.Server_utils.query_param req_params "empty");
  check_opt "missing" None (Masc.Server_utils.query_param req_params "other");

  let req_encoded = make_req "/search?q=hello%20world%21&cat=a%2Bb" in
  check_opt "encoded space and bang" (Some "hello world!") (Masc.Server_utils.query_param req_encoded "q");
  check_opt "encoded plus" (Some "a+b") (Masc.Server_utils.query_param req_encoded "cat");

  let req_plus_space = make_req "/search?q=hello+world&v=a;b&lim%69t=5#frag" in
  check_opt "plus to space" (Some "hello world") (Masc.Server_utils.query_param req_plus_space "q");
  check_opt "semicolon preserved" (Some "a;b") (Masc.Server_utils.query_param req_plus_space "v");
  check_opt "encoded key" (Some "5") (Masc.Server_utils.query_param req_plus_space "limit");

  check_opt "from target direct" (Some "50") (Masc.Server_utils.query_param_from_target "/foo?limit=50" "limit")

let test_typed_query_params () =
  let req = make_req "/api?limit=50&bad_int=foo&enabled=true&disabled=0&unknown=maybe&word=on&detailed=n&download=y" in
  let int_param key = Masc.Server_utils.int_query_param req key ~default:10 in
  check (result int string) "int param valid" (Ok 50) (int_param "limit");
  check (result int string) "int param missing" (Ok 10) (int_param "missing");
  check (result int string) "int param invalid" (Error "bad_int must be an integer")
    (int_param "bad_int");

  check bool "bool param true" true (Masc.Server_utils.bool_query_param req "enabled" ~default:false);
  check bool "bool param false" false (Masc.Server_utils.bool_query_param req "disabled" ~default:true);
  check bool "bool param word" true (Masc.Server_utils.bool_query_param req "word" ~default:false);
  check bool "bool param n" false (Masc.Server_utils.bool_query_param req "detailed" ~default:true);
  check bool "bool param y" true (Masc.Server_utils.bool_query_param req "download" ~default:false);
  check bool "bool param fallback" true (Masc.Server_utils.bool_query_param req "unknown" ~default:true)

(* A viewer west of Greenwich sends a negative offset; every other number the
   parser rejects must stay rejected, or a typo would read as a different
   offset. *)
let test_int_param_reads_both_signs_and_rejects_the_rest () =
  let read raw = Masc.Server_utils.int_param ~name:"utc_offset_min" raw in
  let check_read = check (result (option int) string) in
  check_read "absent" (Ok None) (read None);
  check_read "east" (Ok (Some 540)) (read (Some "540"));
  check_read "west" (Ok (Some (-300))) (read (Some "-300"));
  check_read "zero" (Ok (Some 0)) (read (Some "0"));
  List.iter
    (fun raw ->
       check_read raw (Error "utc_offset_min must be an integer") (read (Some raw)))
    [ "abc"; ""; "-"; "--3"; "+5"; "3.5"; "0x10"; "1_000"; " 5 "; "99999999999999999999" ]

let duplicate_error =
  testable
    (fun fmt (`Duplicate key) -> Format.fprintf fmt "`Duplicate %S" key)
    (fun (`Duplicate a) (`Duplicate b) -> String.equal a b)

let test_query_params_and_single_query_param () =
  let check_pairs = check (list (pair string string)) in
  let check_single = check (result (option string) duplicate_error) in

  let empty_req = make_req "/callback" in
  check_pairs "no query" [] (Masc.Server_utils.query_params empty_req);
  check_single "absent key" (Ok None)
    (Masc.Server_utils.single_query_param empty_req "code");

  let blank_query = make_req "/callback?#frag" in
  check_pairs "empty query before fragment" []
    (Masc.Server_utils.query_params blank_query);

  let req =
    make_req
      "/callback?error_description=access+denied%21&scope=a%2Bb&&flag&my+key=v%3D1#ignored=2"
  in
  check_pairs "decodes plus, percent-escapes, bare keys, skips empty segments and fragment"
    [ ("error_description", "access denied!")
    ; ("scope", "a+b")
    ; ("flag", "")
    ; ("my key", "v=1")
    ]
    (Masc.Server_utils.query_params req);
  check_single "plus decoded to space"
    (Ok (Some "access denied!"))
    (Masc.Server_utils.single_query_param req "error_description");
  check_single "percent-encoded plus stays literal plus"
    (Ok (Some "a+b"))
    (Masc.Server_utils.single_query_param req "scope");
  check_single "bare key returns empty string"
    (Ok (Some ""))
    (Masc.Server_utils.single_query_param req "flag");
  check_single "plus decoded in key"
    (Ok (Some "v=1"))
    (Masc.Server_utils.single_query_param req "my key");
  check_single "fragment is ignored"
    (Ok None)
    (Masc.Server_utils.single_query_param req "ignored");

  let dup_req =
    make_req "/callback?code=c1&iss=https://a.example&iss=https://b.example"
  in
  check_single "unique key alongside duplicate key still succeeds"
    (Ok (Some "c1"))
    (Masc.Server_utils.single_query_param dup_req "code");
  check_single "duplicate literal key rejected"
    (Error (`Duplicate "iss"))
    (Masc.Server_utils.single_query_param dup_req "iss");

  let encoded_dup_req = make_req "/callback?code=c1&%63ode=c2" in
  check_single "duplicate percent-encoded key rejected"
    (Error (`Duplicate "code"))
    (Masc.Server_utils.single_query_param encoded_dup_req "code")

let () =
  run "server_utils_bounded_cache"
    [ ( "evict_oldest_if_full"
      , [ test_case "no-op below cap" `Quick test_noop_below_cap
        ; test_case "evicts oldest at cap" `Quick test_evicts_oldest_at_cap
        ; test_case "stays bounded under churn" `Quick
            test_stays_bounded_under_churn
        ; test_case "empty cache no-op" `Quick test_empty_cache
        ] )
    ; ( "query_param"
      , [ test_case "query param target extraction" `Quick test_query_param_target
        ; test_case "typed query params" `Quick test_typed_query_params
        ; test_case "integers read both signs and reject the rest" `Quick
            test_int_param_reads_both_signs_and_rejects_the_rest
        ; test_case "query_params and single_query_param decode plus and reject duplicates"
            `Quick test_query_params_and_single_query_param
        ] )
    ]
