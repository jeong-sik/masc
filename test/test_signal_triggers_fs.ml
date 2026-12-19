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
   directory is its path. Listing a directory in [denied] fails, opening
   one in [refused] fails, and looking up a name in [unknown] fails; a
   directory in [vanished] is listed but gone when opened. [reads] counts
   the directories read. *)
let tree ?(denied = []) ?(refused = []) ?(unknown = []) ?(vanished = []) ?(reads = ref 0) ~fold entries =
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
  let among names path = List.mem (key path) (List.map fold names) in
  let held = among denied in
  {
    S.Fs.entry =
      (fun path name ->
        let path = path @ [ name ] in
        if among unknown path then Error ("unknown " ^ key path) else Ok (Hashtbl.find_opt table (key path)));
    read_dir =
      (fun path ->
        incr reads;
        if held path then Error ("denied " ^ key path) else Ok (List.rev (Hashtbl.find_all children (key path))));
    with_child =
      (fun path name read ->
        let path = path @ [ name ] in
        match Hashtbl.find_opt table (key path) with
        | Some S.Fs.Directory when among refused path -> Error ("refused " ^ key path)
        | Some S.Fs.Directory when not (among vanished path) -> Ok (Some (read path))
        | Some (S.Fs.Directory | File _ | Other) | None -> Ok None);
  }

let partly what tree glob =
  match S.Fs.scan tree [] glob with
  | Ok scan -> scan
  | Error { S.Fs.path; error; _ } -> Alcotest.failf "%s: %s at %S" what error path

(* A scan that read every place it looked. *)
let scanned what tree glob =
  let scan = partly what tree glob in
  match scan.S.Fs.unread with
  | [] -> scan
  | { S.Fs.path; error; _ } :: _ -> Alcotest.failf "%s: unread %S (%s)" what path error

(* Each file found, with its size, in path order: what a diff from the
   empty snapshot calls created. *)
let files what tree glob =
  List.map
    (function S.Fs.Created { path; size } -> (path, size) | Modified _ | Deleted _ -> Alcotest.failf "%s: not created" what)
    (snd (S.Fs.diff ~previous:S.Fs.empty (scanned what tree glob)))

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
          let changes = snd (S.Fs.diff ~previous:(scan "previous").S.Fs.found (scan "current")) in
          let got = List.map (S.Fs.signal ~directory:(text (field "directory" row))) changes in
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

let file size = S.Fs.File { size; modified = 0. }

(* The places a scan could not read, and the changes [diff] gives with
   the snapshot it keeps. *)
let unread scan =
  List.map
    (fun { S.Fs.path; step; error } -> (path, (match step with S.Fs.Listing -> "listing" | Lookup -> "lookup"), error))
    scan.S.Fs.unread

let changes ~previous scan =
  let kept, changes = S.Fs.diff ~previous scan in
  ( kept,
    List.map
      (function
        | S.Fs.Created { path; size } -> ("created", path, size)
        | Modified { path; size } -> ("modified", path, size)
        | Deleted { path } -> ("deleted", path, 0))
      changes )

let unread_check = Alcotest.(list (triple string string string))
let changes_check = Alcotest.(list (triple string string int))

(* A directory that cannot be opened or listed is passed over: what is
   under it keeps its last state, and the files beside it still signal.
   Python read it as empty and reported its files deleted. Once it can
   be read, its own changes show. *)
let test_unreadable () =
  let pattern = glob "**/*.md" "**/*.md" in
  let project ?denied ?refused ~notes ~inside () =
    tree ?denied ?refused ~fold:Fun.id
      [
        ([ "notes.md" ], file notes); ([ "data" ], S.Fs.Directory); ([ "data"; "pgdata" ], S.Fs.Directory);
        ([ "data"; "pgdata"; "x.md" ], file inside); ([ "src" ], S.Fs.Directory); ([ "src"; "readme.md" ], file 3);
      ] in
  let baseline = (scanned "baseline" (project ~notes:1 ~inside:1 ()) pattern).S.Fs.found in
  let blocked = partly "refused" (project ~refused:[ "data/pgdata" ] ~notes:2 ~inside:5 ()) pattern in
  Alcotest.check unread_check "refused" [ ("data/pgdata", "listing", "refused data/pgdata") ] (unread blocked);
  let kept, got = changes ~previous:baseline blocked in
  Alcotest.check changes_check "beside the refused one" [ ("modified", "notes.md", 2) ] got;
  let _, got = changes ~previous:kept (scanned "again" (project ~notes:2 ~inside:5 ()) pattern) in
  Alcotest.check changes_check "readable again" [ ("modified", "data/pgdata/x.md", 5) ] got;
  let denied = partly "denied" (project ~denied:[ "data/pgdata" ] ~notes:1 ~inside:1 ()) pattern in
  Alcotest.check unread_check "denied" [ ("data/pgdata", "listing", "denied data/pgdata") ] (unread denied);
  Alcotest.check changes_check "denied" [] (snd (changes ~previous:baseline denied));
  (match S.Fs.scan (project ~denied:[ "" ] ~notes:1 ~inside:1 ()) [] pattern with
   | Error { S.Fs.path; step = Listing; error } -> Alcotest.(check (pair string string)) "watched directory" ("", "denied ") (path, error)
   | Error { S.Fs.step = Lookup; _ } | Ok _ -> Alcotest.fail "an unreadable watched directory read as a scan");
  (* Gone between its listing and its opening: nothing is there, which is
     read, not unread. *)
  let gone =
    scanned "vanished"
      (tree ~vanished:[ "data/pgdata" ] ~fold:Fun.id
         [ ([ "notes.md" ], file 1); ([ "data" ], S.Fs.Directory); ([ "data"; "pgdata" ], S.Fs.Directory); ([ "src" ], S.Fs.Directory); ([ "src"; "readme.md" ], file 3) ])
      pattern in
  Alcotest.check changes_check "vanished" [ ("deleted", "data/pgdata/x.md", 0) ] (snd (changes ~previous:baseline gone))

