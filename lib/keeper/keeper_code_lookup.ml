(* See the interface. *)

module Lookup = Keeper_sandbox_code_lookup
open Result.Syntax

type failure =
  | Lane of Lookup.refusal Keeper_sandbox_tree_read.error
  | Search_failed
  | Unknown_language of string
  | Outline_unfinished of Lookup.ending

type definition_entry =
  { path : string
  ; line : int
  ; declaration : string option
  ; comment : string option
  }

type other_file_hits =
  { path : string
  ; lines : int list
  }

type by_name_result =
  { symbol : string
  ; place : string
  ; definitions : definition_entry list
  ; other_places : other_file_hits list
  ; search_truncated : bool
  ; definitions_complete : bool
  ; truncated : bool
  ; notes : string list
  }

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
  ; evidence : Lookup.evidence
  }

let confirmed_alias ~name text =
  (* Do not bridge a cut between the name and a following assignment.
     Bound outline excerpts by the same limit as search windows. *)
  let rec excerpt = function
    | [] -> []
    | line :: _ when String.length line >= Lookup.line_max_bytes ->
      [ String.sub line 0 Lookup.line_max_bytes ]
    | line :: rest -> line :: excerpt rest
  in
  match excerpt text with
  | [] -> false
  | line :: following -> Keeper_typescript_alias.has_assignment ~name ~line ~following
;;

let priority = function
  | Lookup.Tagged | Alias_assignment -> true
  | Alias_candidate -> false
;;

let indent text =
  let rec count at =
    if at < String.length text && (text.[at] = ' ' || text.[at] = '\t') then count (at + 1) else at
  in
  count 0
;;

let is_blank text = String.equal (String.trim text) ""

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

(* The comments a tool of the language shows for a definition. *)
type comment_marks =
  { opens : string
  ; closes : string
  ; may_be_for_the_next : bool  (** The language also reads it as about what comes after it. *)
  }

let ocaml_comment = { opens = "(**"; closes = "*)"; may_be_for_the_next = true }
let docstring = { opens = {|"""|}; closes = {|"""|}; may_be_for_the_next = false }
let block_comment = { opens = "/**"; closes = "*/"; may_be_for_the_next = true }
let marks_after = [ ocaml_comment; docstring ]
let marks_before = [ ocaml_comment; block_comment ]

(* A line of stars opens a plain comment. *)
let opens_with mark text =
  let text = String.trim text in
  String.starts_with ~prefix:mark.opens text
  && not (String.ends_with ~suffix:"*" mark.opens && String.starts_with ~prefix:(mark.opens ^ "*") text)
;;

let opened_by marks text = List.find_opt (fun mark -> opens_with mark text) marks

let without_open mark text =
  let text = String.trim text in
  let length = String.length mark.opens in
  String.sub text length (String.length text - length)
;;

let comment_text lines =
  let without_star line =
    let line = String.trim line in
    if String.starts_with ~prefix:"* " line
    then String.sub line 2 (String.length line - 2)
    else if String.equal line "*"
    then ""
    else line
  in
  one_line (List.map without_star lines)
  |> String_util.trim_nonempty
  |> Option.map (cut ~max_bytes:comment_max_bytes)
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
      (not (is_blank text))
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

(* The lines up to the one that closes the comment, and the lines after it.
   A comment longer than what was read ends where that ends. *)
let until_close mark lines =
  let rec take acc = function
    | [] -> List.rev acc, []
    | text :: rest ->
      (match String_util.find_substring text mark.closes with
       | Some at -> List.rev (String.sub text 0 at :: acc), rest
       | None -> take (text :: acc) rest)
  in
  take [] lines
;;

(* The comment that starts right after a declaration indented by [level]. One
   that also touches the next declaration may be about that one, unless it is
   set deeper than both. *)
let comment_after ~level = function
  | [] -> None
  | first :: rest ->
    (match opened_by marks_after first with
     | None -> None
     | Some mark ->
       let text, below = until_close mark (without_open mark first :: rest) in
       let stands_alone =
         match below with
         | [] -> true
         | next :: _ -> is_blank next
       in
       if (not mark.may_be_for_the_next) || indent first > level || stands_alone
       then comment_text text
       else None)
;;

