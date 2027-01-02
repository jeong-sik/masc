(** What a Keeper is told about a name or a file, for each way the sandbox can
    answer. The programs' output is given here; that the real programs give it
    is [test_keeper_code_lookup_in_image]. *)

module Answer = Masc.Keeper_code_lookup
module Lookup = Masc.Keeper_sandbox_code_lookup
module Read = Masc.Keeper_sandbox_tree_read

let root = "/keeper"
let repo = root ^ "/repo"
let budget_sec = 15.0
let folder = repo ^ "\000d\000"

(* A sandbox that gives these answers in turn. [asked] holds each command's
   operands, after the script. *)
let sandbox answers =
  let left = ref answers in
  let asked = ref [] in
  let run ~timeout_sec:_ argv =
    asked := List.drop 4 argv :: !asked;
    match !left with
    | [] -> Alcotest.fail "the sandbox was asked once more than expected"
    | answer :: rest ->
      left := rest;
      answer
  in
  run, asked
;;

let finished output = Ok (Lookup.exit_of_ending Lookup.Finished, output)
let stopped output = Ok (Lookup.exit_of_ending Lookup.Out_of_time, output)
let refused refusal = Ok (Lookup.exit_of_refusal refusal, "")

let found hits =
  folder
  ^ String.concat
      ""
      (List.map (fun (file, line) -> Printf.sprintf "./%s\000%d:alpha\n" file line) hits)
;;

(* What Ctags prints for a file it reads: a row for the file, and one for
   each definition. *)
let read_file definitions =
  String.concat
    ""
    ({|{"_type": "tag", "name": "file", "line": 1, "extras": "inputFile"}|}
     :: List.map
          (fun (name, line) -> Printf.sprintf {|%s{"_type": "tag", "name": "%s", "line": %d}|} "\n" name line)
          definitions)
  ^ "\n=\n"
;;

let unread_file = "=\n"

(* The lines asked for around a definition, from the first line of a file. *)
let window lines = String.concat "\n" lines ^ "\n\000"

let by_name run =
  match Answer.by_name ~run ~budget_sec ~root ~path:repo ~symbol:"alpha" with
  | Ok text -> text
  | Error _ -> Alcotest.fail "a name that was found was not answered"
;;

let position text part =
  match String_util.find_substring text part with
  | Some at -> at
  | None -> Alcotest.failf "%S is not in the answer:\n%s" part text
;;

let says text part = ignore (position text part)

let silent_on text part =
  Alcotest.(check bool)
    (Printf.sprintf "%S is not in the answer:\n%s" part text)
    false
    (String_util.contains_substring text part)
;;

let in_order text parts =
  let places = List.map (position text) parts in
  Alcotest.(check (list int)) ("in this order:\n" ^ text) (List.sort Int.compare places) places
;;

let test_definitions_come_before_uses () =
  let run, _ =
    sandbox
      [ finished
          (found
             [ "test/test_a.ml", 3; "lib/a.ml", 2; "lib/a.ml", 5; "lib/a.mli", 1; "lib/b.ml", 7 ])
        (* The files are read in the order shown: interface, the rest by
           name, tests. *)
      ; finished
          (folder
           ^ read_file [ "A", 1; "alpha", 1 ]
           ^ read_file [ "A", 1; "alpha", 2; "beta", 5 ]
           ^ read_file [ "other", 1 ]
           ^ read_file [])
      ; finished
          (folder
           ^ window
               [ "val alpha : int ->"; "  string"; "(** Turns a number"; "    into text. *)"; ""; "val beta : int" ]
           ^ window [ "(* top *)"; "let alpha n ="; "  string_of_int n" ])
      ]
  in
  let text = by_name run in
  in_order
    text
    [ "repo/lib/a.mli:1 val alpha : int -> string"
    ; "Turns a number into text."
    ; "repo/lib/a.ml:2 let alpha n ="
    ; "repo/lib/a.ml: 5"
    ; "repo/lib/b.ml: 7"
    ; "repo/test/test_a.ml: 3"
    ];
  silent_on text "string_of_int";
  silent_on text "val beta"
;;

(* A comment that ends right above a declaration is about it. *)
let test_a_comment_above_is_read () =
  let run, _ =
    sandbox
      [ finished (found [ "a.ts", 5 ])
      ; finished (folder ^ read_file [ "alpha", 5 ])
      ; finished
          (folder
           ^ window
               [ "import x"
               ; "/**"
               ; " * Names the"
               ; " * first one. */"
               ; "export function alpha("
               ; "  value: string,"
               ; "): string {"
               ; "  return value"
               ])
      ]
  in
  let text = by_name run in
  says text "export function alpha( value: string, ): string {";
  says text "Names the first one.";
  silent_on text "return value"
;;

(* What is told of [alpha], defined on this line of a file that reads so. *)
let told_of ~file ~line lines =
  let run, _ =
    sandbox
      [ finished (found [ file, line ])
      ; finished (folder ^ read_file [ "alpha", line ])
      ; finished (folder ^ window lines)
      ]
  in
  by_name run
;;

