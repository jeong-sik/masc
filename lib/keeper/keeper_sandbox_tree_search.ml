(* A Keeper's checkout listed and searched on the endpoint that holds it
   (#57136). The shape follows Keeper_sandbox_tree_read: the root, the
   directory and every operand are positional arguments of [sh], never
   spliced into a script, refusals are exit codes the script chooses, and
   output is NUL-framed.

   Git's own exit status crosses a pipe through fd 3 into [s], while its
   output goes on to the bound through fd 4; a pipeline's status is only its
   last command's, and the bound would otherwise hide Git failing. *)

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
    ; {|cd -P -- "$c" || |} ^ exit_with Enter_failed
    ; {|printf '%s\0' "$c"|}
    ]
;;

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
    ; {|realpath -z -e -- "$@"|}
    ]
;;

(* [$3] the byte bound, [$4] {!check_body}. *)
let files_script =
  String.concat
    "\n"
    [ checkout_prelude
    ; "exec 4>&1"
    ; {|s=$( { { git --no-optional-locks ls-files --cached --others --exclude-standard --full-name -z --; echo "$?" >&3; } | xargs -0 -r sh -c "$4" sh | head -c "$3" >&4; } 3>&1 )|}
    ; {|[ "$s" = 0 ] || |} ^ exit_with Git_failed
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
    ; {|set -- --no-optional-locks --literal-pathspecs grep -n -I -z -F --no-color|}
    ; {|if [ "$scope" = untracked ]; then set -- "$@" --untracked --exclude-standard; fi|}
    ; {|set -- "$@" -m |} ^ string_of_int Repo_git.grep_max_matches_per_file
    ; {|if [ "$ic" = 1 ]; then set -- "$@" -i; fi|}
    ; {|set -- "$@" -e "$q"|}
    ; {|if [ -n "$ps" ]; then set -- "$@" -- "$ps"; fi|}
    ; "exec 4>&1"
    ; {|s=$( { { git "$@"; echo "$?" >&3; } | head -c "$b" >&4; } 3>&1 )|}
    ; {|case "$s" in 0|1) ;; *) |} ^ exit_with Git_failed ^ {|;; esac|}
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

let ( let* ) = Result.bind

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

let parse_catalog ~root ~max_bytes output =
  let* place, batches = split_place output in
  let* checkout = place_under ~root place in
  if String.length batches >= max_bytes
  then Error (Printf.sprintf "the file list reached its bound of %d bytes" max_bytes)
  else
    let* files = parse_batches ~root batches in
    Ok { checkout; files }
;;

(* --- running it --- *)

let run ~config ~meta ~timeout_sec argv =
  match
    Keeper_sandbox_read_backend.run_command_with_capture
      ~ok_exit_codes:(0 :: List.map exit_of_refusal refusals)
      ~config
      ~meta
      ~command_argv:argv
      ~max_bytes:None
      ~timeout_sec
      ()
  with
  | Error detail -> Error (Keeper_sandbox_tree_read.Unreadable detail)
  | Ok (Unix.WEXITED 0, output) -> Ok output
  | Ok (Unix.WEXITED code, _) ->
    (match refusal_of_exit code with
     | Some refusal -> Error (Keeper_sandbox_tree_read.Refused refusal)
     (* [ok_exit_codes] admits only 0 and the refusal exits. *)
     | None -> Error (Keeper_sandbox_tree_read.Unreadable (Printf.sprintf "the command exited %d" code)))
  | Ok ((Unix.WSIGNALED _ | Unix.WSTOPPED _), _) ->
    Error (Keeper_sandbox_tree_read.Unreadable "the command was stopped by a signal")
;;

let unreadable result = Result.map_error (fun detail -> Keeper_sandbox_tree_read.Unreadable detail) result

let confined ~config ~meta ~host_path =
  Keeper_sandbox_read_backend.confined_path_of_host ~config ~meta ~host_path
  |> unreadable
;;

let files ~config ~(meta : Keeper_meta_contract.keeper_meta) ~host_path ~max_bytes ~timeout_sec () =
  let* { Keeper_sandbox_read_backend.path; root } = confined ~config ~meta ~host_path in
  let* output = run ~config ~meta ~timeout_sec (files_argv ~root ~dir:path ~max_bytes) in
  parse_catalog ~root ~max_bytes output |> unreadable
;;

type found = { checkout : string list; result : Repo_git.grep_result; files : regular_file list }

let check_group = 200

let rec groups items =
  match items with
  | [] -> []
  | _ :: _ ->
    let group = List.filteri (fun index _ -> index < check_group) items in
    group :: groups (List.filteri (fun index _ -> index >= check_group) items)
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
  let scope_rows scope =
    let* output =
      run ~config ~meta ~timeout_sec
        (grep_argv ~root ~dir:path ~scope ~pattern ~ignore_case ~max_bytes)
    in
    (let* place, rows = split_place output in
     if String.length rows >= max_bytes
     then Error (Printf.sprintf "git grep's rows reached their bound of %d bytes" max_bytes)
     else
       let* result = Repo_git.grep_result_of_z_output ~max_matches rows in
       Ok (place, result))
    |> unreadable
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
      List.map (fun (found : Repo_git.grep_match) -> found.gm_path) result.gr_matches
      |> List.sort_uniq String.compare
    in
    let rec checked acc = function
      | [] -> Ok (List.concat (List.rev acc))
      | group :: rest ->
        let* output = run ~config ~meta ~timeout_sec (check_argv ~root ~checkout:place group) in
        let* files = parse_batches ~root output |> unreadable in
        checked (files :: acc) rest
    in
    let* files = checked [] (groups paths) in
    Ok { checkout; result; files }
;;
