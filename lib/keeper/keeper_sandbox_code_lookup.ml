(* See the interface. The script's shape follows Keeper_sandbox_tree_search:
   refusals are exit codes the script chooses, and what a file name can hold
   is ended by NUL. *)

open Result.Syntax

type refusal =
  | Path_missing
  | Not_a_file_or_directory
  | Enter_failed
  | Outside_root
  | Unresolved
  | Root_moved
  | Is_a_directory
  | Rg_missing
  | Ctags_missing
  | Name_breaks_line

let exit_of_refusal = function
  | Path_missing -> 3
  | Not_a_file_or_directory -> 4
  | Enter_failed -> 5
  | Outside_root -> 6
  | Unresolved -> 7
  | Root_moved -> 8
  | Is_a_directory -> 9
  | Rg_missing -> 10
  | Ctags_missing -> 11
  | Name_breaks_line -> 12
;;

let refusals =
  [ Path_missing
  ; Not_a_file_or_directory
  ; Enter_failed
  ; Outside_root
  ; Unresolved
  ; Root_moved
  ; Is_a_directory
  ; Rg_missing
  ; Ctags_missing
  ; Name_breaks_line
  ]
;;

type ending =
  | Finished
  | Out_of_time
  | Ended_badly

(* A program that was stopped or failed may have answered in part, so its
   output is read under its own code. *)
let exit_of_ending = function
  | Finished -> 0
  | Out_of_time -> 20
  | Ended_badly -> 21
;;

let endings = [ Finished; Out_of_time; Ended_badly ]

type kind =
  | File
  | Directory

type place =
  { below_root : string list
  ; kind : kind
  }

type run =
  timeout_sec:float ->
  string list ->
  (int * string, refusal Keeper_sandbox_tree_read.error) result

let run_in_sandbox ~turn_sandbox_factory ~config ~meta : run =
  fun ~timeout_sec argv ->
  match
    Keeper_sandbox_read_backend.run_command_bytes
      ?turn_sandbox_factory
      ~ok_exit_codes:(List.map exit_of_ending endings @ List.map exit_of_refusal refusals)
      ~config
      ~meta
      ~command_argv:argv
      ~timeout_sec
      ()
  with
  | Error failure -> Error (Keeper_sandbox_tree_read.error_of_command_failure failure)
  | Ok (Unix.WEXITED code, output) -> Ok (code, output)
  | Ok ((Unix.WSIGNALED _ | Unix.WSTOPPED _), _) ->
    Error (Keeper_sandbox_tree_read.Unreadable "the command was stopped by a signal")
;;

(* --- the scripts --- *)

let exit_with refusal = "exit " ^ string_of_int (exit_of_refusal refusal)
let end_with ending = "exit " ^ string_of_int (exit_of_ending ending)

(* [$1] the root as configured, [$2] the path. Leaves the shell in the
   directory the path leads to, or in its file's directory, with [t] naming
   the target from there, and prints the target's real path and its kind. A
   substitution drops the line breaks at its end, which may be the name's, so
   a dot is put after them. *)
let enter =
  String.concat
    "\n"
    [ "LC_ALL=C; export LC_ALL"
    ; {|r=$(cd -P -- "$1" && pwd -P) || |} ^ exit_with Unresolved
    ; {|[ "$r" = "$1" ] || |} ^ exit_with Root_moved
    ; {|[ -e "$2" ] || |} ^ exit_with Path_missing
    ; {|o=$(readlink -f -- "$2" && printf .) || |} ^ exit_with Unresolved
    ; {|o=${o%??}|}
    ; {|case "$1" in /) ;; *) case "$o" in "$1"|"$1"/*) ;; *) |}
      ^ exit_with Outside_root
      ^ {|;; esac;; esac|}
    ; {|if [ -d "$o" ]; then k=d; d=$o; t=.; elif [ -f "$o" ]; then k=f; d=${o%/*}; t=./${o##*/}; else |}
      ^ exit_with Not_a_file_or_directory
      ^ {|; fi|}
    ; {|cd -P -- "${d:-/}" || |} ^ exit_with Enter_failed
    ; {|printf '%s\0%s\0' "$o" "$k"|}
    ]
