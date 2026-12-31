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

let shown_after after =
  let shown =
    fst
      (Server_dashboard_http_candle_config.compute_unified_diff
         ~before_label:"here"
         ~after_label:"coming"
         ~before:""
         ~after)
  in
  match String.split_on_char '\n' shown with
  | _ :: _ :: _ :: lines -> lines
  | short -> Alcotest.failf "no change is shown: %s" (String.concat "\n" short)
;;

let hidden = {|"[REDACTED]"|}

(* Each text is one a server reads, and each line below it is what is shown. *)
let test_a_secret_is_hidden_where_it_is_written () =
  List.iter
    (fun (where, text, expected) ->
      let text = String.concat "\n" text ^ "\n" in
      (match Toml_line_editor.readable_lines text with
       | Ok (_ : string list * bool) -> ()
       | Error refusal ->
         Alcotest.failf "%s: %s" where (Toml_line_editor.refusal_message refusal));
      Alcotest.(check (list string))
        where
        (List.map (fun line -> "+" ^ line) expected)
        (shown_after text))
    [ ( "after a string in three quotes"
      , [ {|a = { note = """x""", api_key = "S1", port = 1 }|}
        ; {|b = { note = '''it's''', api_key = "S2" }|}
        ]
      , [ {|a = { note = """x""", api_key = |} ^ hidden ^ ", port = 1 }"
        ; {|b = { note = '''it's''', api_key = |} ^ hidden ^ " }"
        ] )
    ; ( "a secret in three quotes"
      , [ {|a = { api_key = """S"1""", port = 1 }|} ]
      , [ "a = { api_key = " ^ hidden ^ ", port = 1 }" ] )
    ; ( "after a string that takes more lines"
      , [ {|a = { note = """x|}; {|y""", api_key = "S1" }|}; "port = 1" ]
      , [ {|a = { note = """x|}; {|y""", api_key = |} ^ hidden ^ " }"; "port = 1" ] )
    ; ( "in a list of tables"
      , [ "rows = ["; {|  { name = "a, b", api_key = "S1" },|}; "]"; "port = 1" ]
      , [ "rows = ["; {|  { name = "a, b", api_key = |} ^ hidden ^ " },"; "]"; "port = 1" ] )
    ; ( "a list of secrets"
      , [ "api_keys = ["; {|  "S1", # S2|}; "]"; "port = 1" ]
      , [ "api_keys = " ^ hidden; "  " ^ hidden; hidden; "port = 1" ] )
    ; ( "a setting left in a comment"
      , [ {|# api_key = "S1"|}; {|port = 1 # was { api_key = "S2" }|}; {|[a] # api_key = "S3"|} ]
      , [ "# api_key = " ^ hidden
        ; "port = 1 # was { api_key = " ^ hidden ^ " }"
        ; "[a] # api_key = " ^ hidden
        ] )
    ; ( "the key of an account"
      , [ "[providers.a.credentials] # mine"
        ; {|type = "inline"|}
        ; {|value = "S1"|}
        ; {|# value = "S2"|}
        ; "[providers.b]"
        ; {|credentials.type = "inline"|}
        ; {|credentials . "value" = "S3"|}
        ]
      , [ "[providers.a.credentials] # mine"
        ; {|type = "inline"|}
        ; "value = " ^ hidden
        ; "# value = " ^ hidden
        ; "[providers.b]"
        ; {|credentials.type = "inline"|}
        ; {|credentials . "value" = |} ^ hidden
        ] )
    ; ( "an account left in comments"
      , [ "[a]"
        ; "# [providers.a.credentials]"
        ; {|# type = "inline"|}
        ; {|# value = "S1"|}
        ; {|value = "shown"|}
        ; "[b]"
        ; {|# value = "shown"|}
        ]
      , [ "[a]"
        ; "# [providers.a.credentials]"
        ; {|# type = "inline"|}
        ; "# value = " ^ hidden
        ; {|value = "shown"|}
        ; "[b]"
        ; {|# value = "shown"|}
        ] )
    ; ( "a note in brackets between an account and its key"
      , [ "# [providers.a.credentials]"
        ; "# [optional]"
        ; {|# value = "S1"|}
        ; ""
        ; {|# value = "shown"|}
        ]
      , [ "# [providers.a.credentials]"
        ; "# [optional]"
        ; "# value = " ^ hidden
        ; ""
        ; {|# value = "shown"|}
        ] )
    ; ( "what an account sends in its headers"
      , [ "[providers]"
        ; {|c = { headers = { X-Custom = "S4" }, display-name = "shown" }|}
        ; "[providers.a.headers]"
        ; {|X-Custom = "S1"|}
        ; "[providers.b]"
        ; {|headers = { X-Custom = "S2", "X.Other" = "S3" }|}
        ; {|display-name = "shown"|}
        ]
      , [ "[providers]"
        ; "c = { headers = { X-Custom = " ^ hidden ^ {| }, display-name = "shown" }|}
        ; "[providers.a.headers]"
        ; "X-Custom = " ^ hidden
        ; "[providers.b]"
        ; "headers = { X-Custom = " ^ hidden ^ {|, "X.Other" = |} ^ hidden ^ " }"
        ; {|display-name = "shown"|}
        ] )
    ; ( "tables in a list, one after the other"
      , [ "rows = ["; {|  { credentials.value = "S1" }, { value = "shown" },|}; "]" ]
      , [ "rows = ["; "  { credentials.value = " ^ hidden ^ {| }, { value = "shown" },|}; "]" ] )
    ; ( "the rest of the table a key is in"
      , [ "[providers.a.credentials]"; {|type = "file"|}; {|path = "~/a.json"|} ]
      , [ "[providers.a.credentials]"; {|type = "file"|}; {|path = "~/a.json"|} ] )
    ; ( "what is not a secret"
      , [ {|a = { note = "api_key = 1, }", port = 1 } # as it is|} ]
      , [ {|a = { note = "api_key = 1, }", port = 1 } # as it is|} ] )
    ]
;;

(* The settings screen asks with the whole key. *)
let test_a_whole_key () =
  List.iter
    (fun (key, expected) ->
      Alcotest.(check bool)
        key
        expected
        (Masc.Config_schema_projection.is_secret_key ~table:[] key))
    [ "providers.a.credentials.value", true
    ; {|providers."a.b".credentials.value|}, true
    ; "providers.a.credentials.type", false
    ; "providers.a.credentials.path", false
    ; "providers.a.value", false
    ; "providers.a.headers.X-Custom", true
    ; "providers.a.headers", false
    ; "tui.headers.X-Custom", false
    ; "providers.a.api_key", true
    ]
;;

(* TOML does not read this line. It is shown all the same. *)
let test_a_secret_after_an_open_table () =
  Alcotest.(check (list string))
    "neither value is shown"
    [ "+a = { password = " ^ hidden ]
    (shown_after {|a = { password = "S1" # api_key = "S2" }|})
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
        ; Alcotest.test_case
            "a secret is hidden where it is written"
            `Quick
            test_a_secret_is_hidden_where_it_is_written
        ; Alcotest.test_case "a whole key" `Quick test_a_whole_key
        ; Alcotest.test_case
            "a secret after an open table"
            `Quick
            test_a_secret_after_an_open_table
        ] )
    ]
;;
