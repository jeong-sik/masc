(** Whole-transcript readers agree on valid rows but have different
    obligations when a complete row is unreadable. *)

open Alcotest
module Store = Masc.Keeper_chat_store

let keeper_name = "transcript-rows"

let with_transcript rows f =
  let base_dir = Filename.temp_dir "chat-rows-" "" in
  Fun.protect
    ~finally:(fun () -> Fs_compat.remove_tree base_dir)
    (fun () ->
      let path = Store.chat_path ~base_dir ~keeper_name in
      Fs_compat.mkdir_p (Filename.dirname path);
      Out_channel.with_open_bin path (fun out -> output_string out rows);
      f ~base_dir ~path)
;;

let first = {|{"id":"a","role":"user","ts":1.0,"content":"\uD83D\uDE00\ntext"}|}
let second = {|{"id":"b","role":"assistant","ts":2.0,"content":"next"}|}
let padded = " \t" ^ second ^ " \r"
let valid = "\n " ^ first ^ "\t\r\n \t\n" ^ padded ^ "\n"

let ids rows = List.map (fun (row : Store.chat_message) -> row.id) rows

let decoded = function
  | Ok rows -> rows
  | Error error -> fail (Store.strict_decode_error_to_string error)
;;

let test_trimmed_slices () =
  with_transcript valid (fun ~base_dir ~path:_ ->
    let rows = Store.load_all ~base_dir ~keeper_name in
    let strict = decoded (Store.load_all_result ~base_dir ~keeper_name) in
    check (list string) "order without blanks" [ "a"; "b" ] (ids strict);
    check bool "both readers agree" true (rows = strict);
    match strict with
    | [ a; b ] ->
      check string "escaped first row" "😀\ntext" a.content;
      check string "next row" "next" b.content
    | _ -> fail "expected two rows")
;;

let broken = first ^ "\n \r\n" ^ {| {"id":"broken\nrow","content":[ |} ^ "\n" ^ second ^ "\n"

let syntax_drops () =
  let module Metrics = Masc.Otel_metric_store in
  let reason = Read_drop_reason.to_wire Read_drop_reason.Json_syntax_error in
  Metrics.metric_value_or_zero Metrics.metric_persistence_read_drops
    ~labels:[ "surface", "keeper_chat_store"; "reason", reason ] ()
;;

let test_invalid_slice () =
  with_transcript broken (fun ~base_dir ~path ->
    let before = syntax_drops () in
    check (list string) "the permissive read resumes at the next row" [ "a"; "b" ]
      (ids (Store.load_all ~base_dir ~keeper_name));
    check (float 0.) "one syntax drop" (before +. 1.) (syntax_drops ());
    match Store.load_all_result ~base_dir ~keeper_name with
    | Error { location; cause = Store.Invalid_row_contract _ } ->
      check (float 0.) "one more drop on strict replay" (before +. 2.) (syntax_drops ());
      check string "physical row with blank predecessor" (path ^ ":3") location
    | Error error -> fail (Store.strict_decode_error_to_string error)
    | Ok _ -> fail "strict read skipped a broken row")
;;

let test_filtered_capture () =
  with_transcript valid (fun ~base_dir ~path:_ ->
    let all = decoded (Store.load_captured_result ~select:(fun _ -> true) ~base_dir ~keeper_name) in
    check (list string) "selected order" [ "a"; "b" ] (ids (List.map Store.captured_row_message all));
    let select (row : Store.chat_message) = String.equal row.id "b" in
    match decoded (Store.load_captured_result ~select ~base_dir ~keeper_name) with
    | [ row ] ->
      check string "selected message" "next" (Store.captured_row_message row).content;
      let json = Store.captured_row_to_json row in
      let raw = Yojson.Safe.Util.(json |> member "raw_line" |> to_string) in
      check string "keeps spaces and CR but not LF" padded raw;
      (match Store.captured_row_of_json json with
       | Ok restored ->
         check string "same source after restoration" raw
           Yojson.Safe.Util.(Store.captured_row_to_json restored |> member "raw_line" |> to_string)
       | Error detail -> fail detail)
    | _ -> fail "expected one selected row")
;;

let test_bad_unselected_row () =
  with_transcript broken (fun ~base_dir ~path ->
    let seen = ref [] in
    let select (row : Store.chat_message) =
      seen := row.id :: !seen;
      false
    in
    match Store.load_captured_result ~select ~base_dir ~keeper_name with
    | Error error ->
      check string "validates unselected rows" (path ^ ":3") error.location;
      check (list string) "stops calling the selector on failure" [ "a" ] !seen
    | Ok _ -> fail "capture failed to validate a broken row")
;;

let test_projection_failure_location () =
  let overflow =
    {|{"id":"b","role":"assistant","ts":2.0,"content":"next","source":1e999}|}
  in
  List.iter
    (fun line ->
       with_transcript (first ^ "\n\n" ^ line ^ "\n") (fun ~base_dir ~path ->
         let keep _ = true in
         match Store.load_captured_result ~select:keep ~base_dir ~keeper_name with
         | Error { location; cause = Store.Invalid_row_contract _ } ->
           check string "projection failure names its physical row" (path ^ ":3") location
         | Error error -> fail (Store.strict_decode_error_to_string error)
         | Ok _ -> fail "capture accepted a row it could not project"))
    [ "\012" ^ second ^ "\012"; overflow ]
;;

let test_restored_projection () =
  let restore raw projected =
    Store.captured_row_of_json
      (`Assoc [ "raw_line", `String raw; "projected_line", `String projected ])
  in
  let changed = {|{"id":"a","role":"assistant","ts":2.0,"content":"next"}|} in
  let masked = {|{"id":"b","role":"assistant","ts":2.0,"content":"[masked]"}|} in
  let attached = {|{"id":"b","role":"assistant","ts":2.0,"content":"next","attachments":[]}|} in
  let duplicate = {|{"id":"b","role":"assistant","ts":2.0,"id":"b","content":"next"}|} in
  List.iter
    (fun (label, raw, projected) ->
      match restore raw projected with
      | Ok _ -> fail label
      | Error _ -> ())
    [ "changed identity", second, changed
    ; "removed field", attached, second
    ; "duplicate source ID", duplicate, second
    ; "duplicate projected ID", second, duplicate
    ; "malformed projection", second, "{"
    ];
  match restore padded masked with
  | Ok restored ->
    let message = Store.captured_row_message restored in
    check string "restored identity" "b" message.id;
    check string "restores the projected content" "[masked]" message.content
  | Error detail -> fail detail
;;

let () =
  run "Keeper chat transcript"
    [ ( "read"
      , [ test_case "trimmed slices preserve escapes and order" `Quick test_trimmed_slices
        ; test_case "an invalid slice is local to its physical row" `Quick test_invalid_slice
        ; test_case "selected rows retain exact source bytes" `Quick test_filtered_capture
        ; test_case "capture validates before selection" `Quick test_bad_unselected_row
        ; test_case "projection errors retain the physical line" `Quick test_projection_failure_location
        ; test_case "restoration checks identity and unique fields" `Quick test_restored_projection
        ] ) ]
;;
