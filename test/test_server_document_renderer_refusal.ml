open Alcotest
open Masc
module Refusal = Server_document_renderer_refusal

let words = "PermissionError: /private/converter/page_browser.py"

type logged =
  | The_words
  | Nothing

(* Every failure: what its reply says, and what only the log has. *)
let replies_with ~status ~code ~message ~field logged reply () =
  let before = (Log.Ring.bounds ()).total in
  let refusal : Server_refusal.t = reply () in
  let entries = Log.Ring.recent ~since_seq:(before - 1) () in
  let got_status, body = Server_refusal.to_status_and_json refusal in
  let member name = Yojson.Safe.Util.(member name body |> to_string) in
  let field_name, kind = field in
  check int "status" status (Httpun.Status.to_code got_status);
  check string "code" code (member "code");
  check string "message" message (member "error");
  check string "kind" kind Yojson.Safe.Util.(member field_name body |> member "kind" |> to_string);
  check bool "the reply does not have the words" false
    (String_util.contains_substring (Yojson.Safe.to_string body) words);
  match logged, entries with
  | The_words, [ entry ] ->
    check bool "the log has the words" true
      (String_util.contains_substring entry.Log.Ring.message words)
  | Nothing, [] -> ()
  | The_words, ([] | _ :: _ :: _) | Nothing, _ :: _ ->
    failf "unexpected lines in the log: %d" (List.length entries)
;;

let unavailable ?(code = "renderer_unavailable") reason ~kind ~message logged =
  test_case kind `Quick
    (replies_with ~status:503 ~code ~message ~field:("unavailable", kind) logged (fun () ->
       Refusal.unavailable reason))
;;

let refused reason ~kind ~message =
  test_case kind `Quick
    (replies_with ~status:422 ~code:"document_refused" ~message ~field:("refusal", kind) Nothing
       (fun () -> Refusal.refused reason))
;;

let () =
  let open Document_renderer in
  run "document renderer refusal"
    [ ( "unavailable"
      , [ unavailable (Output_invalid words) ~kind:"output_invalid"
            ~message:"document renderer produced invalid output" The_words
        ; unavailable (Spawn_failed words) ~kind:"spawn_failed"
            ~message:"document renderer could not start" The_words
        ; unavailable (Engine_unreachable (Lane_addon_lifecycle.Unreachable words))
            ~kind:"engine_unreachable" ~message:"container engine unreachable" The_words
        ; unavailable (Engine_unreachable (Lane_addon_lifecycle.Identity_unreadable words))
            ~kind:"engine_unreachable" ~message:"container engine identity unreadable" The_words
        ; unavailable Image_missing ~code:"image_missing" ~kind:"image_missing"
            ~message:"document renderer image is not installed; run `masc document-renderer-setup`"
            Nothing
        ; unavailable Timed_out ~kind:"timed_out"
            ~message:"document renderer timed out while processing document" Nothing
        ; unavailable Cancelled ~kind:"cancelled"
            ~message:"document renderer request was cancelled" Nothing
        ] )
    ; ( "refused"
      , [ (* These words are about the document and can quote it. *)
          refused (Corrupt { evidence = words }) ~kind:"corrupt"
            ~message:"document conversion failed"
        ; refused Empty_document ~kind:"empty_document"
            ~message:"document produced no exportable content"
        ; refused (Output_too_large { bytes = 7 }) ~kind:"output_too_large"
            ~message:"document renderer output exceeded limit (7 bytes)"
        ] )
    ]
;;
