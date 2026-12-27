open Agent_core_test_deps
open Http_retry_after

(* The example date of RFC 9110 5.6.7, and its Unix time. *)
let date = "Sun, 06 Nov 1994 08:49:37 GMT"
let at = 784111777.

let rules =
  [ holds "whole seconds, with spaces around them" (fun () ->
      parse " 45 " = Some (After 45) && parse "0" = Some (After 0))
  ; holds "a date" (fun () -> parse date = Some (At at))
  ; holds "neither of the two forms" (fun () ->
      List.for_all
        (fun value -> Option.is_none (parse value))
        [ ""; "-5"; "0x10"; "1.5"; "soon"; "Sunday, 06-Nov-94 08:49:37 GMT"
        ; "Sun Nov  6 08:49:37 1994"; "Sun, 31 Feb 1994 08:49:37 GMT"
        ; "Sun, 06 Nov 1994 24:49:37 GMT" ])
  ; holds "the header in any case, and only one of it" (fun () ->
      of_headers [ "Date", date; "rEtRy-AfTeR", "4" ] = Some (After 4)
      && Option.is_none (of_headers [ "Retry-After", "4"; "retry-after", "5" ])
      && Option.is_none (of_headers [ "Date", date ]))
  ; holds "the wait until a date, and none after it" (fun () ->
      seconds ~now:(at -. 100.) (At at) = 100.
      && seconds ~now:(at +. 100.) (At at) = 0.
      && seconds ~now:at (After 7) = 7.)
  ]
;;

let suites = [ "http_retry_after", rules ]
