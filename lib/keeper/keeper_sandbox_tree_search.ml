(* A Keeper's checkout listed, searched and asked read-only Git questions
   on the endpoint that holds it (#57136). The shape follows Keeper_sandbox_tree_read: the root, the
   directory and every operand are positional arguments of [sh], never
   spliced into a script, refusals are exit codes the script chooses, and
   output is NUL-framed.

   A pipeline's status is only its last command's, and the bound is the
   last command. So every stage that can fail writes its own status, tagged,
   to fd 3, which [$( )] collects, while the output reaches the bound and fd
   4. Git and the checks run with fds 3, 4 and 5 closed: nothing they start
   can write past the bound or hold the collection open.

   The checkout's Git is the Keeper's to configure, and Git's configuration
   can run commands and redirect what Git reads. Each command names the
   repository and the work tree itself ([GIT_DIR], [GIT_WORK_TREE], which
   win over [core.worktree] and stop the search for a repository above the
   checkout), reads no system or global configuration, and turns off what
   its commands could run or reshape: the fsmonitor hook, lazy
   fetch, textconv, submodule recursion, the pager, and grep's column and
   full-name output. The threat model is in the interface. *)

type refusal =
  | Directory_missing
  | Not_a_directory
  | Enter_failed
  | Outside_root
  | Unresolved
  | Root_moved
  | Git_missing
  | No_repository
  | Git_failed
  | Repository_unreadable
  | Check_failed
  | File_missing

let exit_of_refusal = function
  | Directory_missing -> 3
  | Not_a_directory -> 4
  | Enter_failed -> 5
  | Outside_root -> 6
  | Unresolved -> 7
  | Root_moved -> 8
  | Git_missing -> 9
  | No_repository -> 10
  | Git_failed -> 11
  | Repository_unreadable -> 12
  | Check_failed -> 13
  | File_missing -> 14
;;

let refusals =
  [ Directory_missing
  ; Not_a_directory
  ; Enter_failed
  ; Outside_root
  ; Unresolved
  ; Root_moved
  ; Git_missing
  ; No_repository
  ; Git_failed
  ; Repository_unreadable
  ; Check_failed
  ; File_missing
  ]
;;

let refusal_of_exit code = List.find_opt (fun refusal -> exit_of_refusal refusal = code) refusals

let refusal_to_string = function
  | Directory_missing -> "no directory there"
  | Not_a_directory -> "the path is not a directory"
  | Enter_failed -> "the directory could not be entered"
  | Outside_root -> "the directory resolves outside the Keeper's tree"
  | Unresolved -> "the root or the directory could not be resolved"
  | Root_moved -> "the Keeper's root no longer resolves to the directory it was configured as"
  | Git_missing -> "the sandbox has no git"
  | No_repository -> "no Git repository holds the directory inside the Keeper's tree"
  | Git_failed -> "git exited with an error"
  | Repository_unreadable -> "the checkout's .git is a link, or neither a directory nor a readable gitfile"
  | Check_failed -> "checking the files git named failed"
  | File_missing -> "no file there"
;;

let exit_with refusal = "exit " ^ string_of_int (exit_of_refusal refusal)

type regular_file = { path : string; size : int; physical : string list option }

(* [$1] the root as configured, [$2] the directory asked about. Leaves the
   shell in the checkout, [c] its physical path and [d] the directory's,
   and prints [c] and a NUL. Each prefix of a physical path is physical, so
   the walk up from [d] stays physical and stops at the root. *)
let checkout_prelude =
  String.concat
    "\n"
    [ "LC_ALL=C; export LC_ALL"
    ; {|r=$(cd -P -- "$1" && pwd -P) || |} ^ exit_with Unresolved
    ; {|[ "$r" = "$1" ] || |} ^ exit_with Root_moved
    ; {|[ -e "$2" ] || |} ^ exit_with Directory_missing
    ; {|[ -d "$2" ] || |} ^ exit_with Not_a_directory
    ; {|cd -P -- "$2" || |} ^ exit_with Enter_failed
    ; {|d=$(pwd -P) || |} ^ exit_with Unresolved
    ; {|case "$1" in /) ;; *) case "$d" in "$1"|"$1"/*) ;; *) |}
      ^ exit_with Outside_root
      ^ {|;; esac;; esac|}
    ; {|command -v git >/dev/null 2>&1 || |} ^ exit_with Git_missing
    ; {|c=$d|}
    ; {|while [ ! -e "$c/.git" ]; do|}
    ; {|  if [ "$c" = "$1" ] || [ "$c" = / ]; then |} ^ exit_with No_repository ^ {|; fi|}
    ; {|  c=${c%/*}; [ -n "$c" ] || c=/|}
    ; {|done|}
    ; {|if [ -L "$c/.git" ]; then |} ^ exit_with Repository_unreadable ^ {|; fi|}
    ; {|if [ -d "$c/.git" ]; then :; elif [ -f "$c/.git" ] && [ -r "$c/.git" ]; then :; else |}
      ^ exit_with Repository_unreadable
      ^ {|; fi|}
    ; {|cd -P -- "$c" || |} ^ exit_with Enter_failed
    ; {|GIT_DIR=$c/.git; GIT_WORK_TREE=$c|}
    ; {|GIT_CONFIG_NOSYSTEM=1; GIT_CONFIG_GLOBAL=/dev/null; GIT_OPTIONAL_LOCKS=0; GIT_TERMINAL_PROMPT=0|}
    (* GIT_NO_LAZY_FETCH keeps a promisor remote from being fetched; Git
       reads it from 2.44, and an older Git ignores it. *)
    ; {|GIT_NO_LAZY_FETCH=1|}
    ; {|export GIT_DIR GIT_WORK_TREE GIT_CONFIG_NOSYSTEM GIT_CONFIG_GLOBAL GIT_OPTIONAL_LOCKS GIT_TERMINAL_PROMPT GIT_NO_LAZY_FETCH|}
    ; {|unset GIT_CONFIG_COUNT GIT_CONFIG_PARAMETERS GIT_INDEX_FILE GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES GIT_COMMON_DIR GIT_NAMESPACE|}
    ; {|unset GIT_EXEC_PATH GIT_SSH GIT_SSH_COMMAND GIT_ASKPASS SSH_ASKPASS GIT_ATTR_SOURCE GIT_EXTERNAL_DIFF GIT_PAGER GIT_EDITOR|}
    ; {|unset GIT_LITERAL_PATHSPECS GIT_GLOB_PATHSPECS GIT_NOGLOB_PATHSPECS GIT_ICASE_PATHSPECS|}
    ; {|unset GIT_TRACE GIT_TRACE2 GIT_TRACE2_EVENT GIT_TRACE2_PERF GIT_TRACE_PACKET GIT_TRACE_PERFORMANCE GIT_TRACE_SETUP|}
    ; {|printf '%s\0' "$c"|}
    ]
;;

(* Collected statuses: [g] for git, [x] for the checks, [e] for the bytes
   git wrote to stderr. Each line is one tag and a number. *)
let read_statuses =
  {|g=; x=; e=; for l in $st; do case "$l" in g*) g=${l#g};; x*) x=${l#x};; e*) e=${l#e};; esac; done|}
;;

(* A git that the bound cut short dies of SIGPIPE (128 + 13). The caller
   sees the output at its bound and says so; here it is not a failure. *)
let git_ran = {|case "$g" in 0|141) ;; *) |} ^ exit_with Git_failed ^ {|;; esac|}

(* How many paths one check takes. The check keeps the regular ones by
   rebuilding ["$@"] a path at a time, which costs the square of its size:
   in a 12,653-file checkout, xargs's own batches (about 3,300 paths) took
   17.6 s and ran past the 15 s read timeout, while batches of 128 took
   1.2 s and of 256 1.7 s (12-04, in a guest). Search checks its matched
   paths in groups of the same size. *)
let check_group = 200

(* The paths in ["$@"], relative to the working directory: the regular ones
   (after following a link) kept, then one batch: [b], their count, the
   paths, their sizes, and what each resolves to. *)
let check_body =
  String.concat
    "\n"
    [ {|for p do shift; if [ -f "$p" ]; then set -- "$@" "$p"; fi; done|}
    ; {|[ "$#" -gt 0 ] || exit 0|}
    ; {|printf 'b\0%d\0' "$#"|}
    ; {|printf '%s\0' "$@"|}
    ; {|stat -L -c '%s' -- "$@" | tr '\n' '\0'|}
    ; {|realpath -z -e -- "$@" || |} ^ exit_with Check_failed
    ]
;;

(* [$3] the byte bound, [$4] {!check_body}. *)
let files_script =
  String.concat
    "\n"
    [ checkout_prelude
    ; "exec 4>&1"
    ; {|st=$( { { git --no-pager -c core.fsmonitor=false ls-files --cached --others --exclude-standard --full-name -z -- 3>&- 4>&-; echo "g$?" >&3; } | { xargs -0 -r -n |} ^ string_of_int check_group ^ {| sh -c "$4" sh 3>&- 4>&-; echo "x$?" >&3; } | head -c "$3" >&4; } 3>&1 )|}
    ; read_statuses
    ; git_ran
    ; {|[ "$x" = 0 ] || |} ^ exit_with Check_failed
    ]
;;

let files_argv ~root ~dir ~max_bytes =
  [ "sh"; "-c"; files_script; "sh"; root; dir; string_of_int (max 0 max_bytes); check_body ]
;;

(* [$3] the bound, [$4] the scope, [$5] 1 to ignore case, [$6] the pattern.
   The pathspec is the directory below the checkout, read literally. Git
   grep exits 1 when nothing matched; that is an answer. *)
let grep_script =
  String.concat
    "\n"
    [ checkout_prelude
    ; {|case "$d" in "$c") ps=;; *) case "$c" in /) ps=${d#/};; *) ps=${d#"$c"/};; esac;; esac|}
    ; {|b=$3; scope=$4; ic=$5; q=$6|}
    ; {|set -- --no-pager --literal-pathspecs -c core.fsmonitor=false -c grep.column=false -c grep.fullName=false grep -n -I -z -F --no-color --no-textconv --no-recurse-submodules|}
    ; {|if [ "$scope" = untracked ]; then set -- "$@" --untracked --exclude-standard; fi|}
    ; {|set -- "$@" -m |} ^ string_of_int Repo_git.grep_max_matches_per_file
    ; {|if [ "$ic" = 1 ]; then set -- "$@" -i; fi|}
    ; {|set -- "$@" -e "$q"|}
    ; {|if [ -n "$ps" ]; then set -- "$@" -- "$ps"; fi|}
    ; "exec 4>&1"
    ; {|st=$( { { { git "$@" 3>&- 4>&- 5>&-; echo "g$?" >&3; } 2>&1 1>&5 5>&- | { n=$(wc -c); echo "e${n##* }" >&3; }; } 5>&1 | head -c "$b" >&4; } 3>&1 )|}
    ; read_statuses
    (* No match exits 1 with nothing on stderr; 1 with a complaint is a
       failure, as Repo_git reads it. *)
    ; {|if [ "$g" = 1 ] && [ "$e" = 0 ]; then g=0; fi|}
    ; git_ran
    ]
;;

type scope =
  | Tracked
  | Untracked_not_ignored

let grep_argv ~root ~dir ~scope ~pattern ~ignore_case ~max_bytes =
  [ "sh"
  ; "-c"
  ; grep_script
  ; "sh"
  ; root
  ; dir
  ; string_of_int (max 0 max_bytes)
  ; (match scope with
     | Tracked -> "tracked"
     | Untracked_not_ignored -> "untracked")
  ; (if ignore_case then "1" else "0")
  ; pattern
  ]
;;

(* [$1] the root, [$2] the checkout (physical, under the root), then the
   paths. *)
let check_script =
  String.concat
    "\n"
    [ "LC_ALL=C; export LC_ALL"
    ; {|r=$(cd -P -- "$1" && pwd -P) || |} ^ exit_with Unresolved
    ; {|[ "$r" = "$1" ] || |} ^ exit_with Root_moved
    ; {|cd -P -- "$2" || |} ^ exit_with Enter_failed
    ; {|c=$(pwd -P) || |} ^ exit_with Unresolved
    ; {|case "$1" in /) ;; *) case "$c" in "$1"|"$1"/*) ;; *) |}
      ^ exit_with Outside_root
      ^ {|;; esac;; esac|}
    ; "shift 2"
    ; check_body
    ]
;;

let check_argv ~root ~checkout paths = [ "sh"; "-c"; check_script; "sh"; root; checkout ] @ paths

(* --- reading the output --- *)

open Result.Syntax

let split_place output =
  match String.index_opt output '\000' with
  | None -> Error "the endpoint did not name the checkout it reached"
  | Some index ->
    Ok (String.sub output 0 index, String.sub output (index + 1) (String.length output - index - 1))
;;

let place_under ~root place =
  match Keeper_sandbox_tree_read.components_under ~root place with
  | Some components -> Ok components
  | None -> Error (Printf.sprintf "the endpoint reached %S, outside %S" place root)
;;

(* The NUL-ended fields of [text]; the text must end with a NUL. *)
let fields text =
  match List.rev (String.split_on_char '\000' text) with
  | "" :: rest -> Ok (List.rev rest)
  | [] -> Ok []
  | _ :: _ -> Error "the output does not end with a NUL"
;;

let rec take count items =
  if count = 0
  then Ok ([], items)
  else (
    match items with
    | item :: rest ->
      let* taken, left = take (count - 1) rest in
      Ok (item :: taken, left)
    | [] -> Error "a batch is shorter than its count")
;;

let parse_batches ~root text =
  let* items = fields text in
  let rec batches acc = function
    | [] -> Ok (List.rev acc)
    | "b" :: count :: rest ->
      (match int_of_string_opt count with
       | Some count when count > 0 ->
         let* paths, rest = take count rest in
         let* sizes, rest = take count rest in
         let* resolved, rest = take count rest in
         let rec files acc paths sizes resolved =
           match paths, sizes, resolved with
           | [], [], [] -> Ok (List.rev acc)
           | path :: paths, size :: sizes, target :: resolved ->
             (match int_of_string_opt size with
              | Some size when size >= 0 ->
                let physical = Keeper_sandbox_tree_read.components_under ~root target in
                files ({ path; size; physical } :: acc) paths sizes resolved
              | Some _ | None -> Error (Printf.sprintf "a size is not a byte count: %S" size))
           | _ -> Error "a batch's lists differ in length"
         in
         let* found = files [] paths sizes resolved in
         batches (List.rev_append found acc) rest
       | Some _ | None -> Error (Printf.sprintf "a batch count is not a positive number: %S" count))
    | item :: _ -> Error (Printf.sprintf "expected a batch, read %S" item)
  in
  batches [] items
;;

type catalog = { checkout : string list; files : regular_file list }
type found = { checkout : string list; result : Repo_git.grep_result; files : regular_file list }

(* --- running it --- *)

type run = string list -> (int * string, refusal Keeper_sandbox_tree_read.error) result

let unreadable result = Result.map_error (fun detail -> Keeper_sandbox_tree_read.Unreadable detail) result

let refused code =
  match refusal_of_exit code with
  | Some refusal -> Error (Keeper_sandbox_tree_read.Refused refusal)
  | None -> Error (Keeper_sandbox_tree_read.Unreadable (Printf.sprintf "the command exited %d" code))
;;

(* What a bounded command answered. Once Git or the checks ran, output at
   the bound is the answer whatever the exit: the bound cut them short, and
   a cut list or a cut set of rows would read as a complete one. *)
let bounded_answer ~max_bytes ~what (code, output) =
  let ran =
    code = 0 || code = exit_of_refusal Git_failed || code = exit_of_refusal Check_failed
  in
  match split_place output with
  | Ok (_, body) when ran && String.length body >= max_bytes ->
    Error
      (Keeper_sandbox_tree_read.Unreadable
         (Printf.sprintf "%s reached its bound of %d bytes" what max_bytes))
  | Ok (place, body) when code = 0 -> Ok (place, body)
  | (Ok _ | Error _) when code <> 0 -> refused code
  | Ok _ | Error _ ->
    (* Exit 0 without the checkout's name. *)
    Error (Keeper_sandbox_tree_read.Unreadable "the endpoint did not name the checkout it reached")
;;

let files_with ~(run : run) ~root ~dir ~max_bytes =
  let* answer = run (files_argv ~root ~dir ~max_bytes) in
  let* place, batches = bounded_answer ~max_bytes ~what:"the file list" answer in
  (let* checkout = place_under ~root place in
   let* files = parse_batches ~root batches in
   Ok ({ checkout; files } : catalog))
  |> unreadable
;;

let rec groups items =
  match items with
  | [] -> []
  | _ :: _ ->
    let group = List.filteri (fun index _ -> index < check_group) items in
    group :: groups (List.filteri (fun index _ -> index >= check_group) items)
;;

let search_with ~(run : run) ~root ~dir ~pattern ~ignore_case ~max_matches ~max_bytes =
  if String.equal pattern ""
  then Error (Keeper_sandbox_tree_read.Unreadable "git grep needs a non-empty pattern")
  else (
    let scope_rows scope =
      let* answer = run (grep_argv ~root ~dir ~scope ~pattern ~ignore_case ~max_bytes) in
      let* place, rows = bounded_answer ~max_bytes ~what:"git grep's rows" answer in
      let* result = Repo_git.grep_result_of_z_output ~max_matches rows |> unreadable in
      Ok (place, result)
    in
    let* place, tracked = scope_rows Tracked in
    let* untracked_place, untracked = scope_rows Untracked_not_ignored in
    if not (String.equal place untracked_place)
    then
      Error
        (Keeper_sandbox_tree_read.Unreadable
           "the checkout moved between the tracked and the untracked search")
    else
      let* checkout = place_under ~root place |> unreadable in
      let result = Repo_git.join_grep_results ~max_matches tracked untracked in
      let paths =
        List.map (fun (row : Repo_git.grep_match) -> row.gm_path) result.gr_matches
        |> List.sort_uniq String.compare
      in
      let rec checked acc = function
        | [] -> Ok (List.concat (List.rev acc))
        | group :: rest ->
          let* answer = run (check_argv ~root ~checkout:place group) in
          let* files =
            match answer with
            | 0, output -> parse_batches ~root output |> unreadable
            | code, _ -> refused code
          in
          checked (files :: acc) rest
      in
      let* files = checked [] (groups paths) in
      Ok { checkout; result; files })
;;

let lane_run ~purpose ~config ~meta ~timeout_sec : run =
  fun argv ->
  match
    Keeper_sandbox_read_backend.run_command_bytes
      ~purpose
      ~ok_exit_codes:(0 :: List.map exit_of_refusal refusals)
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

let confined ~config ~meta ~host_path =
  Keeper_sandbox_read_backend.confined_path_of_host ~config ~meta ~host_path |> unreadable
;;

let files ~config ~(meta : Keeper_meta_contract.keeper_meta) ~host_path ~max_bytes ~timeout_sec () =
  let* { Keeper_sandbox_read_backend.path; root } = confined ~config ~meta ~host_path in
  files_with ~run:(lane_run ~purpose:Keeper_command ~config ~meta ~timeout_sec)
    ~root ~dir:path ~max_bytes
;;

let search
      ~config
      ~(meta : Keeper_meta_contract.keeper_meta)
      ~host_path
      ~pattern
      ~ignore_case
      ~max_matches
      ~max_bytes
      ~timeout_sec
      ()
  =
  let* { Keeper_sandbox_read_backend.path; root } = confined ~config ~meta ~host_path in
  search_with
    ~run:(lane_run ~purpose:Keeper_command ~config ~meta ~timeout_sec)
    ~root
    ~dir:path
    ~pattern
    ~ignore_case
    ~max_matches
    ~max_bytes
;;

(* --- One read-only Git question --- *)

type pathspec =
  | No_path
  | File of { name : string; must_exist : bool }

type git_answer = {
  git_root : string;
  git_checkout : string list;
  git_directory : string list;
  git_output : string;
}

type file_snapshot = {
  snapshot_opened : string list;
  snapshot_dev : int64;
  snapshot_ino : int64;
  snapshot_size : int;
  snapshot_mtime_ns : int64;
  snapshot_ctime_ns : int64;
  snapshot_content : string;
}

type base_blob =
  | Base_blob of string
  | Base_absent
  | Base_unreadable

type git_diff_snapshot_answer = {
  diff_git : git_answer;
  diff_snapshot : file_snapshot option;
  diff_base_blob : base_blob;
}

(* [$3] the bound, [$4] [none] or [file], [$5] a file's path below the
   directory, [$6] 1 when that file must exist; Git's own arguments follow.
   After the checkout the directory's physical path goes out too, so a
   caller sees where a link on the way led. A file's pathspec is its path
   below the checkout, read literally. *)
let git_script =
  String.concat
    "\n"
    [ checkout_prelude
    ; {|printf '%s\0' "$d"|}
    ; {|b=$3; mode=$4; f=$5; must=$6; shift 6|}
    ; {|if [ "$mode" = file ]; then|}
    ; {|  if [ "$must" = 1 ] && [ ! -e "$d/$f" ] && [ ! -L "$d/$f" ]; then |}
      ^ exit_with File_missing
      ^ {|; fi|}
    ; {|  case "$d" in "$c") ps=$f;; *) case "$c" in /) ps=${d#/}/$f;; *) ps=${d#"$c"/}/$f;; esac;; esac|}
    ; {|  set -- "$@" -- "$ps"|}
    ; {|fi|}
    ; "exec 4>&1"
    ; {|st=$( { { { git --no-pager --literal-pathspecs -c core.fsmonitor=false "$@" 3>&- 4>&- 5>&-; echo "g$?" >&3; } 2>&1 1>&5 5>&- | { n=$(wc -c); echo "e${n##* }" >&3; }; } 5>&1 | head -c "$b" >&4; } 3>&1 )|}
    ; read_statuses
    ; git_ran
    ]
;;

let git_argv ~root ~dir ~pathspec ~max_bytes args =
  let mode, name, must =
    match pathspec with
    | No_path -> "none", "", "0"
    | File { name; must_exist } -> "file", name, if must_exist then "1" else "0"
  in
  [ "sh"; "-c"; git_script; "sh"; root; dir; string_of_int (max 0 max_bytes); mode; name; must ]
  @ args
;;

(* As [bounded_answer], with the directory's path between the checkout's
   and Git's output, so the bound is measured on Git's output alone. *)
let git_with ~(run : run) ~root ~dir ~pathspec ~max_bytes args =
  let* code, output = run (git_argv ~root ~dir ~pathspec ~max_bytes args) in
  let ran = code = 0 || code = exit_of_refusal Git_failed in
  let named =
    let* place, rest = split_place output in
    let* directory, body = split_place rest in
    Ok (place, directory, body)
  in
  match named with
  | Ok (_, _, body) when ran && String.length body >= max_bytes ->
    Error
      (Keeper_sandbox_tree_read.Unreadable
         (Printf.sprintf "git's output reached its bound of %d bytes" max_bytes))
  | (Ok _ | Error _) when code <> 0 -> refused code
  | Error detail -> Error (Keeper_sandbox_tree_read.Unreadable detail)
  | Ok (place, directory, body) ->
    (let* git_checkout = place_under ~root place in
     let* git_directory = place_under ~root directory in
     Ok { git_root = root; git_checkout; git_directory; git_output = body })
    |> unreadable
;;

let git
      ?(purpose = Keeper_sandbox_remote.Keeper_command)
      ~config
      ~(meta : Keeper_meta_contract.keeper_meta)
      ~host_path
      ~pathspec
      ~max_bytes
      ~timeout_sec
      args
  =
  let* { Keeper_sandbox_read_backend.path; root } = confined ~config ~meta ~host_path in
  git_with ~run:(lane_run ~purpose ~config ~meta ~timeout_sec) ~root ~dir:path ~pathspec ~max_bytes args
;;

(* Single-invocation working-tree [git diff] paired with an atomic pre/post
   file snapshot [(realpath, dev, ino, size, mtime_ns, ctime_ns, content)] and
   immutable [<base_ref>:<path>] blob read. *)
let git_diff_snapshot_py =
  {|import os, stat, subprocess, sys
root, target, diff_max, file_max, ps, base_ref, git_failed_exit = (
    sys.argv[1], sys.argv[2], int(sys.argv[3]), int(sys.argv[4]),
    sys.argv[5], sys.argv[6], int(sys.argv[7])
)
git_args = sys.argv[8:]
root_prefix = "/" if root == "/" else root + "/"

def read_snap():
    try:
        linfo = os.lstat(target)
        if not stat.S_ISREG(linfo.st_mode):
            return None
        flags = (
            os.O_RDONLY
            | getattr(os, "O_CLOEXEC", 0)
            | getattr(os, "O_NONBLOCK", 0)
            | getattr(os, "O_NOFOLLOW", 0)
        )
        fd = os.open(target, flags)
        try:
            finfo = os.fstat(fd)
            if (
                not stat.S_ISREG(finfo.st_mode)
                or finfo.st_dev != linfo.st_dev
                or finfo.st_ino != linfo.st_ino
                or finfo.st_size > file_max
            ):
                return None
            real = os.path.realpath(target)
            if real != root and not real.startswith(root_prefix):
                return None
            if os.path.isdir("/proc/self/fd"):
                fd_real = os.path.realpath(f"/proc/self/fd/{fd}")
                if fd_real != real:
                    return None
            chunks = []
            total = 0
            while True:
                chunk = os.read(fd, 65536)
                if not chunk:
                    break
                total += len(chunk)
                if total > file_max:
                    return None
                chunks.append(chunk)
            content = b"".join(chunks)
            if len(content) != finfo.st_size:
                return None
            after_read = os.fstat(fd)
            if (
                after_read.st_dev != finfo.st_dev
                or after_read.st_ino != finfo.st_ino
                or after_read.st_size != finfo.st_size
                or after_read.st_mtime_ns != finfo.st_mtime_ns
                or after_read.st_ctime_ns != finfo.st_ctime_ns
            ):
                return None
            return (
                real,
                finfo.st_dev,
                finfo.st_ino,
                finfo.st_size,
                finfo.st_mtime_ns,
                finfo.st_ctime_ns,
                content,
            )
        finally:
            os.close(fd)
    except OSError:
        return None

def read_base_blob():
    obj = f"{base_ref}:{ps}"
    base_cmd = ["git", "--no-pager", "--literal-pathspecs", "-c", "core.fsmonitor=false"]
    r_type = subprocess.run(base_cmd + ["cat-file", "-t", obj], stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
    if r_type.returncode != 0:
        return b"0\x00"
    if r_type.stdout.strip() != b"blob":
        return b"1\x00"
    r_size = subprocess.run(base_cmd + ["cat-file", "-s", obj], stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
    if r_size.returncode != 0:
        return b"1\x00"
    try:
        sz = int(r_size.stdout.strip())
    except ValueError:
        return b"1\x00"
    if sz < 0 or sz > file_max:
        return b"1\x00"
    r_blob = subprocess.run(base_cmd + ["cat-file", "blob", obj], stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
    if r_blob.returncode != 0 or len(r_blob.stdout) > file_max:
        return b"1\x00"
    blob = r_blob.stdout
    return b"2\x00" + str(len(blob)).encode("ascii") + b"\x00" + blob

before = read_snap()
cmd = ["git", "--no-pager", "--literal-pathspecs", "-c", "core.fsmonitor=false"] + git_args + ["--", ps]
proc = subprocess.Popen(cmd, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
diff_chunks = []
diff_len = 0
overflow = False
try:
    while True:
        need = diff_max - diff_len
        if need <= 0:
            overflow = True
            proc.stdout.close()
            break
        chunk = proc.stdout.read(min(65536, need))
        if not chunk:
            break
        diff_chunks.append(chunk)
        diff_len += len(chunk)
finally:
    if proc.stdout and not proc.stdout.closed:
        proc.stdout.close()
    rc = proc.wait()
if not overflow and rc != 0:
    sys.exit(git_failed_exit)
diff_out = b"".join(diff_chunks)
after = read_snap() if (before is not None and not overflow) else None
out = sys.stdout.buffer
out.write(b"s\x00" + str(len(diff_out)).encode("ascii") + b"\x00" + diff_out)
if before is not None and after is not None and before == after:
    real, dev, ino, size, mtime_ns, ctime_ns, content = before
    base_encoded = read_base_blob()
    out.write(
        b"1\x00"
        + os.fsencode(real) + b"\x00"
        + f"{dev}\x00{ino}\x00{size}\x00{mtime_ns}\x00{ctime_ns}\x00".encode("ascii")
        + str(len(content)).encode("ascii") + b"\x00"
        + content
        + base_encoded
    )
else:
    out.write(b"0\x00")
out.flush()
|}
;;

let git_diff_snapshot_script =
  let git_failed_code = exit_of_refusal Git_failed in
  String.concat
    "\n"
    [ checkout_prelude
    ; {|printf '%s\0' "$d"|}
    ; {|root_arg=$1; b=$3; fb=$4; f=$5; must=$6; base_ref=$7; py_body=$8; shift 8|}
    ; {|if [ "$must" = 1 ] && [ ! -e "$d/$f" ] && [ ! -L "$d/$f" ]; then |}
      ^ exit_with File_missing
      ^ {|; fi|}
    ; {|case "$d" in "$c") ps=$f;; *) case "$c" in /) ps=${d#/}/$f;; *) ps=${d#"$c"/}/$f;; esac;; esac|}
    ; {|if command -v python3 >/dev/null 2>&1; then|}
    ; Printf.sprintf
        {|  python3 -I -S -c "$py_body" "$root_arg" "$d/$f" "$b" "$fb" "$ps" "$base_ref" %d "$@"|}
        git_failed_code
    ; {|  py_rc=$?|}
    ; Printf.sprintf {|  case "$py_rc" in 0|%d) exit "$py_rc" ;; esac|} git_failed_code
    ; {|fi|}
    ; {|printf 'p\0'|}
    ; {|set -- "$@" -- "$ps"|}
    ; "exec 4>&1"
    ; {|st=$( { { { git --no-pager --literal-pathspecs -c core.fsmonitor=false "$@" 3>&- 4>&- 5>&-; echo "g$?" >&3; } 2>&1 1>&5 5>&- | { n=$(wc -c); echo "e${n##* }" >&3; }; } 5>&1 | head -c "$b" >&4; } 3>&1 )|}
    ; read_statuses
    ; git_ran
    ]
;;

let git_diff_with_snapshot_argv ~root ~dir ~file_name ~must_exist ~base_ref ~max_bytes ~file_max_bytes args =
  [ "sh"
  ; "-c"
  ; git_diff_snapshot_script
  ; "sh"
  ; root
  ; dir
  ; string_of_int (max 0 max_bytes)
  ; string_of_int (max 0 file_max_bytes)
  ; file_name
  ; (if must_exist then "1" else "0")
  ; base_ref
  ; git_diff_snapshot_py
  ]
  @ args
;;

let take_length_prefixed ~what text =
  let* raw_len, rest = split_place text in
  match int_of_string_opt raw_len with
  | Some len when len >= 0 && len <= String.length rest ->
    Ok (String.sub rest 0 len, String.sub rest len (String.length rest - len))
  | Some _ | None -> Error (Printf.sprintf "%s length is invalid: %S" what raw_len)
;;

let parse_base_blob text =
  let* tag, rest = split_place text in
  match tag with
  | "0" -> Ok Base_absent
  | "1" -> Ok Base_unreadable
  | "2" ->
    let* blob, _ = take_length_prefixed ~what:"base blob" rest in
    Ok (Base_blob blob)
  | other -> Error (Printf.sprintf "unknown base blob tag: %S" other)
;;

let parse_snapshot_and_base ~root text =
  let* flag, rest = split_place text in
  match flag with
  | "0" -> Ok (None, Base_unreadable)
  | "1" ->
    let* real, rest = split_place rest in
    let* raw_dev, rest = split_place rest in
    let* raw_ino, rest = split_place rest in
    let* raw_size, rest = split_place rest in
    let* raw_mtime, rest = split_place rest in
    let* raw_ctime, rest = split_place rest in
    let* content, rest = take_length_prefixed ~what:"snapshot content" rest in
    let* base_blob = parse_base_blob rest in
    let* snapshot_opened = place_under ~root real in
    (match
       ( Int64.of_string_opt raw_dev
       , Int64.of_string_opt raw_ino
       , int_of_string_opt raw_size
       , Int64.of_string_opt raw_mtime
       , Int64.of_string_opt raw_ctime )
     with
     | Some snapshot_dev, Some snapshot_ino, Some snapshot_size, Some snapshot_mtime_ns, Some snapshot_ctime_ns
       when snapshot_size = String.length content ->
       Ok
         ( Some
             { snapshot_opened
             ; snapshot_dev
             ; snapshot_ino
             ; snapshot_size
             ; snapshot_mtime_ns
             ; snapshot_ctime_ns
             ; snapshot_content = content
             }
         , base_blob )
     | (Some _ | None), (Some _ | None), (Some _ | None), (Some _ | None), (Some _ | None) ->
       Error "invalid snapshot metadata")
  | other -> Error (Printf.sprintf "unknown snapshot flag: %S" other)
;;

let git_diff_with_snapshot_with
      ~(run : run)
      ~root
      ~dir
      ~file_name
      ~must_exist
      ~base_ref
      ~max_bytes
      ~file_max_bytes
      args
  =
  let* code, output =
    run
      (git_diff_with_snapshot_argv
         ~root
         ~dir
         ~file_name
         ~must_exist
         ~base_ref
         ~max_bytes
         ~file_max_bytes
         args)
  in
  let ran = code = 0 || code = exit_of_refusal Git_failed in
  let parsed =
    let* place, rest = split_place output in
    let* directory, rest = split_place rest in
    let* mode, rest = split_place rest in
    match mode with
    | "s" ->
      let* diff_out, tail = take_length_prefixed ~what:"diff output" rest in
      Ok (place, directory, diff_out, Some tail)
    | "p" -> Ok (place, directory, rest, None)
    | other -> Error (Printf.sprintf "unknown diff snapshot mode: %S" other)
  in
  match parsed with
  | Ok (_, _, diff_out, _) when ran && String.length diff_out >= max_bytes ->
    Error
      (Keeper_sandbox_tree_read.Unreadable
         (Printf.sprintf "git's output reached its bound of %d bytes" max_bytes))
  | (Ok _ | Error _) when code <> 0 -> refused code
  | Error detail -> Error (Keeper_sandbox_tree_read.Unreadable detail)
  | Ok (place, directory, diff_out, tail_opt) ->
    (let* git_checkout = place_under ~root place in
     let* git_directory = place_under ~root directory in
     let* diff_snapshot, diff_base_blob =
       match tail_opt with
       | None -> Ok (None, Base_unreadable)
       | Some tail -> parse_snapshot_and_base ~root tail
     in
     Ok
       { diff_git = { git_root = root; git_checkout; git_directory; git_output = diff_out }
       ; diff_snapshot
       ; diff_base_blob
       })
    |> unreadable
;;

let git_diff_with_snapshot
      ?(purpose = Keeper_sandbox_remote.Keeper_command)
      ~config
      ~(meta : Keeper_meta_contract.keeper_meta)
      ~host_path
      ~file_name
      ~must_exist
      ~base_ref
      ~max_bytes
      ~file_max_bytes
      ~timeout_sec
      args
  =
  let* { Keeper_sandbox_read_backend.path; root } = confined ~config ~meta ~host_path in
  git_diff_with_snapshot_with
    ~run:(lane_run ~purpose ~config ~meta ~timeout_sec)
    ~root
    ~dir:path
    ~file_name
    ~must_exist
    ~base_ref
    ~max_bytes
    ~file_max_bytes
    args
;;

(* --- When each checkout was last worked in --- *)

(* [$1] the root, then the checkouts, as paths below it. A worktree's [.git]
   is a file that names its Git directory, from the worktree when it is not
   absolute. Prints one line per checkout, [index] or [none], then the second
   each index was written, in the same order.
   The loop starts no process and replaces ["$@"] with the indexes, for one
   [stat] of them all: with one for each of 141 checkouts the answer took 5 s
   on a busy host, and 0.5 s this way (2027-01-01). *)
let worked_script =
  String.concat
    "\n"
    [ "LC_ALL=C; export LC_ALL"
    ; {|r=$(cd -P -- "$1" && pwd -P) || |} ^ exit_with Unresolved
    ; {|[ "$r" = "$1" ] || |} ^ exit_with Root_moved
    ; {|cd -P -- "$1" || |} ^ exit_with Enter_failed
    ; "shift"
    ; "for p do"
    ; "  shift"
    ; {|  g=$p/.git; l=|}
    ; {|  if [ -f "$g" ]; then { IFS= read -r l < "$g"; } 2>/dev/null; fi|}
    ; {|  case "$l" in "gitdir: /"*) g=${l#"gitdir: "};; "gitdir: "?*) g=$p/${l#"gitdir: "};; esac|}
    ; {|  if [ -f "$g/index" ]; then echo index; set -- "$@" "$g/index"; else echo none; fi|}
    ; "done"
    ; {|[ $# -eq 0 ] || stat -c %Y -- "$@" || |} ^ exit_with Check_failed
    ]
;;

(* [./] keeps the root itself, whose path is empty, and a name that starts
   with a dash. *)
let worked_argv ~root checkouts =
  [ "sh"; "-c"; worked_script; "sh"; root ] @ List.map (fun path -> "./" ^ path) checkouts
;;

let worked_of_lines checkouts output =
  let rec with_index held checkouts lines =
    match checkouts, lines with
    | [], times -> Ok (List.rev held, times)
    | checkout :: checkouts, "index" :: lines -> with_index (checkout :: held) checkouts lines
    | _ :: checkouts, "none" :: lines -> with_index held checkouts lines
    | _ :: _, line :: _ ->
      Error (Printf.sprintf "expected whether a checkout has an index, read %S" line)
    | _ :: _, [] -> Error "the answer ends before the last checkout"
  in
  let rec dated worked held times =
    match held, times with
    | [], [ "" ] -> Ok worked
    | checkout :: held, line :: times ->
      (match int_of_string_opt line with
       | Some seconds when seconds >= 0 ->
         dated (Set_util.StringMap.add checkout seconds worked) held times
       | Some _ | None -> Error (Printf.sprintf "a time is not a count of seconds: %S" line))
    | [], ([] | _ :: _) | _ :: _, [] -> Error "the times do not match the checkouts with an index"
  in
  let* held, times = with_index [] checkouts (String.split_on_char '\n' output) in
  dated Set_util.StringMap.empty held times
;;

(* A checkout removed between the loop and the [stat] fails the [stat] of its
   whole group. Asked again, the loop finds that checkout without an index. *)
let last_worked_with ~(run : run) ~root checkouts =
  let read group =
    let* answer = run (worked_argv ~root group) in
    match answer with
    | 0, output -> worked_of_lines group output |> unreadable
    | code, _ -> refused code
  in
  let rec ask worked = function
    | [] -> Ok worked
    | group :: rest ->
      let* found =
        match read group with
        | Error (Keeper_sandbox_tree_read.Refused Check_failed) -> read group
        | ( Ok _
          | Error
              ( Keeper_sandbox_tree_read.Refused
                  ( Directory_missing | Not_a_directory | Enter_failed | Outside_root | Unresolved
                  | Root_moved | Git_missing | No_repository | Git_failed | Repository_unreadable
                  | File_missing )
              | Keeper_sandbox_tree_read.Not_running _ | Keeper_sandbox_tree_read.Unreadable _ ) )
          as answer -> answer
      in
      ask (Set_util.StringMap.union (fun _ first _ -> Some first) worked found) rest
  in
  ask Set_util.StringMap.empty (groups checkouts)
;;

let last_worked ~config ~(meta : Keeper_meta_contract.keeper_meta) ~host_root ~timeout_sec checkouts =
  let* { Keeper_sandbox_read_backend.path = _; root } = confined ~config ~meta ~host_path:host_root in
  last_worked_with ~run:(lane_run ~purpose:Keeper_command ~config ~meta ~timeout_sec) ~root checkouts
;;

module For_testing = struct
  let files_with = files_with
  let search_with = search_with
  let git_with = git_with
  let git_diff_with_snapshot_with = git_diff_with_snapshot_with
  let last_worked_with = last_worked_with
end