;;

(* [timeout] exits 124 when it stopped the program. *)
let timeout_exit = 124

(* What the shell reports for a program that died writing to a pipe [head]
   had closed: 128 and SIGPIPE's number. *)
let cut_pipe_exit = 141

(* rg exits 1 when nothing matched. *)
let rg_no_match_exit = 1

(* [$3] the byte bound, [$4] rg's seconds, [$5] the name. A pipeline's
   status is its last command's, so rg's own goes to fd 3. *)
let search_script =
  String.concat
    "\n"
    [ enter
    ; {|command -v rg >/dev/null 2>&1 || |} ^ exit_with Rg_missing
    ; "exec 4>&1"
    ; {|s=$( { { timeout "$4" rg --no-config --color=never --no-heading --with-filename --line-number --null --only-matching --word-regexp --fixed-strings -e "$5" -- "$t" 3>&- 4>&- </dev/null; echo "$?" >&3; } | head -c "$3" >&4; } 3>&1 )|}
    ; Printf.sprintf
        {|case "$s" in 0|%d|%d) ;; %d) %s;; *) %s;; esac|}
        rg_no_match_exit
        cut_pipe_exit
        timeout_exit
        (end_with Out_of_time)
        (end_with Ended_badly)
    ]
;;

(* A line is read for the declaration it holds; a longer one is not read
   whole. *)
let line_max_bytes = 600

(* One line that is not JSON after each file's tags, so a reader knows which
   files Ctags came to when it was stopped on the way. *)
let file_done = "="

(* [--options=NONE] counts only as the first argument; without it the
   checkout's [.ctags.d] would decide what is read. File names come on
   stdin, where a line that starts with a dash is still an option, so every
   name is given from [./]. A name with a line break would be read as several
   names or options, so none is given: see [breaks_line]. *)
let ctags_present =
  {|command -v ctags >/dev/null 2>&1 && ctags --options=NONE --list-features 2>/dev/null | grep -q '^json ' || |}
  ^ exit_with Ctags_missing
;;

let ctags_command =
  Printf.sprintf
    {|ctags --options=NONE --links=no --sort=no --output-format=json --pattern-length-limit=%d --fields=NnKlPE --extras='+{inputFile}' --filter=yes --filter-terminator='%s
' 2>/dev/null|}
    line_max_bytes
    file_done
;;

(* What Ctags may print. 200 files of this repository's dashboard give
   2.6 MB. *)
let tags_max_bytes = 4_000_000

(* Gives the names [names] prints to Ctags for [seconds], and leaves its status
   in [s]. *)
let run_ctags ~names ~seconds =
  Printf.sprintf
    {|exec 4>&1
s=$( { { %s | timeout "%s" %s 3>&- 4>&-; echo "$?" >&3; } | head -c %d >&4; } 3>&1 )|}
    names
    seconds
    ctags_command
    (tags_max_bytes + 1)
;;

let ctags_ending =
  Printf.sprintf
    {|case "$s" in 0|%d) ;; %d) %s;; *) %s;; esac|}
    cut_pipe_exit
    timeout_exit
    (end_with Out_of_time)
    (end_with Ended_badly)
;;

