module Compact = Llm_provider.Compact_json

let check_read s =
  let parse f =
    match f () with
    | json -> Ok (Yojson.Safe.to_string json)
    | exception Yojson.Json_error detail -> Error detail
  in
  let expected = parse (fun () -> Yojson.Safe.from_string s) in
  let check label f =
    let actual = parse f in
    if actual <> expected then
      Alcotest.(check (result string string)) label expected actual
  in
  check "complete value" (fun () -> Compact.from_string s);
  (* An unfinished string or escape must not continue into the next message. *)
  let bundle = "prefix\n" ^ s ^ "\"}]}\n" in
  check "bounded value" (fun () -> Compact.from_substring bundle ~off:7 ~len:(String.length s))
;;

let test_read_slices () =
  let text = String.make 4097 'a' ^ "\"\\\b\012\n\r\t\127한글" in
  let doc =
    {|{"k":["\\\"","\/","\uD83D\uDE00",{},true,null,-0.0,123456789123456789123456789],"k":|}
    ^ Yojson.Safe.to_string (`String text)
    ^ "}"
  in
  List.iter check_read
    [ doc; " /* comment */ " ^ doc ^ " \n"; doc ^ doc
    ; {|{"k":"abc\n\u0000\u007f","tail":["ok"]}|}
    ; {|{"x":"\uD800"}|}; {|{"x":"bad\q"}|}
    ; "{\n\"a\": [\"hello\\n\", \"unfinished\\"; "[\"a\",]"; " "; ""
    ];
  let partial = {|{"a":["head\n","a\uD83D\uDE00\\\"end"]}|} in
  for length = 0 to String.length partial do
    check_read (String.sub partial 0 length)
  done
;;

let test_escaped_prefix_and_replay () =
  let prefix = String.concat "" (List.init 512 (fun _ -> {|a\n\"\\\t|})) in
  let first = {|"|} ^ prefix ^ {|\uD83D\uDE00\nend"|} in
  let second = {|"more\\\b\f\/"|} in
  List.iter check_read
    [ first
    ; "[" ^ first ^ "," ^ second ^ "]"
    ; "[" ^ first ^ "," ^ second ^ ",oops]"
    ; {|"|} ^ prefix ^ {|\uD83D\u00|}
    ; {|"|} ^ prefix ^ {|\q"|}
    ; {|"|} ^ prefix ^ {|unfinished\|}
    ];
  let original = "[" ^ first ^ "," ^ second ^ "]" in
  let input = "before" ^ original ^ "after" in
  ignore (Compact.from_substring input ~off:6 ~len:(String.length original));
  Alcotest.(check string) "source stays intact" ("before" ^ original ^ "after") input
;;

let test_containers () =
  let nested = {|{"x\"y":[{},{"%":1},[]],"x\"y":2,"a\uD83D\uDE00":-0.0}|} in
  for len = 0 to String.length nested do
    check_read (String.sub nested 0 len)
  done;
  List.iter check_read
    [ " // prefix\n " ^ nested ^ " /* suffix */ "
    ; {|{ /* k */ unquoted : 1, "x" /* c */ : [ null , /* a */ false ] }|}
    ; {|{"k" 1}|}; {|{"k":1 "l":2}|}; {|{"k":1,}|}; {|[1 2]|}
    ; {|{"\n\uD800":"x"}|}; {|{"a":[{},]}|}; {|[true,{"a":3]]|}
    ; {|[null,-0,0.5E+10]|}
    ];
  (* Compare non-finite values directly. The standard writer rejects them,
     and ordinary equality would distinguish a NaN from itself. *)
  let numbers = "[NaN,Infinity,-Infinity]" in
  Alcotest.(check int) "non-finite values" 0
    (Stdlib.compare (Yojson.Safe.from_string numbers) (Compact.from_string numbers))
;;

let check json =
  let encode f = try Ok (f json) with Yojson.Json_error detail -> Error detail in
  let expected = encode Yojson.Safe.to_string in
  let actual = encode Compact.to_string in
  if actual <> expected then
    Alcotest.(check (result string string)) "compact encoding" expected actual;
  (match json, expected with `String _, Ok bytes -> check_read bytes | _ -> ());
  let length = encode Compact.byte_length in
  let expected_length = Result.map String.length expected in
  if length <> expected_length then
    Alcotest.(check (result int string)) "exact encoded length" expected_length length
;;

let test_byte_positions () =
  (* Include the scalar tail as well as the first and second full words. *)
  for i = 0 to 22 do
    for code = 0 to 255 do
      let s = String.init 23 (fun index -> if index = i then Char.chr code else 'x') in
      check (`String s)
    done
  done
;;

let test_adjacent_escapes () =
  (* Repeated subtractions can borrow into the next byte, e.g. 0x1f 0x20
     and a double quote followed by '#'. A spurious second hit loses text. *)
  let all = String.init 256 Char.chr in
  for i = 0 to 7 do
    let prefix = String.make i 'a' in
    List.iter (fun s -> check (`String (prefix ^ s ^ "abcdefgh")))
      [ "\031 \031 !\"#\\]\127~"; "\000\000\n\r\t\012\b"; "\255\254한글"; all ]
  done
;;

let test_tree () =
  let long = String.make 8192 'a' ^ "\000end\"\\\n" in
  let scalars =
    [ `Null; `Bool false; `Bool true; `Int min_int; `Int max_int; `Intlit "001"
    ; `Intlit "0,\"extra\":1"; `Float (-0.); `Float max_float; `Float (1. /. 3.)
    ; `String ""; `String long; `List []; `Assoc [] ]
  in
  check (`Assoc [ long, `List scalars; long, `List (List.rev scalars); "", `Null ]);
  List.iter
    (fun f -> check (`List [ `String long; `Assoc [ "value", `Float f ] ]))
    [ nan; infinity; neg_infinity ]
;;

let test_zero_copy_fast_paths () =
  List.iter check_read
    [ {|{"ansi":"\u001b[31mred\u001b[0m","slash":"a\/b","bmp2":"\u0080\u07ff","bmp3":"\u0800\uac00\uffff","ctrl":"\u0000\u001f\u007f"}|}
    ; {|{"zero":0,"pos":42,"big":123456789012345678,"intlit":12345678901234567890123,"neg":-42,"negzero":-0,"negfloat":-0.0,"exp":1.5e-3,"t":true,"f":false,"n":null}|}
    ; {|{"bad_hex":"\u00zz"}|}
    ; {|{"short_u":"\u001"}|}
    ; {|{"bad_kw":true1}|}
    ; {|{"bad_num":123abc}|}
    ; {|{"leading_zero":01}|}
    ; {|{"neg_only":-}|}
    ; {|{"comment_after_num":123/*c*/}|}
    ; {|{"comment_after_kw":true/*c*/}|}
    ]
;;

let () =
  Alcotest.run "compact_json"
    [ "Yojson byte parity",
      [ Alcotest.test_case "all bytes at every position" `Quick test_byte_positions
      ; Alcotest.test_case "adjacent escapes and borrows" `Quick test_adjacent_escapes
      ; Alcotest.test_case "ordered objects, literals and scalar errors" `Quick test_tree
      ; Alcotest.test_case "escaped prefixes and diagnostic replay" `Quick test_escaped_prefix_and_replay
      ; Alcotest.test_case "object and array boundaries" `Quick test_containers
      ; Alcotest.test_case "strings, slices and syntax errors" `Quick test_read_slices
      ; Alcotest.test_case "zero-copy BMP unicode and scalar fast paths" `Quick test_zero_copy_fast_paths
      ] ]
