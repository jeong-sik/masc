(* A Keeper's tree read on the endpoint that holds it (#57136). The shape
   follows Keeper_sandbox_read_backend's confined open: the root, the path
   and the bound are positional arguments of [sh], never spliced into the
   script, and the script says why it read nothing with exit codes it
   chooses, never with stderr.

   Both reads print the physical place they reached before anything else:
   the directory [pwd -P] names after [cd -P], or the file the open's
   descriptor resolves to. A caller checks that place, not the spelling a
   request sent, because only the endpoint can resolve the symlinks on the
   way. *)

type 'refusal error =
  | Refused of 'refusal
  | Not_running of string
  | Unreadable of string

let error_of_command_failure = function
  | Keeper_sandbox_read_backend.Guest_not_running detail -> Not_running detail
  | Keeper_sandbox_read_backend.Command_failed detail -> Unreadable detail
;;

let components_under ~root path =
  let parts value = String.split_on_char '/' value |> List.filter (fun part -> part <> "") in
  if String.equal root "/"
  then if String.length path > 0 && Char.equal path.[0] '/' then Some (parts path) else None
  else if String.equal path root
  then Some []
  else if String.starts_with ~prefix:(root ^ "/") path
  then
    Some (parts (String.sub path (String.length root) (String.length path - String.length root)))
  else None
;;

