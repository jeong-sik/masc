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
  | Confidential_path
  | Place_changed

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
  | Confidential_path -> 13
  | Place_changed -> 14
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
  ; Confidential_path
  ; Place_changed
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
(* Reject any resolved component below [$1] that matches
   {!Workspace_confidential_path.path_has_confidential_component} (splitting on
   both [/] and [\]) before running [rg], [ctags], or excerpt reads. Uses a
   pure POSIX loop without word splitting or glob expansion so spaces and
   metacharacters stay literal. *)
let check_not_confidential =
  String.concat
    "\n"
    [ {|check_path=$(printf '%s.' "${o#"$1"}" | tr '\134A-Z' '/a-z')|}
    ; {|check_path=${check_path%.}|}
    ; {|while [ -n "$check_path" ]; do|}
    ; {|  check_path=${check_path#/}|}
    ; {|  seg=${check_path%%/*}|}
    ; {|  case "$check_path" in */*) check_path=${check_path#*/} ;; *) check_path= ;; esac|}
    ; {|  [ -n "$seg" ] || continue|}
    ; {|  case "$seg" in .git|.ssh|.masc*|.env*|*.env|*credentials*) |}
      ^ exit_with Confidential_path
      ^ {| ;; esac|}
    ; {|done|}
    ]
;;

let enter_with ~exclude_confidential =
  String.concat
    "\n"
    ([ "LC_ALL=C; export LC_ALL"
     ; {|r=$(cd -P -- "$1" && pwd -P) || |} ^ exit_with Unresolved
     ; {|[ "$r" = "$1" ] || |} ^ exit_with Root_moved
     ; {|[ -e "$2" ] || |} ^ exit_with Path_missing
     ; {|o=$(readlink -f -- "$2" && printf .) || |} ^ exit_with Unresolved
     ; {|o=${o%??}|}
     ; {|case "$1" in /) ;; *) case "$o" in "$1"|"$1"/*) ;; *) |}
       ^ exit_with Outside_root
       ^ {|;; esac;; esac|}
     ]
     @ (if exclude_confidential then [ check_not_confidential ] else [])
     @ [ {|if [ -d "$o" ]; then k=d; d=$o; t=.; elif [ -f "$o" ]; then k=f; d=${o%/*}; t=./${o##*/}; else |}
         ^ exit_with Not_a_file_or_directory
         ^ {|; fi|}
       ; {|cd -P -- "${d:-/}" || |} ^ exit_with Enter_failed
       ; {|printf '%s\0%s\0' "$o" "$k"|}
       ])
;;

let enter = enter_with ~exclude_confidential:false

let rg_confidential_globs =
  {|--iglob '!.git' --iglob '!.git/**' --iglob '!.masc*' --iglob '!.masc*/**' --iglob '!.env*' --iglob '!.env*/**' --iglob '!*.env' --iglob '!*.env/**' --iglob '!.ssh' --iglob '!.ssh/**' --iglob '!*credentials*' --iglob '!*credentials*/**'|}
;;

(* [timeout] exits 124 when it stopped the program. *)
let timeout_exit = 124

(* What the shell reports for a program that died writing to a pipe [head]
   had closed: 128 and SIGPIPE's number. *)
let cut_pipe_exit = 141

(* rg exits 1 when nothing matched. *)
let rg_no_match_exit = 1

(* Streaming pre-budget confidential row filter matching
   {!Workspace_confidential_path.path_has_confidential_component} byte-for-byte
   (splitting on both [/] and [\], ASCII case-folding). Counts and caps output
   bytes ONLY on allowed records so confidential files can never consume search
   budget, displace allowed hits, or trigger [cut]/[truncated]. *)
let confidential_filter_py =
  {|import sys
limit = int(sys.argv[1])
stdin = sys.stdin.buffer
stdout = sys.stdout.buffer
def bad_comp(c):
    c = c.lower()
    return (
        c == b".git"
        or c == b".ssh"
        or c.startswith(b".masc")
        or c.startswith(b".env")
        or c.endswith(b".env")
        or b"credentials" in c
    )
def is_conf(path):
    for part in path.replace(b"\\", b"/").split(b"/"):
        if part and bad_comp(part):
            return True
    return False
buf = bytearray()
written = 0
while True:
    chunk = stdin.read(65536)
    if not chunk:
        break
    buf.extend(chunk)
    pos = 0
    while True:
        nul = buf.find(b"\x00", pos)
        if nul < 0:
            break
        nl = buf.find(b"\n", nul + 1)
        if nl < 0:
            break
        path = bytes(buf[pos:nul])
        if path.startswith(b"./"):
            path = path[2:]
        if not is_conf(path):
            rec = bytes(buf[pos:nl + 1])
            rem = limit - written
            if len(rec) >= rem:
                if rem > 0:
                    stdout.write(rec[:rem])
                    stdout.flush()
                sys.exit(0)
            stdout.write(rec)
            written += len(rec)
        pos = nl + 1
    if pos:
        del buf[:pos]
stdout.flush()
|}
;;

(* [$3] the byte bound, [$4] rg's seconds, [$5] the name (and [$6] the
   pre-budget confidential filter when [exclude_confidential] is [true]). A
   pipeline's status is its last command's, so stage exits go to fd 3. *)
