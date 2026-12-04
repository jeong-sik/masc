(** See [keeper_lsp_sandbox_document.mli]. *)

module Backend = Keeper_sandbox_read_backend

type server =
  | Found
  | Interpreter_unchecked of { first_line : string }
  | Interpreter_header_incomplete

type project =
  | Project of
      { root : string
      ; reference_index : Lsp_reference_index.presence
      ; server : server
      }
  | No_project of { markers : string list }

type missing =
  | Program of { program : string }
  | Interpreter of
      { executable : string
      ; interpreter : string
      }

type t =
  { document : Lsp_questions.document
  ; project : project
  }

type error =
  | Refused of Backend.confined_open_refusal
  | Document_too_large of { limit_bytes : int }
  | Server_missing of missing
  | Read_failed of string

let document_limit = Lsp_process_manager.max_lsp_message_bytes
let interpreter_header_limit = 4096

(* The metadata fields have their own allowance. The transport's head/tail
   preview is bounded separately and is never parsed as a document. *)
let capture_limit = document_limit + Common.max_process_capture_head_bytes + 1

(* Runs after the prelude, which left the file open on stdin and [$o] naming
   what the endpoint resolved it to. [$1] is the Keeper root, [$3] is [1]
   when the reference index is asked for, [$4] the index directory under a
   project root, [$5] the index artifact's suffix, [$6] the document limit
   plus one sentinel byte, [$7] the server's program, [$8] the interpreter
   header limit in bytes, and every operand
   after those a root marker.

   Any marker makes a directory the root, nearest first, and the walk stops
   at the Keeper root inclusive: the rule [Lsp_project_root.resolve] applies
   on a host. A symlinked index directory is not one, and [find] does not
   follow links below it, as on a host. Eight fields end in NUL, then at
   most [$6] of the opened file's bytes. *)
let walk_and_print =
  {|keeper=$1; ask_index=$3; index_dir=$4; index_suffix=$5; byte_count=$6; program=$7; header_limit=$8; shift 8; dir=${o%/*}; [ -n "$dir" ] || dir=/; state=none; found=; d=$dir; while :; do for m do if [ -e "$d/$m" ]; then found=$d; state=root; break 2; fi; done; [ "$d" = "$keeper" ] && break; p=${d%/*}; [ -n "$p" ] || p=/; [ "$p" = "$d" ] && break; d=$p; done; index=unasked; if [ "$ask_index" = 1 ] && [ "$state" = root ]; then index=missing; s=$found/$index_dir; if [ -d "$s" ] && [ ! -h "$s" ] && [ -n "$(find "$s" -name "*$index_suffix" 2>/dev/null | head -n 1)" ]; then index=present; fi; fi; |}
;;

(* Whether the session could start the server (D3), asked only when the
   walk found a project root: the session runs there, and with no root it
   does not run. The program is looked up as the shim looks it up: as named
   when it holds a slash -- a relative name from the project root, the
   session's directory -- else in the first [PATH] directory holding a
   regular executable file of that name. The command runs in the session's
   empty environment, so its [PATH] is the payload path the session's
   server gets.

   A file that starts with [#!] names its interpreter, and a missing
   interpreter ends the session with 127 as a missing program does. The
   first word after [#!] is the interpreter path. For [env], the rest of the
   line is the one argument Linux hands it, looked up the same way. A line
   this does not read -- an [env] option or assignment, a blank inside the
   argument (macOS splits there and Linux does not), a relative interpreter
   -- is left unchecked. The probe reads only a bounded executable prefix
   and treats a header without a newline in that prefix as incomplete. The
   pipeline leaves the opened document on the parent shell's stdin. *)
let check_server =
  {|
tab=$(printf '\t')
on_path() {
  hit=
  case $1 in
    /*) cand=$1;;
    */*) cand=$found/$1;;
    *)
      ifs0=$IFS; IFS=:; set -f
      for pdir in $PATH; do
        if [ -n "$pdir" ] && [ -f "$pdir/$1" ] && [ -x "$pdir/$1" ]; then
          hit=$pdir/$1; break
        fi
      done
      IFS=$ifs0; set +f
      return 0;;
  esac
  if [ -f "$cand" ] && [ -x "$cand" ]; then hit=$cand; fi
}
check_interpreter() {
  if ! line=$(head -c "$header_limit" -- "$exe" 2>/dev/null |
      { IFS= read -r first && printf '%s' "$first"; }); then
    server=header_incomplete
    return
  fi
  rest=${line#??}
  rest=${rest#"${rest%%[! $tab]*}"}
  interp=${rest%%[ $tab]*}
  arg=${rest#"$interp"}
  arg=${arg#"${arg%%[! $tab]*}"}
  arg=${arg%"${arg##*[! $tab]}"}
  case $interp in
    /*)
      if [ ! -f "$interp" ] || [ ! -x "$interp" ]; then
        server=no_interpreter; missing=$interp
      elif [ "${interp##*/}" = env ]; then
        case $arg in
          ''|-*|*=*|*" "*|*"$tab"*) server=unchecked;;
          *) on_path "$arg"
             if [ -z "$hit" ]; then server=no_interpreter; missing=$arg; fi;;
        esac
      fi;;
    *) server=unchecked;;
  esac
}
server=unasked; exe=; missing=; line=
if [ "$state" = root ]; then
  on_path "$program"; exe=$hit; server=found
  if [ -z "$exe" ]; then
    server=no_program
  elif [ "$(head -c 2 -- "$exe" 2>/dev/null)" = '#!' ]; then
    check_interpreter
  fi