(* A name that cannot be looked up keeps what was at it and under it, as
   the scan never learned its kind. A file replaced by a directory that
   cannot be opened is gone: the listing says a directory is there. *)
let test_unread_names () =
  let exact = glob "src/readme.md" "src/readme.md" in
  let entries = [ ([ "src" ], S.Fs.Directory); ([ "src"; "readme.md" ], file 3) ] in
  let baseline = (scanned "baseline" (tree ~fold:Fun.id entries) exact).S.Fs.found in
  let blocked = partly "unknown" (tree ~unknown:[ "src/readme.md" ] ~fold:Fun.id entries) exact in
  Alcotest.check unread_check "unknown" [ ("src/readme.md", "lookup", "unknown src/readme.md") ] (unread blocked);
  Alcotest.check changes_check "unknown" [] (snd (changes ~previous:baseline blocked));
  let inside = glob "src/*.md" "src/*.md" in
  let before = (scanned "inside" (tree ~fold:Fun.id entries) inside).S.Fs.found in
  let blocked = partly "unknown directory" (tree ~unknown:[ "src" ] ~fold:Fun.id entries) inside in
  Alcotest.check unread_check "unknown directory" [ ("src", "lookup", "unknown src") ] (unread blocked);
  let kept, got = changes ~previous:before blocked in
  Alcotest.check changes_check "unknown directory" [] got;
  Alcotest.check changes_check "known again" [] (snd (changes ~previous:kept (scanned "known" (tree ~fold:Fun.id entries) inside)));
  let everything = glob "**" "**" in
  let was_file = (scanned "a file" (tree ~fold:Fun.id [ ([ "logs" ], file 1); ([ "keep" ], file 2) ]) everything).S.Fs.found in
  let now_directory =
    partly "a directory" (tree ~refused:[ "logs" ] ~fold:Fun.id [ ([ "logs" ], S.Fs.Directory); ([ "logs"; "a" ], file 1); ([ "keep" ], file 2) ]) everything in
  Alcotest.check unread_check "a directory" [ ("logs", "listing", "refused logs") ] (unread now_directory);
  (* Two routes to [a]: the [**] at the top looks it up, and the one
     below opens it. What one route reads is newer than what the other
     keeps, and a failed opening says a directory is there. *)
  let twice = glob "**/a/x" "**/a/x" in
  let nested size = [ ([ "a" ], S.Fs.Directory); ([ "a"; "a" ], S.Fs.Directory); ([ "a"; "a"; "x" ], file size) ] in
  let before = (scanned "twice" (tree ~fold:Fun.id (nested 1)) twice).S.Fs.found in
  let looked = partly "looked up" (tree ~unknown:[ "a" ] ~fold:Fun.id (nested 2)) twice in
  Alcotest.check unread_check "looked up" [ ("a", "lookup", "unknown a") ] (unread looked);
  Alcotest.check changes_check "read by the other route" [ ("modified", "a/a/x", 2) ] (snd (changes ~previous:before looked));
  let both = partly "both" (tree ~unknown:[ "a" ] ~refused:[ "a" ] ~fold:Fun.id (nested 2)) twice in
  Alcotest.check unread_check "both" [ ("a", "listing", "refused a") ] (unread both);
  Alcotest.check changes_check "both" [] (snd (changes ~previous:before both));
  Alcotest.check changes_check "a directory" [ ("deleted", "logs", 0) ] (snd (changes ~previous:was_file now_directory))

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
        Alcotest.test_case "unreadable" `Quick test_unreadable; Alcotest.test_case "unread names" `Quick test_unread_names; Alcotest.test_case "reads" `Quick test_reads ] ) ]
