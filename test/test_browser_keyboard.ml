open Alcotest
module Keyboard = Browser_lane.Keyboard
let chord key modifiers = match Keyboard.of_wire ~key ~modifiers with
  | Ok value -> value | Error detail -> fail detail
let test_unicode_boundary () =
  List.iter (fun text -> check bool "valid Unicode text" true (Keyboard.validate_text text=Ok ()))
    ["";"한글🙂";"a β";"é"];
  List.iter (fun text -> check bool "malformed UTF-8 refused" true
    (Result.is_error (Keyboard.validate_text text))) ["\255";"\237\160\128";"\240\159"];
  List.iter (fun text -> check bool "text never silently sends navigation or control keys" true
    (Result.is_error (Keyboard.validate_text text))) ["first\tsecond";"first\nsubmit";"first\rsubmit";"\000";"\127"];
  List.iter (fun text -> check string "one scalar retained" text (Keyboard.key_text (chord text []).key))
    ["a";"+";"한";"🙂"];
  List.iter (fun key -> check bool "not one scalar or named key" true
    (Result.is_error (Keyboard.of_wire ~key ~modifiers:[]))) ["";"ab";"é";"\n";"\255"];
  check bool "duplicate modifier refused" true
    (Result.is_error (Keyboard.of_wire ~key:"a" ~modifiers:["Meta";"Meta"]));
  check bool "unknown modifier refused" true
    (Result.is_error (Keyboard.of_wire ~key:"a" ~modifiers:["Command"]))
let () = run "browser keyboard" ["native",[
  test_case "Unicode and closed chord boundary" `Quick test_unicode_boundary]]
