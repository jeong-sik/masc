module Compact = Llm_provider.Compact_json

let check json =
  let encode f = try Ok (f json) with Yojson.Json_error detail -> Error detail in
  let expected = encode Yojson.Safe.to_string in
  let actual = encode Compact.to_string in
  if actual <> expected then
    Alcotest.(check (result string string)) "compact encoding" expected actual;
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

let () =
  Alcotest.run "compact_json"
    [ "Yojson byte parity",
      [ Alcotest.test_case "all bytes at every position" `Quick test_byte_positions
      ; Alcotest.test_case "adjacent escapes and borrows" `Quick test_adjacent_escapes
      ; Alcotest.test_case "ordered objects, literals and scalar errors" `Quick test_tree
      ] ]