let make_search_script ~exclude_confidential =
  if not exclude_confidential
  then
    String.concat
      "\n"
      [ enter_with ~exclude_confidential:false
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
  else
    String.concat
      "\n"
      [ enter_with ~exclude_confidential:true
      ; {|command -v rg >/dev/null 2>&1 || |} ^ exit_with Rg_missing
      ; {|if command -v python3 >/dev/null 2>&1; then py=python3; elif [ -x /usr/bin/python3 ]; then py=/usr/bin/python3; elif [ -x /usr/local/bin/python3 ]; then py=/usr/local/bin/python3; else |}
        ^ end_with Ended_badly
        ^ {|; fi|}
      ; "exec 4>&1"
      ; Printf.sprintf
          {|st=$( { { timeout "$4" rg --no-config --color=never --no-heading --with-filename --line-number --null --only-matching --word-regexp --fixed-strings %s -e "$5" -- "$t" 3>&- 4>&- </dev/null; echo "r$?" >&3; } | { "$py" -I -S -c "$6" "$3" >&4 3>&- 4>&-; echo "f$?" >&3; }; } 3>&1 )|}
          rg_confidential_globs
      ; {|r=; f=; for l in $st; do case "$l" in r*) r=${l#r};; f*) f=${l#f};; esac; done|}
      ; {|case "$f" in 0) ;; *) |} ^ end_with Ended_badly ^ {|;; esac|}
      ; Printf.sprintf
          {|case "$r" in 0|%d|%d) ;; %d) %s;; *) %s;; esac|}
          rg_no_match_exit
          cut_pipe_exit
          timeout_exit
          (end_with Out_of_time)
          (end_with Ended_badly)
      ]
;;

let search_script = make_search_script ~exclude_confidential:false
let search_script_filtered = make_search_script ~exclude_confidential:true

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
let make_tags_script ~exclude_confidential =
  String.concat
    "\n"
    [ enter_with ~exclude_confidential
    ; ctags_present
    ; {|b=$3; shift 3|}
    ; run_ctags ~names:{|printf '%s\n' "$@"|} ~seconds:"$b"
    ; ctags_ending
    ]
;;

let tags_script = make_tags_script ~exclude_confidential:false
let tags_script_filtered = make_tags_script ~exclude_confidential:true

(* [opened] puts a file named from here on stdin, and holds when what was
   opened is that file: a link on the way, even one put there since the search,
   leads to another path. Call it in a subshell. *)
let opened =
  {|w=$(pwd -P && printf .); w=${w%??}; [ "$w" != / ] || w=
opened() { [ -f "$1" ] && [ ! -L "$1" ] && command exec <"$1" && [ -f /proc/self/fd/0 ] && [ "$(readlink /proc/self/fd/0)" = "$w/${1#./}" ]; }|}
;;

