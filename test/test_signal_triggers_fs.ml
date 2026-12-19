(* The fs_watch snapshot of lib/signal_triggers against what the Python
   bridge found in real directory trees (fs.json). A tree is rebuilt in
   memory from the generator's listing. When the generator's volume ignored
   case, so does the stand-in, for ASCII letters only: the generator kept
   every pattern whose exact names differ from the tree's in more than
   ASCII case out of the fixture. *)

module S = Signal_triggers

let fixture = lazy (Yojson.Safe.from_file "fixtures/signal_triggers/fs.json")

let field name = function
  | `Assoc fields -> (
    match List.assoc_opt name fields with Some value -> value | None -> Alcotest.failf "no %s" name)
  | _ -> Alcotest.failf "%s of a non-object" name

let optional name = function
  | `Assoc fields -> Option.value (List.assoc_opt name fields) ~default:`Null
  | _ -> `Null

let text = function `String value -> value | _ -> Alcotest.fail "a string"
let int = function `Int value -> value | _ -> Alcotest.fail "an int"
let bool = function `Bool value -> value | _ -> Alcotest.fail "a bool"
let items = function `List values -> values | _ -> Alcotest.fail "a list"
let number = function `Float value -> value | `Int value -> Float.of_int value | _ -> Alcotest.fail "a number"
let dumps value = match S.Json.to_string value with Ok text -> text | Error _ -> Alcotest.fail "unwritable"

let case_insensitive () = match items (field "case_insensitive" (Lazy.force fixture)) with [ value ] -> bool value | _ -> Alcotest.fail "one flag"

(* A tree from entries, each a path of parts and what is there. An open
   directory is its path. Reading a directory in [denied] fails; a
   directory in [vanished] is listed but gone when opened. [reads] counts
   the directories read. *)
let tree ?(denied = []) ?(vanished = []) ?(reads = ref 0) ~fold entries =
  let key parts = String.concat "/" (List.map fold parts) in
  let table = Hashtbl.create (List.length entries) in
  let children = Hashtbl.create (List.length entries) in
  List.iter
    (fun (parts, entry) ->
      Hashtbl.replace table (key parts) entry;
      match List.rev parts with
      | name :: above -> Hashtbl.add children (key (List.rev above)) (name, entry)
      | [] -> Alcotest.fail "an entry with no path")
    entries;
  let held path = List.mem (key path) (List.map fold denied) in
  {
    S.Fs.entry = (fun path name -> Ok (Hashtbl.find_opt table (key (path @ [ name ]))));
    read_dir =
      (fun path ->
        incr reads;
        if held path then Error ("denied " ^ key path) else Ok (List.rev (Hashtbl.find_all children (key path))));
    with_child =
      (fun path name read ->
        let path = path @ [ name ] in
        match Hashtbl.find_opt table (key path) with
        | Some S.Fs.Directory when not (List.mem (key path) (List.map fold vanished)) -> Ok (Some (read path))
        | Some (S.Fs.Directory | File _ | Other) | None -> Ok None);
  }

let tree_of_nothing () = tree ~fold:Fun.id []

let scanned what tree glob =
  match S.Fs.scan tree [] glob with
  | Ok snapshot -> snapshot
  | Error { S.Fs.path; error } -> Alcotest.failf "%s: %s at %S" what error path

(* Each file found, with its size, in path order: what a diff from a scan
   of no files calls created. *)
let files what tree glob =
  let none = scanned what (tree_of_nothing ()) glob in
  List.map
    (function S.Fs.Created { path; size } -> (path, size) | Modified _ | Deleted _ -> Alcotest.failf "%s: not created" what)
    (S.Fs.diff ~previous:none (scanned what tree glob))

let ascii_fold () = if case_insensitive () then String.lowercase_ascii else Fun.id

