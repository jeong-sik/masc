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

let () =
  run "Keeper chat transcript"
    [ ( "read"
      , [ test_case "trimmed slices preserve escapes and order" `Quick test_trimmed_slices
        ; test_case "an invalid slice is local to its physical row" `Quick test_invalid_slice
        ] ) ]
;;