(* [$1], [$2] and [$3] of each round: a file and its first and last line. *)
let make_windows_script ~exclude_confidential =
  String.concat
    "\n"
    [ enter_with ~exclude_confidential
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

let windows_script = make_windows_script ~exclude_confidential:false
let windows_script_filtered = make_windows_script ~exclude_confidential:true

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

let place_is_confidential (place : place) =
  List.exists Workspace_confidential_path.path_has_confidential_component place.below_root
;;

let same_kind a b =
  match a, b with
  | File, File | Directory, Directory -> true
  | File, Directory | Directory, File -> false
;;

let same_place (a : place) (b : place) =
  same_kind a.kind b.kind && List.equal String.equal a.below_root b.below_root
;;

let verify_place ~exclude_confidential ~expected_place place =
  if exclude_confidential && place_is_confidential place
  then Error (Keeper_sandbox_tree_read.Refused Confidential_path)
  else (
    match expected_place with
    | Some expected when not (same_place expected place) ->
      Error (Keeper_sandbox_tree_read.Refused Place_changed)
    | Some _ | None -> Ok ())
;;

let search_with_max_bytes ~max_bytes ~exclude_confidential ~run ~timeout_sec ~root ~path ~name =
  let max_bytes = max 0 max_bytes in
  let script, args =
    if exclude_confidential
    then
      ( search_script_filtered
      , [ root
        ; path
        ; string_of_int (max_bytes + 1)
        ; program_seconds timeout_sec
        ; name
        ; confidential_filter_py
        ] )
    else
      ( search_script
      , [ root; path; string_of_int (max_bytes + 1); program_seconds timeout_sec; name ] )
  in
  let* place, ending, rows = completed ~run ~timeout_sec ~root (sh script args) in
  let* () = verify_place ~exclude_confidential ~expected_place:None place in
  let* hits = parse_hits rows in
  let hits =
    if exclude_confidential
    then
      List.filter
        (fun (hit : hit) -> not (Workspace_confidential_path.path_has_confidential_component hit.file))
        hits
    else hits
  in
  Ok { place; hits; cut = String.length rows > max_bytes; ending }
;;

let search_with ~exclude_confidential ~run ~timeout_sec ~root ~path ~name =
  search_with_max_bytes
    ~max_bytes:search_max_bytes
    ~exclude_confidential
    ~run
    ~timeout_sec
    ~root
    ~path
    ~name
;;

let search ~run ~timeout_sec ~root ~path ~name =
  search_with ~exclude_confidential:false ~run ~timeout_sec ~root ~path ~name
;;

(** Ctags' TypeScript parser also tags imports as aliases. A pattern
    containing an assignment can guide which lines to read first. Both
    alias cases require a source line before reporting a definition. *)
type evidence =
  | Tagged
  | Alias_assignment
  | Alias_candidate

type tag =
  { name : string
  ; line : int
  ; evidence : evidence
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
  | The_file

(* A line cut by Ctags ends in [/] instead of [$/]. This is only a
   hint for the order in which to read the actual lines. *)
let line_of_pattern pattern =
  let opens = "/^" in
  if not (String.starts_with ~prefix:opens pattern && String.ends_with ~suffix:"/" pattern)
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
    Some (Buffer.contents line))
;;

let evidence json ~name =
  match
    ( Json_util.assoc_member_opt "language" json
    , Json_util.assoc_member_opt "kind" json )
  with
  | Some (`String "TypeScript"), Some (`String "alias") ->
    (match Json_util.assoc_member_opt "pattern" json with
     | Some (`String pattern) ->
       (match line_of_pattern pattern with
        | Some line when Keeper_typescript_alias.has_assignment ~name ~line ~following:[] ->
          Alias_assignment
        | Some _ | None -> Alias_candidate)
     | _ -> Alias_candidate)
  | (None | Some `Null), Some (`String "alias")
  | Some (`String "TypeScript"), (None | Some `Null) -> Alias_candidate
  | _ -> Tagged
;;

let parse_row row =
  match Yojson.Safe.from_string row with
  | exception Yojson.Json_error _ -> None
  | json when Json_util.assoc_member_opt "_type" json = Some (`String "tag") ->
    (match
       ( Json_util.assoc_member_opt "extras" json
       , Json_util.assoc_member_opt "name" json
       , Json_util.assoc_member_opt "line" json )
     with
     | Some (`String "inputFile"), _, _ -> Some The_file
     | _, Some (`String name), Some (`Int line) when name <> "" && line > 0 ->
       Some (Definition { name; line; evidence = evidence json ~name })
     | _ -> None)
  | _ -> None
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

let tags_with ~exclude_confidential ~expected_place ~run ~timeout_sec ~root ~path ~files =
  let files =
    List.filter
      (fun file ->
         (not (breaks_line file))
         && ((not exclude_confidential)
             || not (Workspace_confidential_path.path_has_confidential_component file)))
      files
  in
  if files = []
  then Ok { files = []; cut = false; ending = Finished }
  else (
    let script = if exclude_confidential then tags_script_filtered else tags_script in
    let* place, ending, text =
      completed
        ~run
        ~timeout_sec
        ~root
        (sh
           script
           (root :: path :: program_seconds timeout_sec :: List.map (fun file -> here ^ file) files))
    in
    let* () = verify_place ~exclude_confidential ~expected_place place in
    let read = finished_files text in
    let rec pair acc files read =
      match files, read with
      | file :: files, tags :: read -> pair ((file, tags) :: acc) files read
      | _, [] ->
        Ok { files = List.rev acc; cut = String.length text > tags_max_bytes; ending }
      | [], _ :: _ -> unreadable "Ctags answered for more files than it was given"
    in
    pair [] files read)
;;

let tags ~run ~timeout_sec ~root ~path ~files =
  tags_with ~exclude_confidential:false ~expected_place:None ~run ~timeout_sec ~root ~path ~files
;;

type window =
  { file : string
  ; first : int
  ; last : int
  }

let windows_with ~exclude_confidential ~expected_place ~run ~timeout_sec ~root ~path = function
  | [] -> Ok []
  | asked ->
    if
      exclude_confidential
      && List.exists
           (fun ({ file; _ } : window) ->
              Workspace_confidential_path.path_has_confidential_component file)
           asked
    then Error (Keeper_sandbox_tree_read.Refused Confidential_path)
    else (
      let script = if exclude_confidential then windows_script_filtered else windows_script in
      let operands =
        List.concat_map
          (fun { file; first; last } -> [ here ^ file; string_of_int first; string_of_int last ])
          asked
      in
      let* place, _ending, text =
        completed ~run ~timeout_sec ~root (sh script (root :: path :: operands))
      in
      let* () = verify_place ~exclude_confidential ~expected_place place in
      match List.rev (String.split_on_char '\000' text) with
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

let windows ~run ~timeout_sec ~root ~path asked =
  windows_with ~exclude_confidential:false ~expected_place:None ~run ~timeout_sec ~root ~path asked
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

module For_testing = struct
  let search_with_max_bytes = search_with_max_bytes
end