let entry value =
  let entry =
    match text (field "kind" value) with
    | "file" ->
      S.Fs.File { size = int (field "size" value); modified = (match optional "modified" value with `Null -> 0. | m -> number m) }
    | "dir" -> S.Fs.Directory
    | "link" | "other" -> S.Fs.Other
    | kind -> Alcotest.failf "kind %s" kind in
  (String.split_on_char '/' (text (field "path" value)), entry)

let listing value = tree ~fold:(ascii_fold ()) (List.map entry (items value))

let glob what pattern = match S.Fs.glob pattern with Ok glob -> glob | Error _ -> Alcotest.failf "%s refused %S" what pattern

let glob_error = function
  | S.Fs.Empty | Holds_nul -> "invalid"
  | Absolute -> "absolute"
  | Parent_traversal -> "parent_traversal"
  | No_part -> "no_part"
  | Names_directories -> "names_directories"
  | Name_too_long -> "name_too_long"
  | Not_utf8 -> "not_utf8"

let verdict pattern = match S.Fs.glob pattern with Ok _ -> "accepted" | Error e -> glob_error e

let test_globs () =
  let file = Lazy.force fixture in
  List.iter
    (fun row ->
      let pattern = text (field "pattern" row) in
      let want = match field "error" row with `Null -> "accepted" | error -> text error in
      Alcotest.(check string) (Printf.sprintf "%S" pattern) want (verdict pattern))
    (items (field "globs" file));
  List.iter
    (fun row ->
      let pattern = text (field "pattern" row) in
      (* Python accepted these, then failed at the first scan or found no file. *)
      let python = field "python" row in
      (match optional "files" python with
       | `List [] | `Null -> ()
       | _ -> Alcotest.failf "%S: Python found files" pattern);
      Alcotest.(check string) (Printf.sprintf "%S" pattern) (text (field "error" row)) (verdict pattern))
    (items (field "glob_differ" file));
  Alcotest.(check string) "not UTF-8" "not_utf8" (verdict "a/\xff*")

let test_scans () =
  let file = Lazy.force fixture in
  let trees = Array.of_list (List.map listing (items (field "trees" file))) in
  List.iteri
    (fun i row ->
      let pattern = text (field "pattern" row) in
      let what = Printf.sprintf "scan %d %S" i pattern in
      let want =
        List.map (fun pair -> match items pair with [ path; size ] -> (text path, int size) | _ -> Alcotest.fail "a pair") (items (field "files" row)) in
      Alcotest.(check (list (pair string int))) what want (files what trees.(int (field "tree" row)) (glob what pattern)))
    (items (field "scans" file))

let test_diffs () =
  let file = Lazy.force fixture in
  List.iter
    (fun name ->
      List.iteri
        (fun i row ->
          let what = Printf.sprintf "%s %d" name i in
          let glob = glob what (text (field "pattern" row)) in
          let scan key = scanned what (listing (field key row)) glob in
          let got = List.map (S.Fs.signal ~directory:(text (field "directory" row))) (S.Fs.diff ~previous:(scan "previous") (scan "current")) in
          let want = items (field "signals" row) in
          Alcotest.(check (list (pair string string))) what
            (List.map (fun s -> (text (field "kind" s), text (field "fields" s))) want)
            (List.map (fun (kind, fields) -> (S.Kind.to_string kind, dumps (`Assoc fields))) got))
        (items (field name file)))
    [ "diffs"; "diff_differ" ]

(* One name, alone in its directory, against one pattern part: the
   reading fnmatch gives brackets, ranges and stars. *)
let test_matches () =
  List.iteri
    (fun i row ->
      let pattern = text (field "pattern" row) and name = text (field "name" row) in
      let what = Printf.sprintf "match %d %S %S" i pattern name in
      let alone = tree ~fold:Fun.id [ ([ name ], S.Fs.File { size = 0; modified = 0. }) ] in
      let found = match files what alone (glob what pattern) with [] -> false | _ :: _ -> true in
      Alcotest.(check bool) what (bool (field "matches" row)) found)
    (items (field "matches" (Lazy.force fixture)))

(* A name that is not UTF-8 is never matched, nor a directory so named
   entered: on purpose, as the signal could not carry it. *)
let test_not_utf8_names () =
  let file size = S.Fs.File { size; modified = 0. } in
  let t =
    tree ~fold:Fun.id
      [ ([ "ok.txt" ], file 1); ([ "bad\xff.txt" ], file 2); ([ "dir\xfe" ], S.Fs.Directory); ([ "dir\xfe"; "in.txt" ], file 3) ] in
  List.iter
    (fun pattern ->
      Alcotest.(check (list (pair string int))) pattern [ ("ok.txt", 1) ] (files pattern t (glob pattern pattern)))
    [ "*"; "**"; "*.txt"; "**/*.txt" ]

(* A directory that cannot be read fails the scan, so the caller keeps
   its snapshot: Python read it as empty and reported its files deleted.
   A directory gone between its listing and its opening holds nothing. *)
let test_unreadable () =
  let file size = S.Fs.File { size; modified = 0. } in
  let entries = [ ([ "logs" ], S.Fs.Directory); ([ "logs"; "a.txt" ], file 1); ([ "b.txt" ], file 2) ] in
  let pattern = glob "**/*.txt" "**/*.txt" in
  Alcotest.(check (list (pair string int))) "readable" [ ("b.txt", 2); ("logs/a.txt", 1) ] (files "readable" (tree ~fold:Fun.id entries) pattern);
  (match S.Fs.scan (tree ~denied:[ "logs" ] ~fold:Fun.id entries) [] pattern with
   | Error { S.Fs.path; error } -> Alcotest.(check (pair string string)) "denied" ("logs", "denied logs") (path, error)
   | Ok _ -> Alcotest.fail "an unreadable directory read as a snapshot");
  (match S.Fs.scan (tree ~denied:[ "" ] ~fold:Fun.id entries) [] pattern with
   | Error { S.Fs.path; _ } -> Alcotest.(check string) "watched directory" "" path
   | Ok _ -> Alcotest.fail "an unreadable watched directory read as a snapshot");
  Alcotest.(check (list (pair string int))) "vanished" [ ("b.txt", 2) ]
    (files "vanished" (tree ~vanished:[ "logs" ] ~fold:Fun.id entries) pattern)

(* Directories read for a glob of several [**] over a chain of [a]: at
   most once for each directory and part still to apply, and once each
   for a [**] that ends the glob or comes before a pattern. *)
let test_reads () =
  let depth = 30 in
  let chain = List.init depth (fun level -> (List.init (level + 1) (fun _ -> "a"), S.Fs.Directory)) in
  let deepest = List.init depth (fun _ -> "a") in
  let entries = chain @ [ (deepest @ [ "f" ], S.Fs.File { size = 1; modified = 0. }) ] in
  let directories = depth + 1 in
  List.iter
    (fun (pattern, most) ->
      let reads = ref 0 in
      let found = files pattern (tree ~reads ~fold:Fun.id entries) (glob pattern pattern) in
      Alcotest.(check (list (pair string int))) pattern [ (String.concat "/" (deepest @ [ "f" ]), 1) ] found;
      if !reads > most then Alcotest.failf "%s: %d reads, at most %d" pattern !reads most)
    [
      ("**/a/**/a/**/a/**/f", directories * List.length [ "**"; "a"; "**"; "a"; "**"; "a"; "**"; "f" ]);
      ("**", directories);
      ("**/*", directories);
      ("a/**", depth);
    ]

let tests =
  [ ( "fs",
      [ Alcotest.test_case "globs" `Quick test_globs; Alcotest.test_case "scans" `Quick test_scans;
        Alcotest.test_case "matches" `Quick test_matches; Alcotest.test_case "diffs" `Quick test_diffs; Alcotest.test_case "names not UTF-8" `Quick test_not_utf8_names;
        Alcotest.test_case "unreadable" `Quick test_unreadable; Alcotest.test_case "reads" `Quick test_reads ] ) ]