(* [$3] Ctags' seconds, then the files. *)
let tags_script =
  String.concat
    "\n"
    [ enter
    ; ctags_present
    ; {|b=$3; shift 3|}
    ; run_ctags ~names:{|printf '%s\n' "$@"|} ~seconds:"$b"
    ; ctags_ending
    ]
;;

(* [opened] puts a file named from here on stdin, and holds when what was
   opened is that file: a link on the way, even one put there since the search,
   leads to another path. Call it in a subshell. *)
let opened =
  {|w=$(pwd -P && printf .); w=${w%??}; [ "$w" != / ] || w=
opened() { [ -f "$1" ] && [ ! -L "$1" ] && command exec <"$1" && [ -f /proc/self/fd/0 ] && [ "$(readlink /proc/self/fd/0)" = "$w/${1#./}" ]; }|}
;;

(* [$1], [$2] and [$3] of each round: a file and its first and last line. *)
let windows_script =
  String.concat
    "\n"
    [ enter
    ; opened
    ; "shift 2"
    ; {|while [ "$#" -ge 3 ]; do|}
    ; Printf.sprintf
        {|  ( opened "$1" && sed -n "${2},${3}p;${3}q" | cut -b 1-%d | tr -d '\000' )|}
        line_max_bytes
    ; {|  printf '\0'|}
    ; {|  shift 3|}
    ; {|done|}
    ]
;;

(* [$3] the byte bound of the text, [$4] Ctags' seconds. *)
let outline_script =
  String.concat
    "\n"
    [ enter
    ; {|[ "$k" = f ] || |} ^ exit_with Is_a_directory
    ; {|n=$(printf '\n.'); n=${n%.}; c=$(printf '\r')|}
    ; {|case "$t" in *"$n"*|*"$c"*) |} ^ exit_with Name_breaks_line ^ {|;; esac|}
    ; ctags_present
    ; opened
    ; run_ctags ~names:{|printf '%s\n' "$t"|} ~seconds:"$4"
    ; {|printf '\0'; ( opened "$t" && head -c "$3" | tr -d '\000' )|}
    ; ctags_ending
    ]
;;

let sh script operands = "sh" :: "-c" :: script :: "sh" :: operands

(* The program is stopped inside the sandbox before the host gives up on
   the command, so what it had found still comes back. *)
let margin_sec = 2.0
let shortest_run_sec = margin_sec +. 0.5

(* [timeout 0] would be no bound at all. *)
let program_seconds timeout_sec = Printf.sprintf "%.1f" (Float.max 0.1 (timeout_sec -. margin_sec))

(* --- reading the output --- *)

let unreadable detail = Error (Keeper_sandbox_tree_read.Unreadable detail)

let field text =
  match String.index_opt text '\000' with
  | Some at -> Ok (String.sub text 0 at, String.sub text (at + 1) (String.length text - at - 1))
  | None -> unreadable "the sandbox did not name the place it reached"
;;

let completed ~run ~timeout_sec ~root argv =
  let* code, output = run ~timeout_sec argv in
  match List.find_opt (fun ending -> exit_of_ending ending = code) endings with
  | None ->
    (match List.find_opt (fun refusal -> exit_of_refusal refusal = code) refusals with
     | Some refusal -> Error (Keeper_sandbox_tree_read.Refused refusal)
     | None -> unreadable (Printf.sprintf "the command exited %d" code))
  | Some ending ->
    let* reached, rest = field output in
    let* kind, rest = field rest in
    let* kind =
      match kind with
      | "f" -> Ok File
      | "d" -> Ok Directory
      | other -> unreadable (Printf.sprintf "the sandbox reached a %S" other)
    in
    (match Keeper_sandbox_tree_read.components_under ~root reached with
     | Some below_root -> Ok ({ below_root; kind }, ending, rest)
     | None -> unreadable (Printf.sprintf "the sandbox reached %S, outside %S" reached root))
;;

type hit =
  { file : string
  ; line : int
  }

type search =
  { place : place
  ; hits : hit list
  ; cut : bool
  ; ending : ending
  }

(* Grep's bound on rg's output. *)
let search_max_bytes = 1_000_000

(* rg and Ctags both name a file from [.]. *)
let here = "./"

let from_here file =
  if String.starts_with ~prefix:here file
  then String.sub file (String.length here) (String.length file - String.length here)
  else file
;;

(* [file NUL line : name LF], again and again. Two matches on one line are
   one hit. A row the bound cut has no end and is not a hit. *)
let parse_hits text =
  let rec rows acc at =
    match String.index_from_opt text at '\000' with
    | None -> Ok (List.rev acc)
    | Some nul ->
      (match String.index_from_opt text nul '\n' with
       | None -> Ok (List.rev acc)
       | Some stop ->
         let row = String.sub text (nul + 1) (stop - nul - 1) in
         let number =
           match String.index_opt row ':' with
           | Some colon -> int_of_string_opt (String.sub row 0 colon)
           | None -> None
         in
         (match number with
          | None -> unreadable (Printf.sprintf "rg gave a row without a line number: %S" row)
          | Some line ->
            let hit = { file = from_here (String.sub text at (nul - at)); line } in
            let acc =
              match acc with
              | last :: _ when last = hit -> acc
              | _ -> hit :: acc
            in
            rows acc (stop + 1)))
  in
  rows [] 0
;;

let search ~run ~timeout_sec ~root ~path ~name =
  let* place, ending, rows =
    completed
      ~run
      ~timeout_sec
      ~root
      (sh
         search_script
         [ root; path; string_of_int (search_max_bytes + 1); program_seconds timeout_sec; name ])
  in
  let* hits = parse_hits rows in
  Ok { place; hits; cut = String.length rows > search_max_bytes; ending }
;;

type tag =
  { name : string
  ; line : int
  }

type tags =
  | Tags of tag list
  | Not_read

type tagged =
  { files : (string * tags) list
  ; cut : bool
  ; ending : ending
  }

(* A file Ctags read has a tag of its own, beside its definitions. *)
type row =
  | Definition of tag
  | Mention
  | The_file

(* The line Ctags writes as [/^line$/], and whether it is all there: a line
   that was cut ends in [/] alone. *)
let line_of_pattern pattern =
  let opens = "/^" in
  if not (String.starts_with ~prefix:opens pattern)
  then None
  else (
    let whole = String.ends_with ~suffix:"$/" pattern in
    let from = String.length opens in
    let stop = String.length pattern - if whole then 2 else 1 in
    let line = Buffer.create (max 1 (stop - from)) in
    let rec unescape at =
      if at < stop
      then
        if pattern.[at] = '\\' && at + 1 < stop
        then (
          Buffer.add_char line pattern.[at + 1];
          unescape (at + 2))
        else (
          Buffer.add_char line pattern.[at];
          unescape (at + 1))
    in
    unescape from;
    Some (Buffer.contents line, whole))
;;

(* The names and the signs of a line of TypeScript, without its comments. *)
let typescript_words line =
  let length = String.length line in
  let in_name = function
    | 'a' .. 'z' | 'A' .. 'Z' | '0' .. '9' | '_' | '$' | '\128' .. '\255' -> true
    | _ -> false
  in
  let rec end_of_name at = if at < length && in_name line.[at] then end_of_name (at + 1) else at in
  let followed_by next at = at + 1 < length && line.[at + 1] = next in
  let rec words acc at =
    if at >= length
    then List.rev acc
    else (
      match line.[at] with
      | ' ' | '\t' | '\r' -> words acc (at + 1)
      | '/' when followed_by '/' at -> List.rev acc
      | '/' when followed_by '*' at ->
        (match String_util.find_substring ~pos:(at + 2) line "*/" with
         | Some close -> words acc (close + 2)
         | None -> List.rev acc)
      | c when in_name c ->
        let stop = end_of_name at in
        words (String.sub line at (stop - at) :: acc) stop
      | c -> words (String.make 1 c :: acc) (at + 1))
  in
  words [] 0
;;

(* Ctags' TypeScript parser gives a type alias for every name after [type],
   also in [import { type T }], and for the words that follow it there. An
   alias is defined where [type T] goes on to its parameters or to what it
   stands for. Where the line ends at the name, that is on the next line, or
   the name is the last of a list: a list has something before [type], or
   sets it in. *)
let defines_type_alias ~name ~pattern =
  match line_of_pattern pattern with
  | None -> true
  | Some (line, whole) ->
    let set_in = line <> "" && (line.[0] = ' ' || line.[0] = '\t') in
    let rec defined before = function
      | "type" :: named :: after when String.equal named name ->
        (match after with
         | ("=" | "<") :: _ -> true
         | [] ->
           whole
           && (match before with
               | None -> not set_in
               | Some word -> List.mem word [ "export"; "declare" ])
         | _ :: _ -> defined (Some named) after)
      | word :: after -> defined (Some word) after
      | [] -> false
    in
    defined None (typescript_words line)
;;

let row_of_tag json tag =
  match
    ( Json_util.assoc_member_opt "language" json
    , Json_util.assoc_member_opt "kind" json
    , Json_util.assoc_member_opt "pattern" json )
  with
  | Some (`String "TypeScript"), Some (`String "alias"), Some (`String pattern)
    when not (defines_type_alias ~name:tag.name ~pattern) -> Mention
  | _ -> Definition tag
;;

let parse_row row =
  match Yojson.Safe.from_string row with
  | exception Yojson.Json_error _ -> None
  | json ->
    (match
       ( Json_util.assoc_member_opt "extras" json
       , Json_util.assoc_member_opt "name" json
       , Json_util.assoc_member_opt "line" json )
     with
     | Some (`String "inputFile"), _, _ -> Some The_file
     | _, Some (`String name), Some (`Int line) -> Some (row_of_tag json { name; line })
     | _ -> None)