fi
if [ "$server" != unchecked ]; then line=; fi
printf '%s\0%s\0%s\0%s\0%s\0%s\0%s\0%s\0' "$o" "$state" "$found" "$index" "$server" "$exe" "$missing" "$line" && exec head -c "$byte_count"|}
;;

(* Each operand that names a regular file is opened the way the prelude
   opens one, and named by the descriptor's link: the same resolution, so an
   answer and the document are compared in one spelling. Anything else (a
   FIFO would block the open) resolves to nothing. *)
let resolve_each =
  {|for p do r=; if [ -f "$p" ]; then r=$( exec < "$p" && readlink /proc/self/fd/0 ) 2>/dev/null || r=; fi; printf '%s\0%s\0' "$p" "$r"; done|}
;;

let run ?on_stdout_chunk ~(runner : Masc_exec.Sandbox_target.runner) argv =
  runner ~on_stdout_chunk ~on_stderr_chunk:None ~stdin_content:None ~argv ~env:[||]
    ~cwd:None
;;

let describe_status = function
  | Unix.WEXITED code -> Printf.sprintf "exit %d" code
  | Unix.WSIGNALED signal -> Printf.sprintf "signal %d" signal
  | Unix.WSTOPPED signal -> Printf.sprintf "stopped %d" signal
;;

let unexpected status stderr =
  Printf.sprintf "%s: %s" (describe_status status) (String.trim stderr)
;;

(* [count] NUL-terminated fields and the byte offset after them. *)
let fields text ~from ~count =
  let rec take acc from remaining =
    if remaining = 0
    then Some (List.rev acc, from)
    else (
      match String.index_from_opt text from '\000' with
      | None -> None
      | Some stop -> take (String.sub text from (stop - from) :: acc) (stop + 1) (remaining - 1))
  in
  take [] from count
;;

(* Only references needs the index; the outline ([None]) asks no question
   at a position. *)
let index_of ~language ~question =
  match question, Lsp_process_manager.reference_index_of_language language with
  | Some Lsp_questions.References, Some index -> Some index
  | Some Lsp_questions.(Definition | Hover), _ | Some Lsp_questions.References, None | None, _ ->
    None
;;