let test_another_definitions_comment_is_not_borrowed () =
  let others = "Not this one." in
  let borrowed ~file ~line lines = silent_on (told_of ~file ~line lines) others in
  (* A plain comment is all that stands above it. *)
  borrowed ~file:"a.ml" ~line:4
    [ "(** Not this one. *)"; "let other n = n"; "(* A helper. *)"; "let alpha n = n" ];
  borrowed ~file:"a.ts" ~line:4
    [ "/** Not this one. */"; "function other() {}"; "/* A helper. */"; "function alpha() {" ];
  borrowed ~file:"a.ts" ~line:2
    [ "/** Not this one. */ function other() {} /* A helper. */"; "function alpha() {" ];
  borrowed ~file:"a.ml" ~line:3
    [ "(** Not this one. *)"; "let other = 1 (* A helper. *)"; "let alpha = 2" ];
  (* A comment between two definitions, with no blank line to say whose. *)
  borrowed ~file:"a.ml" ~line:1 [ "let alpha = 1"; "(** Not this one. *)"; "let other = 2" ];
  borrowed ~file:"a.mli" ~line:3 [ "val other : int"; "(** Not this one. *)"; "val alpha : int" ]
;;

let test_its_own_comment_is_told () =
  let own ~file ~line lines = says (told_of ~file ~line lines) "This one." in
  own ~file:"a.ml" ~line:3 [ "let other = 1"; "(** This one. *)"; "let alpha = 2" ];
  own ~file:"a.mli" ~line:4 [ "val other : int"; ""; "(** This one. *)"; "val alpha : int" ];
  own ~file:"a.py" ~line:1 [ "def alpha(n):"; {|    """This one."""|}; "    return n" ];
  (* Set deeper than the fields, a comment is about the one above it. *)
  let field =
    told_of ~file:"a.mli" ~line:4
      [ "type t ="
      ; "  { other : int"
      ; "      (** The other. *)"
      ; "  ; alpha : int"
      ; "      (** This one. *)"
      ; "  ; last : int"
      ; "  }"
      ]
  in
  says field "This one.";
  silent_on field "The other.";
  silent_on (told_of ~file:"a.ml" ~line:2 [ "(*******)"; "let alpha = 1" ]) "***"
;;

let test_an_unrecognised_definition_is_not_denied () =
  let run, _ =
    sandbox [ finished (found [ "a.ml", 4; "notes.txt", 1 ]); finished (folder ^ read_file [] ^ unread_file) ]
  in
  let text = by_name run in
  says text "repo/a.ml: 4";
  says text "repo/notes.txt: 1"
;;

let test_no_text_asks_nothing_more () =
  let run, asked = sandbox [ finished folder ] in
  says (by_name run) "repo";
  Alcotest.(check int) "one command" 1 (List.length !asked)
;;