;;

(* One file's rows. A row that does not read leaves the file unread: its
   definitions are not known to be all there. *)
let tags_of_rows rows =
  let rec read ~known acc = function
    | [] -> if known then Tags (List.rev acc) else Not_read
    | row :: rest ->
      (match parse_row row with
       | Some The_file -> read ~known:true acc rest
       | Some (Definition tag) -> read ~known (tag :: acc) rest
       | Some Mention -> read ~known acc rest
       | None -> Not_read)
  in
  read ~known:false [] rows
;;

(* The rows of each file Ctags finished. Rows after the last mark belong to
   a file it was stopped in. *)
let finished_files text =
  let rec split acc rows = function
    | [] -> List.rev acc
    | line :: rest when String.equal line file_done -> split (List.rev rows :: acc) [] rest
    | line :: rest -> split acc (line :: rows) rest
  in
  split [] [] (String.split_on_char '\n' text) |> List.map tags_of_rows
;;

(* Ctags ends a name on its stdin at either. *)
let breaks_line file = String.contains file '\n' || String.contains file '\r'

let tags ~run ~timeout_sec ~root ~path ~files =
  let files = List.filter (fun file -> not (breaks_line file)) files in
  if files = []
  then Ok { files = []; cut = false; ending = Finished }
  else
    let* _place, ending, text =
      completed
        ~run
        ~timeout_sec
        ~root
        (sh
           tags_script
           (root :: path :: program_seconds timeout_sec :: List.map (fun file -> here ^ file) files))
    in
    let read = finished_files text in
    let rec pair acc files read =
      match files, read with
      | file :: files, tags :: read -> pair ((file, tags) :: acc) files read
      | _, [] ->
        Ok { files = List.rev acc; cut = String.length text > tags_max_bytes; ending }
      | [], _ :: _ -> unreadable "Ctags answered for more files than it was given"
    in
    pair [] files read
