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

let test_invalid_slice () =
  with_transcript broken (fun ~base_dir ~path ->
    check (list string) "the permissive read resumes at the next row" [ "a"; "b" ]
      (ids (Store.load_all ~base_dir ~keeper_name));
    match Store.load_all_result ~base_dir ~keeper_name with
    | Error { location; cause = Store.Invalid_row_contract _ } ->
      check string "physical row with blank predecessor" (path ^ ":3") location
    | Error error -> fail (Store.strict_decode_error_to_string error)
    | Ok _ -> fail "strict read skipped a broken row")
;;

let test_filtered_capture () =
  with_transcript valid (fun ~base_dir ~path:_ ->
    let select (row : Store.chat_message) = String.equal row.id "b" in
    match decoded (Store.load_captured_result ~select ~base_dir ~keeper_name) with
    | [ row ] ->
      check string "selected message" "next" (Store.captured_row_message row).content;
      let json = Store.captured_row_to_json row in
      let raw = Yojson.Safe.Util.(json |> member "raw_line" |> to_string) in
      check string "keeps spaces and CR but not LF" padded raw;
      (match Store.captured_row_of_json json with
       | Ok restored ->
         check bool "same source after restoration" true (Store.captured_row_same_source row restored)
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

let () =
  run "Keeper chat transcript"
    [ ( "read"
      , [ test_case "trimmed slices preserve escapes and order" `Quick test_trimmed_slices
        ; test_case "an invalid slice is local to its physical row" `Quick test_invalid_slice
        ; test_case "selected rows retain exact source bytes" `Quick test_filtered_capture
        ; test_case "capture validates before selection" `Quick test_bad_unselected_row
        ] ) ]
;;