(* The comment that ends right before a declaration indented by [level]. Going
   back from its end, another comment's end means this one was not opened as
   a documentation comment. *)
let comment_before ~file ~level before =
  match List.rev before with
  | [] -> None
  | last :: earlier ->
    let ends_with mark = String.ends_with ~suffix:mark.closes (String.trim last) in
    (match List.find_opt ends_with marks_before with
     | None -> None
     | Some mark ->
       (* In an interface a comment that touches both sides is as likely
          about the declaration above it. *)
       let touches_above = function
         | above :: _ -> String.ends_with ~suffix:".mli" file && not (is_blank above)
         | [] -> false
       in
       let rec back acc = function
         | [] -> None
         | text :: _ when String_util.contains_substring text mark.closes -> None
         | text :: earlier when opens_with mark text ->
           if indent text > level || touches_above earlier
           then None
           else comment_text (without_open mark text :: acc)
         | text :: earlier -> back (text :: acc) earlier
       in
       let last =
         match String_util.rfind_substring last mark.closes with
         | Some at -> String.sub last 0 at
         | None -> last
       in
       back [] (last :: earlier))
;;

let first_line_around line = max 1 (line - lines_around)

(* What is written at a definition: the declaration, and the comment. *)
let written { file; line; _ } lines =
  let at = line - first_line_around line in
  let before = List.take at lines
  and from = List.drop at lines in
  let text, after = declaration ~file from in
  let level =
    match from with
    | first :: _ -> indent first
    | [] -> 0
  in
  let comment =
    match comment_after ~level after with
    | Some _ as comment -> comment
    | None -> comment_before ~file ~level before
  in
  Option.map
    (fun text -> cut ~max_bytes:declaration_max_bytes text, comment)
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
module Int_map = Map.Make (Int)