(* Nothing found so far is not nothing there. *)
(* Ctags gives TypeScript's type names wherever [type] stands before them. *)
let test_a_listed_type_is_not_a_definition () =
  let answer ?(cut = false) ?(pattern = true) ?(following = []) ?source line =
    let escaped =
      String.to_seq line
      |> Seq.concat_map (function
        | ('/' | '\\') as c -> List.to_seq [ '\\'; c ]
        | c -> Seq.return c)
      |> String.of_seq
    in
    let row =
      let fields =
        [ "_type", `String "tag"
        ; "name", `String "alpha"
        ; "language", `String "TypeScript"
        ; "line", `Int 1
        ; "kind", `String "alias"
        ]
      in
      `Assoc
        (if pattern
         then ("pattern", `String ("/^" ^ escaped ^ if cut then "/" else "$/")) :: fields
         else fields)
      |> Yojson.Safe.to_string
    in
    let run, _ =
      sandbox
        [ finished (found [ "a.ts", 1 ])
        ; finished
            (folder
             ^ {|{"_type": "tag", "name": "a.ts", "line": 1, "extras": "inputFile"}|}
             ^ "\n"
             ^ row
             ^ "\n=\n")
        ; finished (folder ^ window (Option.value source ~default:line :: following))
        ]
    in
    by_name run
  in
  List.iter
    (fun line -> says (answer line) "repo/a.ts:1 ")
    [ "export type alpha = string"
    ; "type alpha<T> = T[]"
    ; "  type alpha = string"
    ; "export type\talpha /* so far */ = string"
    ; "export type alphabet = string; export type alpha = string"
    ; "/* type alphabet */ export type alpha = string"
    ; "/* prototype alpha */ export type alpha = string"
    ; "type alpha<T extends (s: string) => Array<string>> = T"
    ];
  List.iter
    (fun line -> says (answer ~following:[ "    = string" ] line) "repo/a.ts:1 ")
    [ "export type alpha"; "type alpha // see below"; "  type alpha" ];
  says (answer ~pattern:false "type alpha = string") "repo/a.ts:1 ";
  says (answer ~pattern:false "type alpha" ~following:[ "} from './a'" ]) "repo/a.ts: 1";
  says (answer "type alpha" ~following:[ "export type alpha = string" ]) "repo/a.ts: 1";
  says
    (answer ~source:"import type alpha from './changed'" "export type alpha = string")
    "repo/a.ts: 1";
  let listed ?cut line = says (answer ?cut line) "repo/a.ts: 1" in
  List.iter
    (fun line -> listed line)
    [ "import { type alpha } from './a'"
    ; "import type alpha from './a'"
    ; "  type alpha,"
    ; "  type alpha"
    ; "import { beta, type alpha"
    ; "  type alpha as beta,"
    ; "const text = 'type alpha = string'"
    ; "import { type alpha } from './type alpha = string'"
    ; "type alpha /* not a definition = */"
    ; "type alpha<T extends { p: '>' }>"
    ; "export type Alphas = readonly alpha[]"
    ];
  listed ~cut:true "export type alpha"
;;

let test_a_stopped_search_does_not_deny () =
  let whole, _ = sandbox [ finished folder ] in
  let partial, _ = sandbox [ stopped folder ] in
  let first_line text = List.hd (String.split_on_char '\n' text) in
  Alcotest.(check bool)
    "the answer starts otherwise"
    false
    (String.equal (first_line (by_name whole)) (first_line (by_name partial)))
;;

let test_many_files_are_told_apart_in_part () =
  let extra = 30 in
  let sources = List.init Answer.files_told_apart (Printf.sprintf "lib/f%03d.ml") in
  let tests = List.init extra (Printf.sprintf "test/t%03d.ml") in
  let run, asked =
    sandbox
      [ finished (found (List.map (fun file -> file, 1) (tests @ sources)))
      ; finished (folder ^ String.concat "" (List.map (fun _ -> read_file []) sources))
      ]
  in
  let text = by_name run in
  (match !asked with
   | [ tagged; _ ] ->
     Alcotest.(check (list string))
       "the tests are what is left out"
       (List.map (fun file -> "./" ^ file) sources)
       (List.drop 3 tagged)
   | _ -> Alcotest.fail "expected one search and one listing");
  says text (string_of_int (Answer.files_told_apart + extra))
;;

let test_a_cut_search_gives_a_lower_bound () =
  let row = "./a.ml\0001:alpha\n" in
  let rows = String.concat "" (List.init ((Lookup.search_max_bytes / String.length row) + 1) (fun _ -> row)) in
  let whole, _ = sandbox [ finished (folder ^ row); finished (folder ^ read_file []) ] in
  let cut, _ = sandbox [ finished (folder ^ rows); finished (folder ^ read_file []) ] in
  silent_on (by_name whole) "at least";
  says (by_name cut) "at least"
;;

(* What was found before the program was stopped is still told. *)
let test_a_listing_at_its_size_limit_keeps_what_it_read () =
  let run, _ =
    sandbox
      [ finished (found [ "a.ml", 1; "b.ml", 2 ])
      ; finished
          (folder ^ read_file [ "alpha", 1 ] ^ String.make Lookup.tags_max_bytes ' ')
      ; finished (folder ^ window [ "let alpha = 1" ])
      ]
  in
  let text = by_name run in
  says text "repo/a.ml:1 let alpha = 1";
  says text "repo/b.ml: 2";
  says text "1 file not looked at"
;;

let test_a_stopped_listing_keeps_what_it_read () =
  let run, _ =
    sandbox
      [ finished (found [ "a.ml", 1; "b.ml", 1; "c.ml", 1; "d.ml", 1 ])
      ; stopped (folder ^ read_file [ "alpha", 1 ] ^ read_file [] ^ {|{"_type": "tag", "name": "al|})
      ; finished (folder ^ window [ "let alpha = 1" ])
      ]
  in
  let text = by_name run in
  in_order text [ "repo/a.ml:1 let alpha = 1"; "repo/b.ml: 1"; "repo/c.ml: 1"; "repo/d.ml: 1" ];
  (* c.ml and d.ml, which nobody looked into. *)
  says text "2 files"
;;

let test_without_ctags_the_places_are_told () =
  let run, _ = sandbox [ finished (found [ "a.ml", 4 ]); refused Lookup.Ctags_missing ] in
  let text = by_name run in
  in_order text [ "repo/a.ml: 4"; "Universal Ctags" ]
;;

let test_no_time_left_still_answers () =
  let run, asked = sandbox [ finished (found [ "a.ml", 4 ]) ] in
  match
    Answer.by_name ~run ~budget_sec:(Lookup.shortest_run_sec /. 2.) ~root ~path:repo ~symbol:"alpha"
  with
  | Error _ -> Alcotest.fail "the places were found"
  | Ok text ->
    says text "repo/a.ml: 4";
    Alcotest.(check int) "nothing is started without time for it" 1 (List.length !asked)
;;

let test_the_sandbox_refusal_reaches_the_caller () =
  let run, _ = sandbox [ refused Lookup.Outside_root ] in
  match Answer.by_name ~run ~budget_sec ~root ~path:repo ~symbol:"alpha" with
  | Error (Answer.Lane (Read.Refused Lookup.Outside_root)) -> ()
  | Ok _ | Error _ -> Alcotest.fail "a place outside the root was answered for"
;;

(* --- a file's outline --- *)

let file = repo ^ "/a.ml\000f\000"
let outline run = Answer.outline ~run ~budget_sec ~root ~path:(repo ^ "/a.ml")

let test_an_outline_is_what_the_lines_say () =
  let run, _ =
    sandbox
      [ finished
          (file
           ^ read_file [ "A", 1; "t", 2; "left", 2; "alpha", 4 ]
           ^ "\000(* top *)\ntype t = { left : int }\n\nlet alpha n =\n  n\n")
      ]
  in
  match outline run with
  | Error _ -> Alcotest.fail "a file Ctags reads has an outline"
  | Ok text ->
    Alcotest.(check (list string))
      "each line once, and no name the file does not write"
      [ "repo/a.ml"; "2: type t = { left : int }"; "4: let alpha n =" ]
      (String.split_on_char '\n' text)
;;

let test_aliases_use_source_in_the_outline () =
  let ts = repo ^ "/types.ts" in
  let tag line name =
    Yojson.Safe.to_string
      (`Assoc
         [ "_type", `String "tag"
         ; "kind", `String "alias"
         ; "language", `String "TypeScript"
         ; "line", `Int line
         ; "name", `String name
         ])
  in
  let tags =
    String.concat
      "\n"
      [ {|{"_type": "tag", "name": "types.ts", "line": 1, "extras": "inputFile"}|}
      ; tag 2 "alpha"
      ; tag 4 "beta"
      ; tag 6 "gamma"
      ; tag 17 "beyond"
      ; "=\n"
      ]
  in
  let source = "import {\ntype alpha\n} from './words'\n  type beta\n  = number\nconst word = 'type gamma = number'\n" in
  let read source =
    let run, _ = sandbox [ finished (ts ^ "\000f\000" ^ tags ^ "\000" ^ source) ] in
    match Answer.outline ~run ~budget_sec ~root ~path:ts with
    | Error _ -> Alcotest.fail "the sandbox supplied a readable outline"
    | Ok text -> text
  in
  let text = read source in
  says text "type beta";
  says text "3 TypeScript alias tags";
  List.iter (silent_on text) [ "alpha"; "gamma"; "beyond" ];
  let cut = read "import {\ntype alpha\n} from './words'\nexport type beta<\n" in
  says cut "4 TypeScript alias tags";
  silent_on cut "Ctags found no definition";
  silent_on cut "type beta"
;;

let test_uncertain_aliases_cannot_displace_a_declaration () =
  let tagged ~line ~pattern =
    let row =
      Yojson.Safe.to_string
        (`Assoc
           [ "_type", `String "tag"
           ; "kind", `String "alias"
           ; "language", `String "TypeScript"
           ; "pattern", `String pattern
           ; "line", `Int line
           ; "name", `String "alpha"
           ])
    in
    {|{"_type":"tag","extras":"inputFile","name":"file","line":1}|} ^ "\n" ^ row ^ "\n=\n"
  in
  let lookup ?refuse_at ?(served = ref 0) sources =
    let run, _ =
      sandbox
        [ finished (found (List.map (fun (path, _) -> path, 1) sources))
        ; finished
            (folder
             ^ String.concat ""
                 (List.map
                    (fun (_, (first, _)) -> tagged ~line:1 ~pattern:("/^" ^ first ^ "$/"))
                    sources))
        ]
    in
    let calls = ref 0 and asked = ref [] in
    let run ~timeout_sec argv =
      incr calls;
      if !calls < 3 then run ~timeout_sec argv
      else (
        let rec read = function
          | [] -> []
          | file :: _first :: _last :: rest ->
            let base = Filename.basename file in
            let first, following = List.assoc base sources in
            let here = window (first :: following) in
            asked := base :: !asked;
            here :: read rest
          | [ _ ] | [ _; _ ] -> Alcotest.fail "each source window needs a file and bounds"
        in
        let windows = read (List.drop 6 argv) in
        if refuse_at = Some (!calls - 2)
        then refused Lookup.Path_missing
        else (
          served := !served + List.length windows;
          finished (folder ^ String.concat "" windows)))
    in
    let answer = by_name run in
    answer, List.rev !asked, !calls
  in
  let uses =
    List.init 8 (fun i -> Printf.sprintf "a%d.ts" i, ("type alpha", [ "} from './z'" ]))
  in
  let paths = List.map fst uses in
  let named source = uses @ [ "z.ts", source ] in
  let text, asked, calls = lookup (named ("export type alpha = number", [])) in
  Alcotest.(check int) "one source read for nine candidates" 3 calls;
  Alcotest.(check (list string)) "read likely definitions first" ("z.ts" :: paths) asked;
  says text "repo/z.ts:1 export type alpha";
  says text "repo/a0.ts: 1";
  let many = named ("export type alpha<", [ " T extends string"; "> = T[]" ]) in
  let text, asked, calls = lookup many in
  Alcotest.(check int) "a single batch includes the multiline definition" 3 calls;
  Alcotest.(check (list string)) "each candidate is asked once" (paths @ [ "z.ts" ]) asked;
  says text "repo/z.ts:1 export type alpha";
  says text "8 other lines";
  says text "8 TypeScript alias tags";
  let failed, _, calls = lookup ~refuse_at:1 many in
  Alcotest.(check int) "stop after the first refusal" 3 calls;
  says failed "9 other lines";
  says failed "9 lines with possible TypeScript aliases";
  silent_on failed "No assignment was confirmed";
  says failed "place changed";
  let declarations = List.map (fun path -> path, ("type alpha = number", [])) paths in
  let text, asked, calls = lookup declarations in
  Alcotest.(check int) "stop at six confirmed definitions" 3 calls;
  Alcotest.(check (list string)) "no read for undisplayed candidates" (List.take 6 paths) asked;
  says text "2 lines with possible TypeScript aliases";
  let imports =
    List.init 147 (fun i -> Printf.sprintf "u%03d.ts" i, ("type alpha", [ "} from './z'" ]))
  in
  let six = List.take 5 declarations @ imports @ [ "z.ts", ("export type alpha", [ " = string" ]) ] in
  let text, asked, calls = lookup six in
  Alcotest.(check bool) "at most four source reads with only one display slot left" true (calls - 2 <= 4);
  Alcotest.(check (list string)) "still reads each candidate once" (List.map fst six) asked;
  says text "repo/z.ts:1 export type alpha";
  says text "147 other lines";
  let served = ref 0 in
  let partial, _, calls = lookup ~served ~refuse_at:2 six in
  Alcotest.(check int) "no further source reads after a failed second batch" 4 calls;
  says partial "repo/a0.ts:1 type alpha";
  says partial "148 other lines";
  says partial "place changed";
  says partial (Printf.sprintf "%d lines with possible TypeScript aliases" (List.length six - !served));
  says partial (Printf.sprintf "%d TypeScript alias tags" (!served - 5));
  silent_on partial "repo/z.ts:1 ";
  let unshown = List.init 8 (fun i -> Printf.sprintf "d%d.ts" i, ("type alpha", [ " = string" ])) in
  let text, _, calls = lookup unshown in
  Alcotest.(check int) "one source read confirms all eight aliases" 3 calls;
  says text "repo/d5.ts:1 type alpha";
  silent_on text "repo/d6.ts:1 type alpha";
  says text "and 2 definitions more";
  says text "It appears nowhere else."
;;

let test_many_alias_hits_in_one_file_are_bounded () =
  let n = Answer.files_told_apart + 7 in
  let lines = List.init n (fun i -> i + 1) in
  let row line =
    Printf.sprintf
      {|{"_type":"tag","name":"alpha","kind":"alias","language":"TypeScript","line":%d}|}
      line
  in
  let tags =
    {|{"_type":"tag","extras":"inputFile","name":"many.ts","line":1}|}
    ^ "\n" ^ String.concat "\n" (List.map row lines) ^ "\n=\n"
  in
  let run, initial =
    sandbox
      [ finished (found (List.map (fun line -> "many.ts", line) lines))
      ; finished (folder ^ tags)
      ]
  in
  let windows = ref 0 in
  let run ~timeout_sec argv =
    if List.length !initial < 2 then run ~timeout_sec argv
    else (
      let count = List.length (List.drop 6 argv) / 3 in
      windows := !windows + count;
      (* The file disappeared after Ctags saw it. No excerpt was read. *)
      finished (folder ^ String.make count '\000'))
  in
  let text = by_name run in
  Alcotest.(check int) "a bounded number of windows" Answer.files_told_apart !windows;
  says text (Printf.sprintf "%d lines with possible TypeScript aliases" n);
  says text (Printf.sprintf "%d other lines" n);
  silent_on text "No assignment was confirmed"
;;

let test_an_outline_needs_ctags () =
  let without, _ = sandbox [ refused Lookup.Ctags_missing ] in
  (match outline without with
   | Error (Answer.Lane (Read.Refused Lookup.Ctags_missing)) -> ()
   | Ok _ | Error _ -> Alcotest.fail "an outline without Ctags");
  let unknown, _ = sandbox [ finished (file ^ unread_file ^ "\000text\n") ] in
  (match outline unknown with
   | Error (Answer.Unknown_language _) -> ()
   | Ok _ | Error _ -> Alcotest.fail "a file Ctags does not read has no outline");
  let slow, _ = sandbox [ stopped (file ^ "\000let alpha = 1\n") ] in
  match outline slow with
  | Error (Answer.Outline_unfinished Lookup.Out_of_time) -> ()
  | Ok _ | Error _ -> Alcotest.fail "a file Ctags did not finish has no outline"
;;

let by_name_structured ?(exclude_confidential = false) run =
  match
    Answer.by_name_structured ~exclude_confidential ~run ~budget_sec ~root ~path:repo ~symbol:"alpha"
  with
  | Ok result -> result
  | Error _ -> Alcotest.fail "a name that was found was not answered"
;;

let test_by_name_structured_returns_typed_definitions_and_other_places () =
  let run, _ =
    sandbox
      [ finished
          (found
             [ "test/test_a.ml", 3; "lib/a.ml", 2; "lib/a.ml", 5; "lib/a.mli", 1; "lib/b.ml", 7 ])
      ; finished
          (folder
           ^ read_file [ "A", 1; "alpha", 1 ]
           ^ read_file [ "A", 1; "alpha", 2; "beta", 5 ]
           ^ read_file [ "other", 1 ]
           ^ read_file [])
      ; finished
          (folder
           ^ window
               [ "val alpha : int ->"; "  string"; "(** Turns a number"; "    into text. *)"; ""; "val beta : int" ]
           ^ window [ "(* top *)"; "let alpha n ="; "  string_of_int n" ])
      ]
  in
  let result = by_name_structured run in
  Alcotest.(check string) "symbol" "alpha" result.symbol;
  Alcotest.(check string) "place" "repo" result.place;
  Alcotest.(check bool) "not truncated" false result.truncated;
  Alcotest.(check bool) "search not truncated" false result.search_truncated;
  Alcotest.(check bool) "definitions complete" true result.definitions_complete;
  Alcotest.(check (list string)) "no notes" [] result.notes;
  let def_tuple (d : Answer.definition_entry) = d.path, d.line, d.declaration, d.comment in
  Alcotest.(check (list (pair string (pair int (pair (option string) (option string))))))
    "typed definitions with declaration and comment"
    [ "repo/lib/a.mli", (1, (Some "val alpha : int -> string", Some "Turns a number into text."))
    ; "repo/lib/a.ml", (2, (Some "let alpha n =", None))
    ]
    (List.map
       (fun d ->
          let p, l, decl, comm = def_tuple d in
          p, (l, (decl, comm)))
       result.definitions);
  Alcotest.(check (list (pair string (list int))))
    "other places exclude definition lines and put tests last"
    [ "repo/lib/a.ml", [ 5 ]
    ; "repo/lib/b.ml", [ 7 ]
    ; "repo/test/test_a.ml", [ 3 ]
    ]
    (List.map (fun (o : Answer.other_file_hits) -> o.path, o.lines) result.other_places);
  let formatted = Answer.format_by_name result in
  in_order
    formatted
    [ "repo/lib/a.mli:1 val alpha : int -> string"
    ; "Turns a number into text."
    ; "repo/lib/a.ml:2 let alpha n ="
    ; "repo/lib/a.ml: 5"
    ; "repo/lib/b.ml: 7"
    ; "repo/test/test_a.ml: 3"
    ]
;;

let test_by_name_structured_distinguishes_complete_zero_defs_from_incomplete_ctags () =
  (* 1. Complete lookup with zero hits *)
  let empty_run, _ = sandbox [ finished folder ] in
  let empty = by_name_structured empty_run in
  Alcotest.(check int) "zero hits: no definitions" 0 (List.length empty.definitions);
  Alcotest.(check int) "zero hits: no other places" 0 (List.length empty.other_places);
  Alcotest.(check bool) "zero hits: not truncated" false empty.truncated;
  Alcotest.(check bool) "zero hits: definitions complete" true empty.definitions_complete;
  Alcotest.(check (list string)) "zero hits: no notes" [] empty.notes;
  (* 2. Complete lookup with hits but genuinely zero definitions *)
  let zero_defs_run, _ =
    sandbox [ finished (found [ "a.ml", 4 ]); finished (folder ^ read_file []) ]
  in
  let zero_defs = by_name_structured zero_defs_run in
  Alcotest.(check int) "normal zero defs: no definitions" 0 (List.length zero_defs.definitions);
  Alcotest.(check int) "normal zero defs: 1 other file" 1 (List.length zero_defs.other_places);
  Alcotest.(check bool) "normal zero defs: truncated=false" false zero_defs.truncated;
  Alcotest.(check bool)
    "normal zero defs: definitions_complete=true" true zero_defs.definitions_complete;
  (* 3. Stopped search with zero hits *)
  let stopped_run, _ = sandbox [ stopped folder ] in
  let partial = by_name_structured stopped_run in
  Alcotest.(check bool) "stopped zero hits: truncated=true" true partial.truncated;
  Alcotest.(check bool)
    "stopped zero hits: definitions_complete=false" false partial.definitions_complete;
  Alcotest.(check bool) "stopped zero hits: carries timeout note" true (partial.notes <> []);
  (* 4. Missing Ctags: search succeeded cleanly, definitions are incomplete -> truncated=true,
     while text format_by_name still does not claim "at least" for rg hits *)
  let no_ctags_run, _ =
    sandbox [ finished (found [ "a.ml", 4; "a.ml", 9 ]); refused Lookup.Ctags_missing ]
  in
  let no_ctags = by_name_structured no_ctags_run in
  Alcotest.(check int) "no ctags: no definitions" 0 (List.length no_ctags.definitions);
  Alcotest.(check bool) "no ctags: search_truncated=false" false no_ctags.search_truncated;
  Alcotest.(check bool) "no ctags: definitions_complete=false" false no_ctags.definitions_complete;
  Alcotest.(check bool) "no ctags: truncated=true" true no_ctags.truncated;
  silent_on (Answer.format_by_name no_ctags) "at least";
  Alcotest.(check (list (pair string (list int))))
    "no ctags: all hits in other_places"
    [ "repo/a.ml", [ 4; 9 ] ]
    (List.map (fun (o : Answer.other_file_hits) -> o.path, o.lines) no_ctags.other_places);
  Alcotest.(check bool)
    "no ctags: note mentions Universal Ctags"
    true
    (List.exists (fun note -> String_util.contains_substring note "Universal Ctags") no_ctags.notes);
  (* 5. Ctags file cap (> files_told_apart): definitions_complete=false, truncated=true *)
  let sources = List.init (Answer.files_told_apart + 5) (Printf.sprintf "lib/f%03d.ml") in
  let capped_run, _ =
    sandbox
      [ finished (found (List.map (fun f -> f, 1) sources))
      ; finished
          (folder
           ^ String.concat "" (List.init Answer.files_told_apart (fun _ -> read_file [])))
      ]
  in
  let capped = by_name_structured capped_run in
  Alcotest.(check bool) "capped ctags: search_truncated=false" false capped.search_truncated;
  Alcotest.(check bool) "capped ctags: definitions_complete=false" false capped.definitions_complete;
  Alcotest.(check bool) "capped ctags: truncated=true" true capped.truncated;
  (* 6. Ctags output byte cut: definitions_complete=false, truncated=true *)
  let cut_tags_run, _ =
    sandbox
      [ finished (found [ "a.ml", 1; "b.ml", 2 ])
      ; finished (folder ^ read_file [ "alpha", 1 ] ^ String.make Lookup.tags_max_bytes ' ')
      ; finished (folder ^ window [ "let alpha = 1" ])
      ]
  in
  let cut_tags = by_name_structured cut_tags_run in
  Alcotest.(check bool) "cut ctags: search_truncated=false" false cut_tags.search_truncated;
  Alcotest.(check bool) "cut ctags: definitions_complete=false" false cut_tags.definitions_complete;
  Alcotest.(check bool) "cut ctags: truncated=true" true cut_tags.truncated
;;

let test_exclude_confidential_filters_before_caps_and_detects_toctou () =
  (* Over 200 confidential hits must not displace an allowed file from Ctags,
     must not trigger the 200-file cap note, and must keep definitions_complete=true. *)
  let secret_hits =
    List.init (Answer.files_told_apart + 5) (fun i ->
      Printf.sprintf "config/credentials_%03d.json" i, 1)
  in
  let run, asked =
    sandbox
      [ finished (found (secret_hits @ [ "lib/allowed.ml", 1 ]))
      ; finished (folder ^ read_file [ "alpha", 1 ])
      ; finished (folder ^ window [ "let alpha = 42" ])
      ]
  in
  let result = by_name_structured ~exclude_confidential:true run in
  Alcotest.(check int) "allowed definition found" 1 (List.length result.definitions);
  Alcotest.(check (list string)) "zero cap notes leaked" [] result.notes;
  Alcotest.(check bool) "not truncated" false result.truncated;
  Alcotest.(check bool) "definitions complete" true result.definitions_complete;
  (match List.rev !asked with
   | [ _search; tagged; _windows ] ->
     Alcotest.(check (list string))
       "Ctags received only the allowed file"
       [ "./lib/allowed.ml" ]
       (List.drop 3 tagged)
   | _ -> Alcotest.fail "expected search, tags, and windows calls");
  (* Confidential resolved target is refused before returning any results. *)
  let secret_folder = root ^ "/.env\000f\000" in
  let conf_run, _ = sandbox [ finished secret_folder ] in
  (match
     Answer.by_name_structured
       ~exclude_confidential:true
       ~run:conf_run
       ~budget_sec
       ~root
       ~path:(root ^ "/link")
       ~symbol:"alpha"
   with
   | Error (Answer.Lane (Read.Refused Lookup.Confidential_path)) -> ()
   | Ok _ | Error _ -> Alcotest.fail "expected Confidential_path refusal");
  (* TOCTOU target swap between search and windows is refused with Place_changed. *)
  let swapped_folder = root ^ "/other_dir\000d\000" in
  let swap_run, _ =
    sandbox
      [ finished (found [ "lib/a.ml", 1 ])
      ; finished (folder ^ read_file [ "alpha", 1 ])
      ; finished (swapped_folder ^ window [ "let alpha = \"leaked\"" ])
      ]
  in
  match
    Answer.by_name_structured
      ~exclude_confidential:true
      ~run:swap_run
      ~budget_sec
      ~root
      ~path:repo
      ~symbol:"alpha"
  with
  | Error (Answer.Lane (Read.Refused Lookup.Place_changed)) -> ()
  | Ok _ | Error _ -> Alcotest.fail "expected Place_changed refusal on TOCTOU swap"
;;

let rec rm_rf path =
  match Unix.lstat path with
  | { Unix.st_kind = Unix.S_DIR; _ } ->
    Array.iter (fun name -> rm_rf (Filename.concat path name)) (Sys.readdir path);
    Unix.rmdir path
  | _ -> Unix.unlink path
  | exception Unix.Unix_error (Unix.ENOENT, _, _) -> ()
;;

let rec mkdir_p path =
  if not (Sys.file_exists path)
  then (
    mkdir_p (Filename.dirname path);
    Unix.mkdir path 0o755)
;;

let write_file path content =
  mkdir_p (Filename.dirname path);
  Out_channel.with_open_bin path (fun oc -> output_string oc content)
;;

let run_local_sh ~timeout_sec:_ argv =
  let ic = Unix.open_process_args_in "sh" (Array.of_list argv) in
  let output = In_channel.input_all ic in
  match Unix.close_process_in ic with
  | Unix.WEXITED code -> Ok (code, output)
  | Unix.WSIGNALED _ | Unix.WSTOPPED _ -> Alcotest.fail "local sh script was stopped"
;;

let test_search_script_excludes_confidential_before_byte_budget () =
  let tmp = Filename.temp_dir "keeper-lookup-prebudget-" "" in
  Fun.protect
    ~finally:(fun () -> rm_rf tmp)
    (fun () ->
       let local_root = Unix.realpath tmp in
       let clean_dir = Filename.concat local_root "clean" in
       let dirty_dir = Filename.concat local_root "dirty" in
       List.iter
         (fun dir ->
            write_file (Filename.concat dir "lib/a.ml") "let alpha = 1\n";
            write_file (Filename.concat dir "lib/b.ml") "let beta = alpha + 1\n")
         [ clean_dir; dirty_dir ];
       (* Populate dirty_dir with confidential files exceeding the 256-byte cap
          by >100x, including POSIX filenames containing literal backslashes. *)
       let huge = String.concat "" (List.init 400 (fun _ -> "alpha alpha alpha alpha\n")) in
       List.iter
         (fun rel -> write_file (Filename.concat dirty_dir rel) huge)
         [ "sub\\prod.env"
         ; "dir\\.env.local"
         ; "foo\\.git"
         ; "bar\\my_CREDENTIALS.txt"
         ; "prod.env"
         ; ".env"
         ; "Credentials/secret.ml"
         ; "nested/.git/alpha.ml"
         ];
       let search_at ~max_bytes target =
         match
           Lookup.For_testing.search_with_max_bytes
             ~max_bytes
             ~exclude_confidential:true
             ~run:run_local_sh
             ~timeout_sec:5.0
             ~root:local_root
             ~path:target
             ~name:"alpha"
         with
         | Ok res -> res
         | Error (Read.Refused refusal) ->
           Alcotest.failf "unexpected refusal exit %d" (Lookup.exit_of_refusal refusal)
         | Error (Read.Not_running d | Read.Unreadable d) -> Alcotest.fail d
       in
       let hit_pairs (s : Lookup.search) =
         s.hits
         |> List.map (fun (h : Lookup.hit) -> h.file, h.line)
         |> List.sort compare
       in
       let clean_res = search_at ~max_bytes:256 clean_dir in
       let dirty_res = search_at ~max_bytes:256 dirty_dir in
       Alcotest.(check bool) "clean search not cut" false clean_res.cut;
       Alcotest.(check bool) "dirty search not cut despite huge confidential files" false dirty_res.cut;
       Alcotest.(check (list (pair string int)))
         "identical allowed hits with vs without confidential files"
         (hit_pairs clean_res)
         (hit_pairs dirty_res);
       Alcotest.(check (list (pair string int)))
         "expected allowed files found"
         [ "lib/a.ml", 1; "lib/b.ml", 1 ]
         (hit_pairs dirty_res);
       (* End-to-end by_name_structured using real sh search for clean vs dirty. *)
       let run_hybrid ~dir =
         let step = ref 0 in
         let header = dir ^ "\000d\000" in
         fun ~timeout_sec argv ->
           incr step;
           if !step = 1
           then run_local_sh ~timeout_sec argv
           else Ok (Lookup.exit_of_ending Lookup.Finished, header ^ read_file [] ^ read_file [])
       in
       let struct_of dir =
         match
           Answer.by_name_structured
             ~exclude_confidential:true
             ~run:(run_hybrid ~dir)
             ~budget_sec:5.0
             ~root:local_root
             ~path:dir
             ~symbol:"alpha"
         with
         | Ok r -> r
         | Error _ -> Alcotest.fail "expected structured lookup Ok"
       in
       let clean_struct = struct_of clean_dir in
       let dirty_struct = struct_of dirty_dir in
       Alcotest.(check bool) "clean truncated=false" false clean_struct.truncated;
       Alcotest.(check bool) "dirty truncated=false" false dirty_struct.truncated;
       Alcotest.(check bool) "dirty definitions_complete=true" true dirty_struct.definitions_complete;
       Alcotest.(check (list string)) "dirty notes empty" [] dirty_struct.notes;
       Alcotest.(check (list string))
         "clean notes empty"
         clean_struct.notes
         dirty_struct.notes;
       (* Directly targeting a backslash confidential file is refused before rg runs. *)
       (match
          Lookup.For_testing.search_with_max_bytes
            ~max_bytes:256
            ~exclude_confidential:true
            ~run:run_local_sh
            ~timeout_sec:5.0
            ~root:local_root
            ~path:(Filename.concat dirty_dir "sub\\prod.env")
            ~name:"alpha"
        with
        | Error (Read.Refused Lookup.Confidential_path) -> ()
        | Ok _ | Error _ -> Alcotest.fail "expected Confidential_path for backslash target");
       (* Allowed output exceeding a tiny byte budget still triggers cut=true. *)
       let capped = search_at ~max_bytes:16 clean_dir in
       Alcotest.(check bool) "allowed output still respects byte cap" true capped.cut)
;;

let () =
  let case name test = Alcotest.test_case name `Quick test in
  Alcotest.run
    "keeper_code_lookup"
    [ ( "name"
      , [ case "definitions come before uses" test_definitions_come_before_uses
        ; case "by_name_structured returns typed definitions and other places"
            test_by_name_structured_returns_typed_definitions_and_other_places
        ; case "by_name_structured distinguishes complete zero defs from incomplete ctags"
            test_by_name_structured_distinguishes_complete_zero_defs_from_incomplete_ctags
        ; case "exclude_confidential filters before caps and detects TOCTOU"
            test_exclude_confidential_filters_before_caps_and_detects_toctou
        ; case "search script excludes confidential files before byte budget (real sh)"
            test_search_script_excludes_confidential_before_byte_budget
        ; case "a comment above is read" test_a_comment_above_is_read
        ; case "another definition's comment is not borrowed" test_another_definitions_comment_is_not_borrowed
        ; case "its own comment is told" test_its_own_comment_is_told
        ; case "an unrecognised definition is not denied" test_an_unrecognised_definition_is_not_denied
        ; case "no text asks nothing more" test_no_text_asks_nothing_more
        ; case "a listed type is not a definition" test_a_listed_type_is_not_a_definition
        ; case "alias declarations precede unresolved candidates" test_uncertain_aliases_cannot_displace_a_declaration
        ; case "a single file cannot exhaust source reads" test_many_alias_hits_in_one_file_are_bounded
        ; case "aliases in a file outline need source" test_aliases_use_source_in_the_outline
        ; case "a stopped search does not deny" test_a_stopped_search_does_not_deny
        ; case "many files are told apart in part" test_many_files_are_told_apart_in_part
        ; case "a cut search gives a lower bound" test_a_cut_search_gives_a_lower_bound
        ; case "a listing at its size limit keeps what it read" test_a_listing_at_its_size_limit_keeps_what_it_read
        ; case "a stopped listing keeps what it read" test_a_stopped_listing_keeps_what_it_read
        ; case "without Ctags the places are told" test_without_ctags_the_places_are_told
        ; case "no time left still answers" test_no_time_left_still_answers
        ; case "the sandbox's refusal reaches the caller" test_the_sandbox_refusal_reaches_the_caller
        ] )
    ; ( "outline"
      , [ case "an outline is what the lines say" test_an_outline_is_what_the_lines_say
        ; case "an outline needs Ctags" test_an_outline_needs_ctags
        ] )
    ]
;;