;;

type window =
  { file : string
  ; first : int
  ; last : int
  }

let windows ~run ~timeout_sec ~root ~path = function
  | [] -> Ok []
  | asked ->
    let operands =
      List.concat_map
        (fun { file; first; last } -> [ here ^ file; string_of_int first; string_of_int last ])
        asked
    in
    let* _place, _ending, text =
      completed ~run ~timeout_sec ~root (sh windows_script (root :: path :: operands))
    in
    (match List.rev (String.split_on_char '\000' text) with
     | "" :: answered when List.length answered = List.length asked ->
       Ok
         (List.rev_map
            (fun lines ->
               match List.rev (String.split_on_char '\n' lines) with
               | "" :: lines -> List.rev lines
               | lines -> List.rev lines)
            answered)
     | _ -> unreadable "the sandbox did not answer for every window")
;;

type outline =
  { place : place
  ; tags : tags option
  ; ending : ending
  ; text : string
  }

let outline_max_bytes = search_max_bytes

let outline ~run ~timeout_sec ~root ~path =
  let* place, ending, rest =
    completed
      ~run
      ~timeout_sec
      ~root
      (sh
         outline_script
         [ root; path; string_of_int outline_max_bytes; program_seconds timeout_sec ])
  in
  let* rows, text = field rest in
  match finished_files rows with
  | [] -> Ok { place; tags = None; ending; text }
  | [ tags ] -> Ok { place; tags = Some tags; ending; text }
  | _ :: _ :: _ -> unreadable "Ctags answered for more files than it was given"
;;
