module Diff = Masc.Line_diff

let patched before hunks =
  let from start stop =
    List.filteri (fun index (_ : string) -> index >= start && index < stop) before
  in
  let at, parts =
    List.fold_left
      (fun (at, parts) (hunk : Diff.hunk) ->
        let start = if hunk.old_count = 0 then hunk.old_start else hunk.old_start - 1 in
        let written =
          List.filter_map
            (function
              | Diff.Context { text; _ } | Diff.Added { text; _ } -> Some text
              | Diff.Removed _ -> None)
            hunk.lines
        in
        start + hunk.old_count, written :: from at start :: parts)
      (0, [])
      hunks
  in
  List.concat (List.rev (from at (List.length before) :: parts))
;;

let rec common before after =
  match before, after with
  | [], _ | _, [] -> 0
  | first :: rest, other :: others ->
    if String.equal first other
    then 1 + common rest others
    else Int.max (common rest after) (common before others)
;;

(* Every text of up to four lines out of three. *)
let texts =
  let longer shorter =
    List.concat_map (fun text -> List.map (fun line -> line :: text) [ "a"; "b"; "c" ]) shorter
  in
  let one = longer [ [] ] in
  let two = longer one in
  let three = longer two in
  ([] :: one) @ two @ three @ longer three
;;

let test_every_small_pair () =
  List.iter
    (fun before ->
      List.iter
        (fun after ->
          let hunks, added, removed =
            Diff.hunks ~before:(Array.of_list before) ~after:(Array.of_list after)
          in
          let shown = String.concat "" before ^ " to " ^ String.concat "" after in
          if patched before hunks <> after then Alcotest.fail (shown ^ " is not rebuilt");
          let kept = common before after in
          if removed <> List.length before - kept || added <> List.length after - kept
          then Alcotest.fail (shown ^ " shows more lines than change"))
        texts)
    texts
;;

(* As long as the runtime.toml of a server in use. *)
let test_a_long_file_changed_at_both_ends () =
  let lines = 4_656 in
  let text ~key ~last =
    List.init lines (fun index ->
      if index = 0
      then Printf.sprintf "api_key = %S" key
      else if index = lines - 1
      then Printf.sprintf "last = %d" last
      else Printf.sprintf "setting_%d = 1" index)
    |> String.concat "\n"
  in
  let shown, hunks =
    Server_dashboard_http_candle_config.compute_unified_diff
      ~before_label:"here"
      ~after_label:"coming"
      ~before:(text ~key:"first-key" ~last:1)
      ~after:(text ~key:"second-key" ~last:2)
  in
  Alcotest.(check int) "two places" 2 (List.length hunks);
  Alcotest.(check (list string))
    "only the lines around them, and no key"
    [ "--- here"
    ; "+++ coming"
    ; "@@ -1,4 +1,4 @@"
    ; "-api_key = \"[REDACTED]\""
    ; "+api_key = \"[REDACTED]\""
    ; " setting_1 = 1"
    ; " setting_2 = 1"
    ; " setting_3 = 1"
    ; "@@ -4653,4 +4653,4 @@"
    ; " setting_4652 = 1"
    ; " setting_4653 = 1"
    ; " setting_4654 = 1"
    ; "-last = 1"
    ; "+last = 2"
    ]
    (String.split_on_char '\n' shown)
;;

let test_the_same_text () =
  Alcotest.(check bool)
    "nothing is shown"
    true
    (Server_dashboard_http_candle_config.compute_unified_diff
       ~before_label:"here"
       ~after_label:"coming"
       ~before:"a = 1\n"
       ~after:"a = 1\n"
     = ("", []))
;;

let () =
  Alcotest.run
    "line diff"
    [ ( "hunks"
      , [ Alcotest.test_case "every small pair" `Quick test_every_small_pair
        ; Alcotest.test_case
            "a long file changed at both ends"
            `Quick
            test_a_long_file_changed_at_both_ends
        ; Alcotest.test_case "the same text" `Quick test_the_same_text
        ] )
    ]
;;
