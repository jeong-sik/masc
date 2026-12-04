(* One level of a Keeper's tree, listed on the endpoint that holds it
   (#57136). The shape follows Keeper_sandbox_read_backend's confined open:
   the root, the directory and the bound are positional arguments of [sh],
   never spliced into the script, and the script says why it listed nothing
   with exit codes it chooses, never with stderr.

   Containment is decided after [cd -P] entered the directory: [pwd -P]
   names the directory the shell is in, and the globs that follow read that
   working directory. A symlink swapped into the path after the check
   changes neither. *)

type kind =
  | Directory
  | Other

type entry = { name : string; kind : kind }
type listing = { entries : entry list; truncated : bool }

type refusal =
  | Directory_missing
  | Not_a_directory
  | Enter_failed
  | Outside_root
  | Unresolved
  | Root_moved

let exit_of_refusal = function
  | Directory_missing -> 3
  | Not_a_directory -> 4
  | Enter_failed -> 5
  | Outside_root -> 6
  | Unresolved -> 7
  | Root_moved -> 8
;;

let refusals =
  [ Directory_missing; Not_a_directory; Enter_failed; Outside_root; Unresolved; Root_moved ]
;;

let refusal_of_exit code = List.find_opt (fun refusal -> exit_of_refusal refusal = code) refusals

let refusal_to_string = function
  | Directory_missing -> "no directory there"
  | Not_a_directory -> "the path is not a directory"
  | Enter_failed -> "the directory could not be entered"
  | Outside_root -> "the directory resolves outside the Keeper's tree"
  | Unresolved -> "the root or the directory could not be resolved"
  | Root_moved -> "the Keeper's root no longer resolves to the directory it was configured as"
;;

let exit_with refusal = "exit " ^ string_of_int (exit_of_refusal refusal)

(* [$1] the root as configured, [$2] the directory, [$3] the byte bound. A
   root of [/] admits every directory. The three globs cover every name but
   [.] and [..]; a glob that matches nothing stays literal and is skipped by
   the existence tests. A symlink is listed as [o] whatever it points at, so
   a listed directory is one the next listing can enter without leaving
   the tree by a link. *)
let script =
  String.concat
    "\n"
    [ {|r=$(cd -P -- "$1" && pwd -P) || |} ^ exit_with Unresolved
    ; {|[ "$r" = "$1" ] || |} ^ exit_with Root_moved
    ; {|[ -e "$2" ] || |} ^ exit_with Directory_missing
    ; {|[ -d "$2" ] || |} ^ exit_with Not_a_directory
    ; {|cd -P -- "$2" || |} ^ exit_with Enter_failed
    ; {|d=$(pwd -P) || |} ^ exit_with Unresolved
    ; {|case "$1" in /) ;; *) case "$d" in "$1"|"$1"/*) ;; *) |}
      ^ exit_with Outside_root
      ^ {|;; esac;; esac|}
    ; {|for e in * .[!.]* ..?*; do|}
    ; {|  if [ -L "$e" ]; then t=o; elif [ -d "$e" ]; then t=d; elif [ -e "$e" ]; then t=o; else continue; fi|}
    ; {|  printf '%s %s\0' "$t" "$e"|}
    ; {|done | head -c "$3"|}
    ]
;;

let argv ~root ~dir ~max_bytes =
  [ "sh"; "-c"; script; "sh"; root; dir; string_of_int (max 0 max_bytes) ]
;;

let parse_record record =
  let length = String.length record in
  if length >= 3 && Char.equal record.[1] ' '
  then (
    let name = String.sub record 2 (length - 2) in
    match record.[0] with
    | 'd' -> Ok { name; kind = Directory }
    | 'o' -> Ok { name; kind = Other }
    | _ -> Error (Printf.sprintf "the listing has a record of unknown kind: %S" record))
  else Error (Printf.sprintf "the listing has a malformed record: %S" record)
;;

let parse ~max_bytes output =
  let truncated = String.length output >= max_bytes in
  (* The piece after the last NUL is empty when the output ended on a record;
     otherwise the bound cut a record, which only a full output may do. *)
  let pieces = String.split_on_char '\000' output in
  let complete, tail =
    match List.rev pieces with
    | [] -> [], ""
    | last :: rest_reversed -> List.rev rest_reversed, last
  in
  if (not (String.equal tail "")) && not truncated
  then Error (Printf.sprintf "the listing ended inside a record: %S" tail)
  else (
    let rec collect acc = function
      | [] -> Ok { entries = List.rev acc; truncated }
      | record :: rest ->
        (match parse_record record with
         | Ok entry -> collect (entry :: acc) rest
         | Error _ as error -> error)
    in
    collect [] complete)
;;

type error =
  | Refused of refusal
  | Unreadable of string

let error_to_string = function
  | Refused refusal -> refusal_to_string refusal
  | Unreadable detail -> detail
;;

let list ~config ~(meta : Keeper_meta_contract.keeper_meta) ~host_path ~max_bytes ~timeout_sec () =
  match Keeper_sandbox_read_backend.confined_path_of_host ~config ~meta ~host_path with
  | Error detail -> Error (Unreadable detail)
  | Ok { Keeper_sandbox_read_backend.path; root } ->
    (match
       Keeper_sandbox_read_backend.run_command_with_capture
         ~ok_exit_codes:(0 :: List.map exit_of_refusal refusals)
         ~config
         ~meta
         ~command_argv:(argv ~root ~dir:path ~max_bytes)
         ~max_bytes:None
         ~timeout_sec
         ()
     with
     | Error detail -> Error (Unreadable detail)
     | Ok (Unix.WEXITED 0, output) ->
       parse ~max_bytes output |> Result.map_error (fun detail -> Unreadable detail)
     | Ok (Unix.WEXITED code, _) ->
       (match refusal_of_exit code with
        | Some refusal -> Error (Refused refusal)
        (* [ok_exit_codes] admits only 0 and the refusal exits. *)
        | None -> Error (Unreadable (Printf.sprintf "the listing exited %d" code)))
     | Ok ((Unix.WSIGNALED _ | Unix.WSTOPPED _), _) ->
       Error (Unreadable "the listing was stopped by a signal"))
;;
