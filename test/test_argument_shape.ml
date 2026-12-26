open Argument_shape

(* A worker can clear a label, but an empty label is still a supplied field. *)
let edit =
  closed
    (let+ label = need "label" any_text
     and+ visible = need "display" (one_of [ "show", true; "hide", false ])
     and+ columns =
       need "columns"
         (checked (function 0 -> Error "must be positive" | n -> Ok n) count)
     in
     label, visible, columns)

let send ?(label = `String "") ?(display = "hide") ?(columns = 1) () =
  read edit "edit"
    (`Assoc [ "label", label; "display", `String display; "columns", `Int columns ])

let test_edit () =
  let answer = Alcotest.(result (triple string bool int) string) in
  Alcotest.check answer "clear the label" (Ok ("", false, 1)) (send ());
  Alcotest.check answer "show a label" (Ok ("소식", true, 2))
    (send ~label:(`String "소식") ~display:"show" ~columns:2 ())

let test_refusals () =
  let refuses what reply = Alcotest.(check bool) what true (Result.is_error reply) in
  refuses "missing text is different from empty text" (send ~label:`Null ());
  refuses "invalid UTF-8" (send ~label:(`String "\xff") ());
  refuses "undeclared display" (send ~display:"toggle" ());
  refuses "valid count refused by the worker" (send ~columns:0 ());
  refuses "invalid count refused before the worker" (send ~columns:(-1) ())

let () =
  Alcotest.run "Add-on arguments"
    [ "edit",
      [ Alcotest.test_case "accepted values" `Quick test_edit
      ; Alcotest.test_case "refused values" `Quick test_refusals
      ] ]