(* The first NUL-ended field of a script's output, and what follows it. *)
let split_place output =
  match String.index_opt output '\000' with
  | None -> Error "the read did not name the place it reached"
  | Some index ->
    Ok
      ( String.sub output 0 index
      , String.sub output (index + 1) (String.length output - index - 1) )
;;

let place_under ~root place =
  match components_under ~root place with
  | Some components -> Ok components
  | None -> Error (Printf.sprintf "the read reached %S, outside %S" place root)
;;

(* --- One directory level --- *)

type kind =
  | Directory
  | Other

type entry = { name : string; kind : kind }
type listing = { entered : string list; entries : entry list; truncated : bool }

type list_refusal =
  | Directory_missing
  | Not_a_directory
  | Enter_failed
  | Outside_root
  | Unresolved
  | Root_moved

let exit_of_list_refusal = function
  | Directory_missing -> 3
  | Not_a_directory -> 4
  | Enter_failed -> 5
  | Outside_root -> 6
  | Unresolved -> 7
  | Root_moved -> 8
;;

let list_refusals =
  [ Directory_missing; Not_a_directory; Enter_failed; Outside_root; Unresolved; Root_moved ]
;;

let list_refusal_of_exit code =
  List.find_opt (fun refusal -> exit_of_list_refusal refusal = code) list_refusals
;;

let list_refusal_to_string = function
  | Directory_missing -> "no directory there"
  | Not_a_directory -> "the path is not a directory"
  | Enter_failed -> "the directory could not be entered or read"
  | Outside_root -> "the directory resolves outside the Keeper's tree"
  | Unresolved -> "the root or the directory could not be resolved"
  | Root_moved -> "the Keeper's root no longer resolves to the directory it was configured as"
;;

let exit_with refusal = "exit " ^ string_of_int (exit_of_list_refusal refusal)

(* [$1] the root as configured, [$2] the directory, [$3] the byte bound. A
   root of [/] admits every directory. The globs cover every name but [.]
   and [..]; one that matches nothing stays literal and fails the existence
   tests. Directories go out first and each glob sorts by bytes
   ([LC_ALL=C]), so the bound cuts files before directories, as the host
   tree's node budget does. A symlink is [o] whatever it points at: a
   listed directory is one the next listing enters without a link. *)
let list_script =
  String.concat
    "\n"
    [ "LC_ALL=C; export LC_ALL"
    ; {|r=$(cd -P -- "$1" && pwd -P) || |} ^ exit_with Unresolved
    ; {|[ "$r" = "$1" ] || |} ^ exit_with Root_moved
    ; {|[ -e "$2" ] || |} ^ exit_with Directory_missing
    ; {|[ -d "$2" ] || |} ^ exit_with Not_a_directory
    ; {|cd -P -- "$2" || |} ^ exit_with Enter_failed
    ; {|[ -r . ] || |} ^ exit_with Enter_failed
    ; {|d=$(pwd -P) || |} ^ exit_with Unresolved
    ; {|case "$1" in /) ;; *) case "$d" in "$1"|"$1"/*) ;; *) |}
      ^ exit_with Outside_root
      ^ {|;; esac;; esac|}
    ; {|printf '%s\0' "$d"|}
    ; {|{|}
    ; {|  for e in ..?* .[!.]* *; do if [ ! -L "$e" ] && [ -d "$e" ]; then printf 'd %s\0' "$e"; fi; done|}
    ; {|  for e in ..?* .[!.]* *; do if [ -L "$e" ] || { [ -e "$e" ] && [ ! -d "$e" ]; }; then printf 'o %s\0' "$e"; fi; done|}
    ; {|} | head -c "$3"|}
    ]
;;

let list_argv ~root ~dir ~max_bytes =
  [ "sh"; "-c"; list_script; "sh"; root; dir; string_of_int (max 0 max_bytes) ]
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

let parse_listing ~root ~max_bytes output =
  let open Result.Syntax in
  let* place, records = split_place output in
  let* entered = place_under ~root place in
  let truncated = String.length records >= max_bytes in
  (* The piece after the last NUL is empty when the records ended on one;
     otherwise the bound cut a record, which only full records may show. *)
  let complete, tail =
    match List.rev (String.split_on_char '\000' records) with
    | [] -> [], ""
    | last :: rest_reversed -> List.rev rest_reversed, last
  in
  if (not (String.equal tail "")) && not truncated
  then Error (Printf.sprintf "the listing ended inside a record: %S" tail)
  else (
    let rec collect acc = function
      | [] -> Ok { entered; entries = List.rev acc; truncated }
      | record :: rest ->
        (match parse_record record with
         | Ok entry -> collect (entry :: acc) rest
         | Error _ as error -> error)
    in
    collect [] complete)
;;

let list ~config ~(meta : Keeper_meta_contract.keeper_meta) ~host_path ~max_bytes ~timeout_sec () =
  match Keeper_sandbox_read_backend.confined_path_of_host ~config ~meta ~host_path with
  | Error detail -> Error (Unreadable detail)
  | Ok { Keeper_sandbox_read_backend.path; root } ->
    (match
       Keeper_sandbox_read_backend.run_command_bytes
         ~ok_exit_codes:(0 :: List.map exit_of_list_refusal list_refusals)
         ~config
         ~meta
         ~command_argv:(list_argv ~root ~dir:path ~max_bytes)
         ~timeout_sec
         ()
     with
     | Error failure -> Error (error_of_command_failure failure)
     | Ok (Unix.WEXITED 0, output) ->
       parse_listing ~root ~max_bytes output |> Result.map_error (fun detail -> Unreadable detail)
     | Ok (Unix.WEXITED code, _) ->
       (match list_refusal_of_exit code with
        | Some refusal -> Error (Refused refusal)
        (* [ok_exit_codes] admits only 0 and the refusal exits. *)
        | None -> Error (Unreadable (Printf.sprintf "the listing exited %d" code)))
     | Ok ((Unix.WSIGNALED _ | Unix.WSTOPPED _), _) ->
       Error (Unreadable "the listing was stopped by a signal"))
;;

(* --- A file's prefix --- *)

type opened_file = { opened : string list; content : string }

(* The prelude proved [$o], the opened descriptor's path, lies under the
   root; the reader names it and then reads that same descriptor. *)
let read_prefix_argv ~root ~path ~max_bytes =
  [ "sh"
  ; "-c"
  ; Keeper_sandbox_read_backend.confined_open_prelude ^ {|printf '%s\0' "$o"; head -c "$3"|}
  ; "sh"
  ; root
  ; path
  ; string_of_int (max 0 max_bytes)
  ]
;;

let parse_opened ~root output =
  let open Result.Syntax in
  let* place, content = split_place output in
  let* opened = place_under ~root place in
  Ok { opened; content }
;;

let read_prefix ~config ~(meta : Keeper_meta_contract.keeper_meta) ~host_path ~max_bytes ~timeout_sec () =
  match Keeper_sandbox_read_backend.confined_path_of_host ~config ~meta ~host_path with
  | Error detail -> Error (Unreadable detail)
  | Ok { Keeper_sandbox_read_backend.path; root } ->
    (match
       Keeper_sandbox_read_backend.run_command_bytes
         ~ok_exit_codes:(0 :: Keeper_sandbox_read_backend.confined_open_exits)
         ~config
         ~meta
         ~command_argv:(read_prefix_argv ~root ~path ~max_bytes)
         ~timeout_sec
         ()
     with
     | Error failure -> Error (error_of_command_failure failure)
     | Ok (Unix.WEXITED 0, output) ->
       parse_opened ~root output |> Result.map_error (fun detail -> Unreadable detail)
     | Ok (Unix.WEXITED code, _) ->
       (match Keeper_sandbox_read_backend.confined_open_refusal_of_exit code with
        | Some refusal -> Error (Refused refusal)
        | None -> Error (Unreadable (Printf.sprintf "the read exited %d" code)))
     | Ok ((Unix.WSIGNALED _ | Unix.WSTOPPED _), _) ->
       Error (Unreadable "the read was stopped by a signal"))
;;
