open Alcotest
open Masc
module Refusal = Server_document_renderer_refusal

let words = "PermissionError: /private/converter/page_browser.py"

let logged_by reply =
  let before = (Log.Ring.bounds ()).total in
  let refusal : Server_refusal.t = reply () in
  let entries = Log.Ring.recent ~since_seq:(before - 1) () in
  ( Yojson.Safe.to_string (Server_refusal.to_json refusal)
  , List.map (fun (entry : Log.Ring.entry) -> entry.message) entries )
;;

let says_why_only_in_the_log reply () =
  let answer, lines = logged_by reply in
  check bool "the reply keeps the words to itself" false
    (String_util.contains_substring answer words);
  match lines with
  | [ line ] -> check bool "the log has them" true (String_util.contains_substring line words)
  | [] | _ :: _ :: _ -> failf "expected one line in the log, got %d" (List.length lines)
;;

let says_all_in_the_reply reply () =
  let _answer, lines = logged_by reply in
  check (list string) "nothing was left out" [] lines
;;

let () =
  let unavailable reason () = Refusal.unavailable reason in
  let refused reason () = Refusal.refused reason in
  let case name test = test_case name `Quick test in
  run "document renderer refusal"
    [ ( "left out of the reply"
      , [ case "invalid output"
            (says_why_only_in_the_log (unavailable (Document_renderer.Output_invalid words)))
        ; case "could not start"
            (says_why_only_in_the_log (unavailable (Document_renderer.Spawn_failed words)))
        ; case "engine unreachable"
            (says_why_only_in_the_log
               (unavailable
                  (Document_renderer.Engine_unreachable (Lane_addon_lifecycle.Unreachable words))))
        ; case "engine identity"
            (says_why_only_in_the_log
               (unavailable
                  (Document_renderer.Engine_unreachable
                     (Lane_addon_lifecycle.Identity_unreadable words))))
        ; case "conversion failed"
            (says_why_only_in_the_log
               (refused (Document_renderer.Corrupt { evidence = words })))
        ] )
    ; ( "said in the reply"
      , [ case "image missing" (says_all_in_the_reply (unavailable Document_renderer.Image_missing))
        ; case "timed out" (says_all_in_the_reply (unavailable Document_renderer.Timed_out))
        ; case "empty document" (says_all_in_the_reply (refused Document_renderer.Empty_document))
        ] )
    ]
;;