(* The server's state is [None] exactly when the walk found no root. *)
let project_of ~markers ~index ~state ~found ~index_state ~server =
  match state, index_state, index, server with
  | "root", "unasked", None, Some server when found <> "" ->
    Ok (Project { root = found; reference_index = Lsp_reference_index.Present; server })
  | "root", "present", Some _, Some server when found <> "" ->
    Ok (Project { root = found; reference_index = Lsp_reference_index.Present; server })
  | "root", "missing", Some { Lsp_process_manager.build_command; search_root; _ }, Some server
    when found <> "" ->
    Ok
      (Project
         { root = found
         ; reference_index =
             Lsp_reference_index.Missing
               { build_command; searched = Filename.concat found search_root }
         ; server
         })
  | "none", "unasked", (None | Some _), None when found = "" -> Ok (No_project { markers })
  | _ ->
    Error
      (Read_failed
         (Printf.sprintf "unreadable answer: root %S at %S, index %S" state found index_state))
;;

let server_of ~program ~server ~executable ~missing ~first_line =
  match server with
  | "unasked" when executable = "" -> Ok None
  | "found" when executable <> "" -> Ok (Some Found)
  | "unchecked" when executable <> "" && first_line <> "" ->
    Ok (Some (Interpreter_unchecked { first_line }))
  | "header_incomplete" when executable <> "" && first_line = "" ->
    Ok (Some Interpreter_header_incomplete)
  | "no_program" when executable = "" -> Error (Server_missing (Program { program }))
  | "no_interpreter" when executable <> "" && missing <> "" ->
    Error (Server_missing (Interpreter { executable; interpreter = missing }))
  | _ ->
    Error
      (Read_failed
         (Printf.sprintf
            "unreadable answer: server %S at %S, missing %S" server executable missing))
;;

let read ~runner ~keeper_root ~path ~language ~question ~program =
  let markers = Lsp_process_manager.root_markers_of_language language in
  let index = index_of ~language ~question in
  let index_operands =
    match index with
    | Some { Lsp_process_manager.search_root; artifact_suffix; _ } ->
      [ "1"; search_root; artifact_suffix ]
    | None -> [ "0"; ""; "" ]
  in
  let argv =
    [ "sh"
    ; "-c"
    ; Backend.confined_open_prelude ^ walk_and_print ^ check_server
    ; "sh"
    ; keeper_root
    ; path
    ]
    @ index_operands
    @ [ string_of_int (document_limit + 1); program; string_of_int interpreter_header_limit ]
    @ markers
  in
  let output = Buffer.create 4096 in
  let overflow = ref false in
  let on_stdout_chunk chunk =
    if not !overflow then (
      if String.length chunk > capture_limit - Buffer.length output
      then (
        overflow := true;
        Buffer.reset output)
      else Buffer.add_string output chunk)
  in
  let too_large () = Error (Document_too_large { limit_bytes = document_limit }) in
  match run ~on_stdout_chunk ~runner argv with
  | Masc_exec.Sandbox_target.Transport_failed { reason; _ } -> Error (Read_failed reason)
  | Masc_exec.Sandbox_target.Ran { status = Unix.WEXITED 0; _ } ->
    if !overflow
    then too_large ()
    else (
      let stdout = Buffer.contents output in
      match fields stdout ~from:0 ~count:8 with
      | Some ([ opened; state; found; index_state; server; executable; missing; first_line ], from)
        ->
        let length = String.length stdout - from in
        if length > document_limit
        then too_large ()
        else (
          let ( let* ) = Result.bind in
          let* server = server_of ~program ~server ~executable ~missing ~first_line in
          let* project = project_of ~markers ~index ~state ~found ~index_state ~server in
          let text = String.sub stdout from length in
          Ok { document = { Lsp_questions.path = opened; text }; project })
      | Some _ | None -> Error (Read_failed "unreadable answer: the header is incomplete"))
  | Masc_exec.Sandbox_target.Ran { status = Unix.WEXITED code as status; stderr; _ } ->
    (match Backend.confined_open_refusal_of_exit code with
     | Some refusal -> Error (Refused refusal)
     | None -> Error (Read_failed (unexpected status stderr)))
  | Masc_exec.Sandbox_target.Ran { status = (Unix.WSIGNALED _ | Unix.WSTOPPED _) as status; stderr; _ }
    -> Error (Read_failed (unexpected status stderr))
;;

let rec pairs acc text from =
  if from = String.length text
  then Ok (List.rev acc)
  else (
    match fields text ~from ~count:2 with
    | Some ([ path; resolved ], next) ->
      let resolved = if resolved = "" then None else Some resolved in
      pairs ((path, resolved) :: acc) text next
    | Some _ | None -> Error "unreadable answer: a path without its resolution")
;;

let realpaths ~runner paths =
  match paths with
  | [] -> Ok []
  | _ :: _ ->
    (match run ~runner ([ "sh"; "-c"; resolve_each; "sh" ] @ paths) with
     | Masc_exec.Sandbox_target.Transport_failed { reason; _ } -> Error reason
     | Masc_exec.Sandbox_target.Ran { status = Unix.WEXITED 0; stdout; _ } -> pairs [] stdout 0
     | Masc_exec.Sandbox_target.Ran
         { status = (Unix.WEXITED _ | Unix.WSIGNALED _ | Unix.WSTOPPED _) as status; stderr; _ } ->
       Error (unexpected status stderr))
;;
