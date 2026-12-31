(* See the interface. *)

module Lookup = Keeper_sandbox_code_lookup
open Result.Syntax

type failure =
  | Lane of Lookup.refusal Keeper_sandbox_tree_read.error
  | Search_failed
  | Unknown_language of string
  | Outline_unfinished of Lookup.ending

(* Ctags took 1.6 s in the median and 22 s for a name in 3,529 files, with
   no limit (the RFC's §2). *)
let files_told_apart = 200

(* What one answer shows. The prototype the RFC measured used these. *)
let definitions_shown = 6
let other_files_shown = 8
let lines_shown_per_file = 6
let declaration_max_bytes = 240
let comment_max_bytes = 200

(* Lines read around a definition, for the rest of its declaration and the
   comment on it. *)
let lines_around = 12

(* --- the order things are shown in --- *)

let is_test file =
  let parts = String.split_on_char '/' file in
  let base = Filename.basename file in
  let stem = Filename.remove_extension base in
  List.exists (fun part -> List.mem part [ "test"; "tests"; "__tests__" ]) parts
  || String.starts_with ~prefix:"test_" base
  || List.exists
       (fun suffix -> String.ends_with ~suffix stem)
       [ "_test"; ".test"; ".spec" ]
;;

let is_interface file =
  List.exists (fun suffix -> String.ends_with ~suffix file) [ ".mli"; ".h"; ".pyi"; ".d.ts" ]
;;

(* A declaration written for readers first, a test last. *)
let compare_files a b =
  let key file = is_test file, not (is_interface file), file in
  compare (key a) (key b)
;;

(* --- a definition as the source writes it --- *)

type definition =
  { file : string
  ; line : int
  }

let indent text =
  let rec count at =
    if at < String.length text && (text.[at] = ' ' || text.[at] = '\t') then count (at + 1) else at
  in
  count 0
;;

let cut ~max_bytes text =
  if String.length text <= max_bytes then text else String_util.utf8_prefix ~max_bytes text ^ "…"
;;

let one_line pieces =
  String.concat " " pieces
  |> String.map (function
    | '\t' | '\r' -> ' '
    | c -> c)
  |> String.split_on_char ' '
  |> List.filter (fun word -> word <> "")
  |> String.concat " "
;;

(* The comments a tool of the language shows for a definition. The last one
   is a string, and only ever follows the line it is about. *)
type comment_marks =
  { opens : string
  ; closes : string
  }

let marks_after = [ { opens = "(**"; closes = "*)" }; { opens = {|"""|}; closes = {|"""|} } ]
let marks_before = [ { opens = "(**"; closes = "*)" }; { opens = "/**"; closes = "*/" } ]

let opened_by marks text =
  List.find_opt (fun { opens; closes = _ } -> String.starts_with ~prefix:opens (String.trim text)) marks
;;

let comment_text ~mark:{ opens; closes } lines =
  let without_star line =
    let line = String.trim line in
    if String.starts_with ~prefix:"* " line
    then String.sub line 2 (String.length line - 2)
    else if String.equal line "*"
    then ""
    else line
  in
  let text = one_line (List.map without_star lines) in
  let start = String.length opens in
  let text = String.sub text start (String.length text - start) in
  let text =
    match String_util.find_substring text closes with
    | Some at -> String.sub text 0 at
    | None -> text
  in
  String_util.trim_nonempty text |> Option.map (cut ~max_bytes:comment_max_bytes)
;;

(* An [=] outside every bracket: what follows it is the body, or what a
   type is made of. A default value sits inside brackets. *)
let has_equals_outside_brackets text =
  let depth word =
    String.fold_left
      (fun depth -> function
         | '(' | '[' | '{' -> depth + 1
         | ')' | ']' | '}' -> depth - 1
         | _ -> depth)
      0
      word
  in
  let rec scan open_brackets = function
    | [] -> false
    | "=" :: _ when open_brackets = 0 -> true
    | word :: rest -> scan (open_brackets + depth word) rest
  in
  scan 0 (String.split_on_char ' ' text)
;;

(* Whether the declaration ends with [text], the lines read so far. OCaml
   writes a type after a colon; elsewhere a colon opens the body. *)
let is_whole ~file text =
  let ends suffix = String.ends_with ~suffix text in
  let ocaml = List.exists (fun suffix -> String.ends_with ~suffix file) [ ".ml"; ".mli" ] in
  has_equals_outside_brackets text
  || ends "{"
  || ends "=>"
  || ends ";"
  || (ends ":" && not ocaml)
;;

(* The declaration that starts the list, and the lines after it. *)
let declaration ~file = function
  | [] -> "", []
  | first :: rest ->
    let continues text =
      String.trim text <> ""
      && Option.is_none (opened_by (marks_after @ marks_before) text)
      && (indent text > indent first || String.starts_with ~prefix:")" (String.trim text))
    in
    let rec take so_far = function
      | text :: rest
        when String.length so_far < declaration_max_bytes
             && (not (is_whole ~file so_far))
             && continues text -> take (one_line [ so_far; text ]) rest
      | rest -> so_far, rest
    in
    take (one_line [ first ]) rest
;;

(* The comment right after the declaration, or else the one that ends on the
   line before it. *)
let comment ~before ~after =
  let following =
    match after with
    | first :: _ -> Option.bind (opened_by marks_after first) (fun mark -> comment_text ~mark after)
    | [] -> None
  in
  match following, List.rev before with
  | Some _, _ -> following
  | None, last :: _
    when List.exists
           (fun { opens = _; closes } -> String.ends_with ~suffix:closes (String.trim last))
           marks_before ->
    let rec back acc = function
      | [] -> None
      | text :: earlier ->
        (match opened_by marks_before text with
         | Some mark -> comment_text ~mark (text :: acc)
         | None -> back (text :: acc) earlier)
    in
    back [] (List.rev before)
  | None, _ -> None
;;

let first_line_around line = max 1 (line - lines_around)

(* What is written at a definition: the declaration, and the comment. *)
let written { file; line } lines =
  let at = line - first_line_around line in
  let before = List.take at lines
  and from = List.drop at lines in
  let text, after = declaration ~file from in
  Option.map
    (fun text -> cut ~max_bytes:declaration_max_bytes text, comment ~before ~after)
    (String_util.trim_nonempty text)
;;

(* A file may hold bytes that are not UTF-8, and a line may be cut inside a
   character. *)
let answer lines = String_util.sanitize_utf8 (String.concat "\n" lines)

(* --- a name --- *)

let count n one = if n = 1 then Printf.sprintf "1 %s" one else Printf.sprintf "%d %ss" n one

(* A file as the Keeper opens it: from its root. *)
let from_root (place : Lookup.place) file =
  let folder =
    match place.kind, List.rev place.below_root with
    | Lookup.File, _file :: folder -> List.rev folder
    | Lookup.File, [] -> []
    | Lookup.Directory, _ -> place.below_root
  in
  String.concat "/" (folder @ [ file ])
;;

let place_name (place : Lookup.place) =
  match place.below_root with
  | [] -> "your Keeper root"
  | parts -> String.concat "/" parts
;;

module By_file = Map.Make (String)

(* How the definitions were told apart from the rest. *)
type told_apart =
  { definitions : definition list
  ; notes : string list
  }

let ending_note (ending : Lookup.ending) ~stopped ~failed =
  match ending with
  | Lookup.Finished -> []
  | Lookup.Out_of_time -> [ stopped ]
  | Lookup.Ended_badly -> [ failed ]
;;

(* The search has already reached the place, so a later command that is
   refused found it changed, or lacks its program. *)
let later_refusal : Lookup.refusal -> string = function
  | Ctags_missing -> "this sandbox has no Universal Ctags."
  | Rg_missing -> "this sandbox has no rg."
  | Path_missing
  | Not_a_file_or_directory
  | Enter_failed
  | Outside_root
  | Unresolved
  | Root_moved
  | Is_a_directory -> "the place changed after the search. Ask again."
;;

(* [lines_of] gives the lines of a file that hold the name. A tag on another
   line is a name the file does not write, such as an OCaml file's own
   module. *)
let tell_apart ~run ~remaining_sec ~root ~path ~symbol ~lines_of files =
  let chosen = List.take files_told_apart files in
  let total = List.length files in
  let left_out = total - List.length chosen in
  let unknown detail = { definitions = []; notes = [ "Definitions are not told apart: " ^ detail ] } in
  let timeout_sec = remaining_sec () in
  if timeout_sec < Lookup.shortest_run_sec
  then unknown "the search took all the time there was. Narrow it with cwd or path."
  else (
    match Lookup.tags ~run ~timeout_sec ~root ~path ~files:chosen with
    | Error (Keeper_sandbox_tree_read.Refused refusal) -> unknown (later_refusal refusal)
    | Error (Keeper_sandbox_tree_read.Not_running detail | Keeper_sandbox_tree_read.Unreadable detail)
      -> unknown (detail ^ ".")
    | Ok { files = read; ending } ->
      let definitions =
        List.concat_map
          (fun (file, tags) ->
             match (tags : Lookup.tags) with
             | Lookup.Not_read -> []
             | Lookup.Tags tags ->
               let tagged =
                 List.filter_map
                   (fun (tag : Lookup.tag) ->
                      if String.equal tag.name symbol then Some tag.line else None)
                   tags
               in
               List.filter (fun line -> List.mem line tagged) (lines_of file)
               |> List.map (fun line -> { file; line }))
          read
      in
      let not_read =
        List.length (List.filter (fun (_, tags) -> tags = Lookup.Not_read) read)
      in
      let not_reached = List.length chosen - List.length read in
      let notes =
        (if left_out > 0
         then
           [ Printf.sprintf
               "Definitions were told apart in only %d of the %d files. Narrow the search with cwd \
                or path."
               (List.length chosen)
               total
           ]
         else [])
        @ (if not_read > 0
           then
             [ Printf.sprintf
                 "Ctags could not read %s, so a definition there is among the other places."
                 (count not_read "file")
             ]
           else [])
        @ (if not_reached > 0
           then
             ending_note
               ending
               ~stopped:
                 (Printf.sprintf
                    "Time ran out with %s not looked at for definitions."
                    (count not_reached "file"))
               ~failed:
                 (Printf.sprintf
                    "Ctags ended with an error with %s not looked at for definitions."
                    (count not_reached "file"))
             @ (if ending = Lookup.Finished
                then
                  [ Printf.sprintf
                      "%s could not be given to Ctags."
                      (count not_reached "file name")
                  ]
                else [])
           else [])
      in
      { definitions; notes })
;;

let definition_lines ~run ~remaining_sec ~root ~path ~place shown =
  let windows =
    List.map
      (fun { file; line } ->
         { Lookup.file; first = first_line_around line; last = line + lines_around })
      shown
  in
  let timeout_sec = remaining_sec () in
  let texts, notes =
    let without detail =
      ( List.map (fun _ -> []) shown
      , [ "The lines of the definitions could not be read: " ^ detail ] )
    in
    if shown = []
    then [], []
    else if timeout_sec < Lookup.shortest_run_sec
    then without "time ran out."
    else (
      match Lookup.windows ~run ~timeout_sec ~root ~path windows with
      | Ok texts -> texts, []
      | Error (Keeper_sandbox_tree_read.Refused refusal) -> without (later_refusal refusal)
      | Error (Keeper_sandbox_tree_read.Not_running detail | Keeper_sandbox_tree_read.Unreadable detail)
        -> without (detail ^ "."))
  in
  let lines =
    List.concat
      (List.map2
         (fun definition text ->
            let where =
              Printf.sprintf "%s:%d" (from_root place definition.file) definition.line
            in
            match written definition text with
            | None -> [ where ]
            | Some (text, None) -> [ where ^ " " ^ text ]
            | Some (text, Some comment) -> [ where ^ " " ^ text; "    " ^ comment ])
         shown
         texts)
  in
  lines, notes
;;

let other_lines ~place ~at_least others =
  let total = List.fold_left (fun sum (_, lines) -> sum + List.length lines) 0 others in
  let shown = List.take other_files_shown others in
  let left_out = List.length others - List.length shown in
  let row (file, lines) =
    let numbers = List.map string_of_int (List.take lines_shown_per_file lines) in
    let more = List.length lines - List.length numbers in
    Printf.sprintf
      "  %s: %s%s"
      (from_root place file)
      (String.concat ", " numbers)
      (if more > 0 then Printf.sprintf " and %d more" more else "")
  in
  if others = []
  then [ (if at_least then "No other place was found before the search stopped." else "It appears nowhere else.") ]
  else
    (Printf.sprintf
       "The name also appears on %s%s in %s:"
       (if at_least then "at least " else "")
       (count total "other line")
       (count (List.length others) "file")
     :: List.map row shown)
    @ if left_out > 0 then [ Printf.sprintf "  and in %s more" (count left_out "file") ] else []
;;

let search_notes (search : Lookup.search) =
  (if search.cut
   then [ "The search stopped at its size limit. Narrow it with cwd or path." ]
   else [])
  @ ending_note
      search.ending
      ~stopped:"The search ran out of time. Narrow it with cwd or path."
      ~failed:"rg ended with an error, so some files may not have been searched."
;;

let by_name ~run ~budget_sec ~root ~path ~symbol =
  let started = Tool_timing.start () in
  let remaining_sec () = budget_sec -. (Tool_timing.elapsed_ms started /. 1000.) in
  let* (search : Lookup.search) =
    Lookup.search ~run ~timeout_sec:budget_sec ~root ~path ~name:symbol
    |> Result.map_error (fun error -> Lane error)
  in
  let at_least = search.cut || search.ending <> Lookup.Finished in
  let place = search.place in
  match search.hits, search.ending with
  | [], Lookup.Ended_badly -> Error Search_failed
  | [], (Lookup.Finished | Lookup.Out_of_time) ->
    Ok
      (answer
         (Printf.sprintf
            "%s was not found as a whole word under %s. Hidden and ignored files are not searched."
            symbol
            (place_name place)
          :: search_notes search))
  | (_ :: _ as hits), (Lookup.Finished | Lookup.Out_of_time | Lookup.Ended_badly) ->
    let by_file =
      List.fold_left
        (fun files (hit : Lookup.hit) ->
           By_file.update
             hit.file
             (fun lines -> Some (hit.line :: Option.value lines ~default:[]))
             files)
        By_file.empty
        hits
      |> By_file.map (List.sort_uniq Int.compare)
    in
    let files = By_file.bindings by_file |> List.map fst |> List.sort compare_files in
    let lines_of file = Option.value (By_file.find_opt file by_file) ~default:[] in
    let { definitions; notes } =
      tell_apart ~run ~remaining_sec ~root ~path ~symbol ~lines_of files
    in
    let defined =
      List.fold_left
        (fun defined { file; line } ->
           By_file.update
             file
             (fun lines -> Some (line :: Option.value lines ~default:[]))
             defined)
        By_file.empty
        definitions
    in
    let shown = List.take definitions_shown definitions in
    let lines, line_notes = definition_lines ~run ~remaining_sec ~root ~path ~place shown in
    let more = List.length definitions - List.length shown in
    let others =
      By_file.bindings by_file
      |> List.filter_map (fun (file, lines) ->
        let here = Option.value (By_file.find_opt file defined) ~default:[] in
        match List.filter (fun line -> not (List.mem line here)) lines with
        | [] -> None
        | lines -> Some (file, lines))
      |> List.sort (fun (a, a_lines) (b, b_lines) ->
        compare (is_test a, -List.length a_lines, a) (is_test b, -List.length b_lines, b))
    in
    let head =
      match definitions with
      | [] -> [ Printf.sprintf "No line was recognised as a definition of %s." symbol ]
      | _ :: _ ->
        lines @ if more > 0 then [ Printf.sprintf "and %s more" (count more "definition") ] else []
    in
    Ok
      (answer
         (head @ other_lines ~place ~at_least others @ line_notes @ notes @ search_notes search))
;;

(* --- a file --- *)

let outline ~run ~budget_sec ~root ~path =
  let* { Lookup.place; tags; ending; text } =
    Lookup.outline ~run ~timeout_sec:budget_sec ~root ~path
    |> Result.map_error (fun error -> Lane error)
  in
  let file = place_name place in
  match tags with
  | None -> Error (Outline_unfinished ending)
  | Some Lookup.Not_read -> Error (Unknown_language file)
  | Some (Lookup.Tags tags) ->
    let source = Array.of_list (String.split_on_char '\n' text) in
    let written_at line =
      if line >= 1 && line <= Array.length source then Some (String.trim source.(line - 1)) else None
    in
    (* Ctags also names what the file does not: an OCaml file's own module,
       a function without a name. Those names are not on their line. *)
    let entries =
      List.filter_map
        (fun (tag : Lookup.tag) ->
           match written_at tag.line with
           | None -> Some (tag.line, tag.name)
           | Some written when String_util.contains_substring written tag.name ->
             Some (tag.line, cut ~max_bytes:declaration_max_bytes written)
           | Some _ -> None)
        tags
      |> List.sort_uniq compare
    in
    let rec fit acc size = function
      | [] -> List.rev acc, 0
      | (line, text) :: rest as left ->
        let row = Printf.sprintf "%d: %s" line text in
        let size = size + String.length row + 1 in
        if size > Keeper_tool_shared_runtime.search_result_max_bytes
        then List.rev acc, List.length left
        else fit (row :: acc) size rest
    in
    (match entries with
     | [] -> Ok (Printf.sprintf "Ctags found no definition in %s." file)
     | _ :: _ ->
       let rows, left_out = fit [] 0 entries in
       Ok
         (answer
            ((file :: rows)
             @
             if left_out > 0
             then
               [ Printf.sprintf
                   "and %s more. Give symbol together with this path to ask for one."
                   (count left_out "line")
               ]
             else [])))
;;