(* How the definitions were told apart from the rest. *)
type told_apart =
  { definitions : definition list
  ; notes : string list
  ; complete : bool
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
  | Is_a_directory
  | Name_breaks_line
  | Confidential_path
  | Place_changed -> "the place changed after the search. Ask again."
;;

let is_fatal_refusal ~exclude_confidential : Lookup.refusal -> bool = function
  | Confidential_path | Place_changed -> exclude_confidential
  | Path_missing
  | Not_a_file_or_directory
  | Enter_failed
  | Outside_root
  | Unresolved
  | Root_moved
  | Is_a_directory
  | Rg_missing
  | Ctags_missing
  | Name_breaks_line -> false
;;

(* [lines_of] gives the lines of a file that hold the name. A tag on another
   line is a name the file does not write, such as an OCaml file's own
   module. *)
let tell_apart ~exclude_confidential ~expected_place ~run ~remaining_sec ~root ~path ~symbol ~lines_of files =
  let chosen = List.take files_told_apart files in
  let total = List.length files in
  let left_out = total - List.length chosen in
  let unknown detail =
    Ok { definitions = []; notes = [ "Definitions are not told apart: " ^ detail ]; complete = false }
  in
  let timeout_sec = remaining_sec () in
  if timeout_sec < Lookup.shortest_run_sec
  then unknown "the search took all the time there was. Narrow it with cwd or path."
  else (
    match
      Lookup.tags_with
        ~exclude_confidential
        ~expected_place:(Some expected_place)
        ~run
        ~timeout_sec
        ~root
        ~path
        ~files:chosen
    with
    | Error (Keeper_sandbox_tree_read.Refused refusal) ->
      if is_fatal_refusal ~exclude_confidential refusal
      then Error (Lane (Keeper_sandbox_tree_read.Refused refusal))
      else unknown (later_refusal refusal)
    | Error (Keeper_sandbox_tree_read.Not_running detail | Keeper_sandbox_tree_read.Unreadable detail)
      -> unknown (detail ^ ".")
    | Ok { files = read; cut; ending } ->
      let definitions =
        List.concat_map
          (fun (file, tags) ->
             match (tags : Lookup.tags) with
             | Lookup.Not_read -> []
             | Lookup.Tags tags ->
               let evidence_at =
                 List.fold_left
                   (fun found (tag : Lookup.tag) ->
                      if not (String.equal tag.name symbol) then found
                      else
                        Int_map.update tag.line
                          (function
                            | Some Lookup.Tagged -> Some Lookup.Tagged
                            | Some Lookup.Alias_assignment when tag.evidence = Lookup.Alias_candidate ->
                              Some Lookup.Alias_assignment
                            | Some (Alias_assignment | Alias_candidate) | None -> Some tag.evidence)
                          found)
                   Int_map.empty
                   tags
               in
               List.filter_map
                 (fun line ->
                    Option.map (fun evidence -> { file; line; evidence }) (Int_map.find_opt line evidence_at))
                 (lines_of file))
          read
      in
      let not_read =
        List.length (List.filter (fun (_, tags) -> tags = Lookup.Not_read) read)
      in
      let not_reached = List.length chosen - List.length read in
      let complete =
        left_out = 0 && not_read = 0 && not_reached = 0 && (not cut) && ending = Lookup.Finished
      in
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
        @ (if not_reached > 0 && cut
           then
             [ Printf.sprintf
                 "Ctags' output reached its size limit with %s not looked at for definitions. Narrow \
                  the search with cwd or path."
                 (count not_reached "file")
             ]
           else if not_reached > 0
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
      Ok { definitions; notes; complete })
;;

(* Stay within the search output budget even for full windows of long
   lines. Each line has a newline and each window a NUL terminator. *)
let windows_per_batch =
  let most = ((2 * lines_around) + 1) * (Lookup.line_max_bytes + 1) + 1 in
  max 1 (Lookup.search_max_bytes / most)
;;

type batch_error =
  | Fatal_batch of failure
  | Soft_batch of string

let read_batch ~exclude_confidential ~expected_place ~run ~remaining_sec ~root ~path batch =
  let windows =
    List.map
      (fun { file; line; _ } ->
         { Lookup.file; first = first_line_around line; last = line + lines_around })
      batch
  in
  let timeout_sec = remaining_sec () in
  if timeout_sec < Lookup.shortest_run_sec then Error (Soft_batch "time ran out.")
  else
    Lookup.windows_with
      ~exclude_confidential
      ~expected_place:(Some expected_place)
      ~run
      ~timeout_sec
      ~root
      ~path
      windows
    |> Result.map_error (function
      | Keeper_sandbox_tree_read.Refused refusal ->
        if is_fatal_refusal ~exclude_confidential refusal
        then Fatal_batch (Lane (Keeper_sandbox_tree_read.Refused refusal))
        else Soft_batch (later_refusal refusal)
      | Keeper_sandbox_tree_read.Not_running detail | Keeper_sandbox_tree_read.Unreadable detail ->
        Soft_batch (detail ^ "."))
;;

let definition_entry_of ~place (definition, text) : definition_entry =
  let declaration, comment =
    match written definition text with
    | None -> None, None
    | Some (decl, comment) ->
      Some (String_util.sanitize_utf8 decl), Option.map String_util.sanitize_utf8 comment
  in
  { path = String_util.sanitize_utf8 (from_root place definition.file)
  ; line = definition.line
  ; declaration
  ; comment
  }
;;

let format_definition_entry ({ path; line; declaration; comment } : definition_entry) =
  let where = Printf.sprintf "%s:%d" path line in
  match declaration, comment with
  | None, (None | Some _) -> [ where ]
  | Some text, None -> [ where ^ " " ^ text ]
  | Some text, Some comment -> [ where ^ " " ^ text; "    " ^ comment ]
;;

let alias_notes = function
  | 0 -> []
  | n ->
    [ Printf.sprintf
        "No assignment was confirmed for %s in the source excerpts. These can include imports or declarations outside the excerpts."
        (count n "TypeScript alias tag")
    ]
;;

let checked_source ~symbol (found, missing, rejected) candidate text =
  match candidate.evidence with
  | Lookup.Tagged -> (candidate, text) :: found, missing, rejected
  | Alias_assignment | Alias_candidate ->
    (match List.drop (candidate.line - first_line_around candidate.line) text with
     | [] -> found, missing + 1, rejected
     | from when confirmed_alias ~name:symbol from -> (candidate, text) :: found, missing, rejected
     | _ :: _ -> found, missing, rejected + 1)
;;

(* One name can be imported in every file. The size of a source read
   does not shrink to one when only one display slot remains. *)
let read_definitions ~exclude_confidential ~run ~remaining_sec ~root ~path ~place ~symbol candidates =
  let first, pending = List.partition (fun d -> priority d.evidence) candidates in
  let finish (found, missing, rejected) remaining ~batch_failed notes =
    (* Ordinary tags identify definitions even if the source is missing.
       For aliases the tag alone only identifies another use. *)
    let tagged =
      List.filter_map
        (fun d ->
           match d.evidence with
           | Lookup.Tagged -> Some (d, [])
           | Alias_assignment | Alias_candidate -> None)
        remaining
    in
    let unchecked = missing + List.length remaining - List.length tagged in
    let notes =
      if unchecked = 0 then notes
      else
        Printf.sprintf
          "The source was not checked for %s with possible TypeScript aliases. Those hits remain among the other places."
          (count unchecked "line")
        :: notes
    in
    let known = List.rev_append found tagged in
    let read_complete = (not batch_failed) && unchecked = 0 in
    Ok
      ( List.map fst known
      , List.map (definition_entry_of ~place) known
      , notes @ alias_notes rejected
      , read_complete )
  in
  let rec fill limit left ((found, _, _) as seen) rest =
    if left = 0 || rest = [] || List.length found >= definitions_shown
    then finish seen rest ~batch_failed:false []
    else (
      let batch = List.take (min left limit) rest in
      match
        read_batch
          ~exclude_confidential
          ~expected_place:place
          ~run
          ~remaining_sec
          ~root
          ~path
          batch
      with
      | Error (Fatal_batch failure) -> Error failure
      | Error (Soft_batch detail) ->
        finish seen rest ~batch_failed:true [ "A batch of source excerpts could not be read: " ^ detail ]
      | Ok texts ->
        let seen = List.fold_left2 (checked_source ~symbol) seen batch texts in
        let read = List.length batch in
        fill windows_per_batch (left - read) seen (List.drop read rest))
  in
  (* Avoid reading extra context when six likely definitions will do. *)
  let initial =
    if List.length first >= definitions_shown then min definitions_shown windows_per_batch
    else windows_per_batch
  in
  fill initial files_told_apart ([], 0, 0) (first @ pending)
;;

let format_other_places ~truncated (others : other_file_hits list) =
  let total =
    List.fold_left (fun sum ({ path = _; lines } : other_file_hits) -> sum + List.length lines) 0 others
  in
  let shown = List.take other_files_shown others in
  let left_out = List.length others - List.length shown in
  let row ({ path; lines } : other_file_hits) =
    let numbers = List.map string_of_int (List.take lines_shown_per_file lines) in
    let more = List.length lines - List.length numbers in
    Printf.sprintf
      "  %s: %s%s"
      path
      (String.concat ", " numbers)
      (if more > 0 then Printf.sprintf " and %d more" more else "")
  in
  match others with
  | [] ->
    [ (if truncated
       then "No other place was found before the search stopped."
       else "It appears nowhere else.")
    ]
  | _ :: _ ->
    (Printf.sprintf
       "The name also appears on %s%s in %s:"
       (if truncated then "at least " else "")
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

let by_name_structured ~exclude_confidential ~run ~budget_sec ~root ~path ~symbol
    : (by_name_result, failure) result =
  let started = Tool_timing.start () in
  let remaining_sec () = budget_sec -. (Tool_timing.elapsed_ms started /. 1000.) in
  let* (search : Lookup.search) =
    Lookup.search_with ~exclude_confidential ~run ~timeout_sec:budget_sec ~root ~path ~name:symbol
    |> Result.map_error (fun error -> Lane error)
  in
  let search_truncated = search.cut || search.ending <> Lookup.Finished in
  let place = search.place in
  match search.hits, search.ending with
  | [], Lookup.Ended_badly -> Error Search_failed
  | [], (Lookup.Finished | Lookup.Out_of_time) ->
    let definitions_complete = not search_truncated in
    Ok
      { symbol = String_util.sanitize_utf8 symbol
      ; place = String_util.sanitize_utf8 (place_name place)
      ; definitions = []
      ; other_places = []
      ; search_truncated
      ; definitions_complete
      ; truncated = search_truncated
      ; notes = List.map String_util.sanitize_utf8 (search_notes search)
      }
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
    let* { definitions = candidates; notes; complete = tell_complete } =
      tell_apart
        ~exclude_confidential
        ~expected_place:place
        ~run
        ~remaining_sec
        ~root
        ~path
        ~symbol
        ~lines_of
        files
    in
    let* definitions, definition_entries, line_notes, read_complete =
      read_definitions ~exclude_confidential ~run ~remaining_sec ~root ~path ~place ~symbol candidates
    in
    let defined =
      List.fold_left
        (fun defined { file; line; _ } ->
           By_file.update
             file
             (fun lines -> Some (line :: Option.value lines ~default:[]))
             defined)
        By_file.empty
        definitions
    in
    let other_places =
      By_file.bindings by_file
      |> List.filter_map (fun (file, lines) ->
        let here = Option.value (By_file.find_opt file defined) ~default:[] in
        match List.filter (fun line -> not (List.mem line here)) lines with
        | [] -> None
        | lines -> Some (file, lines))
      |> List.sort (fun (a, a_lines) (b, b_lines) ->
        compare (is_test a, -List.length a_lines, a) (is_test b, -List.length b_lines, b))
      |> List.map (fun (file, lines) : other_file_hits ->
        { path = String_util.sanitize_utf8 (from_root place file); lines })
    in
    let definitions_complete = (not search_truncated) && tell_complete && read_complete in
    let truncated = search_truncated || not definitions_complete in
    Ok
      { symbol = String_util.sanitize_utf8 symbol
      ; place = String_util.sanitize_utf8 (place_name place)
      ; definitions = definition_entries
      ; other_places
      ; search_truncated
      ; definitions_complete
      ; truncated
      ; notes = List.map String_util.sanitize_utf8 (line_notes @ notes @ search_notes search)
      }
;;

let format_by_name (result : by_name_result) =
  match result.definitions, result.other_places with
  | [], [] ->
    answer
      (Printf.sprintf
         (if result.search_truncated
          then
            "The search of %s stopped before it found %s. Hidden and ignored files are not \
             searched."
          else
            "Nothing under %s holds %s as a whole word. Hidden and ignored files are not \
             searched.")
         result.place
         result.symbol
       :: result.notes)
  | (_ :: _ as definitions), (([] | _ :: _) as other_places)
  | ([] as definitions), (_ :: _ as other_places) ->
    let head =
      match definitions with
      | [] -> [ Printf.sprintf "No line was recognised as a definition of %s." result.symbol ]
      | _ :: _ ->
        let shown = List.take definitions_shown definitions in
        let more = List.length definitions - List.length shown in
        List.concat_map format_definition_entry shown
        @ if more > 0 then [ Printf.sprintf "and %s more" (count more "definition") ] else []
    in
    answer
      (head @ format_other_places ~truncated:result.search_truncated other_places @ result.notes)
;;

let by_name ~run ~budget_sec ~root ~path ~symbol =
  Result.map
    format_by_name
    (by_name_structured ~exclude_confidential:false ~run ~budget_sec ~root ~path ~symbol)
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
    let supported (tag : Lookup.tag) =
      match tag.evidence with
      | Lookup.Tagged -> true
      | Alias_assignment | Alias_candidate ->
        let first = tag.line - 1 in
        first >= 0 && first < Array.length source
        && confirmed_alias ~name:tag.name
             (Array.sub source first (min (lines_around + 1) (Array.length source - first))
              |> Array.to_list)
    in
    let visible, rejected = List.partition supported tags in
    let notes = alias_notes (List.length rejected) in
    let entries =
      List.filter_map
        (fun (tag : Lookup.tag) ->
           match written_at tag.line with
           | None -> Some (tag.line, tag.name)
           | Some written when String_util.contains_substring written tag.name ->
             Some (tag.line, cut ~max_bytes:declaration_max_bytes written)
           | Some _ -> None)
        visible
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
     | [] when notes = [] -> Ok (Printf.sprintf "Ctags found no definition in %s." file)
     | [] -> Ok (answer (file :: notes))
     | _ :: _ ->
       let rows, left_out = fit [] (String.length (answer (file :: notes))) entries in
       Ok
         (answer
            ((file :: notes @ rows)
             @
             if left_out > 0
             then
               [ Printf.sprintf
                   "and %s more. Give symbol together with this path to ask for one."
                   (count left_out "line")
               ]
             else [])))
;;
