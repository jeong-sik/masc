(** See [keeper_lsp_sandbox_document.mli]. *)

module Backend = Keeper_sandbox_read_backend

type project =
  | Project of
      { root : string
      ; reference_index : Lsp_reference_index.presence
      }
  | No_project of { markers : string list }

type t =
  { document : Lsp_questions.document
  ; project : project
  }

type error =
  | Refused of Backend.confined_open_refusal
  | Document_too_large of { limit_bytes : int }
  | Read_failed of string

let document_limit = Lsp_process_manager.max_lsp_message_bytes

(* The four metadata fields have their own allowance. The transport's
   head/tail preview is bounded separately and is never parsed as a document. *)
let capture_limit = document_limit + Common.max_process_capture_head_bytes + 1

(* Runs after the prelude, which left the file open on stdin and [$o] naming
   what the endpoint resolved it to. [$1] is the Keeper root, [$3] is [1]
   when the reference index is asked for, [$4] the index directory under a
   project root, [$5] the index artifact's suffix, [$6] the document limit
   plus one sentinel byte, and every operand after those a root marker.

   Any marker makes a directory the root, nearest first, and the walk stops
   at the Keeper root inclusive: the rule [Lsp_project_root.resolve] applies
   on a host. A symlinked index directory is not one, and [find] does not
   follow links below it, as on a host. Four fields end in NUL, then the
   opened file's bytes. *)
let walk_and_print =
  {|keeper=$1; ask_index=$3; index_dir=$4; index_suffix=$5; byte_count=$6; shift 6; dir=${o%/*}; [ -n "$dir" ] || dir=/; state=none; found=; d=$dir; while :; do for m do if [ -e "$d/$m" ]; then found=$d; state=root; break 2; fi; done; [ "$d" = "$keeper" ] && break; p=${d%/*}; [ -n "$p" ] || p=/; [ "$p" = "$d" ] && break; d=$p; done; index=unasked; if [ "$ask_index" = 1 ] && [ "$state" = root ]; then index=missing; s=$found/$index_dir; if [ -d "$s" ] && [ ! -h "$s" ] && [ -n "$(find "$s" -name "*$index_suffix" 2>/dev/null | head -n 1)" ]; then index=present; fi; fi; printf '%s\0%s\0%s\0%s\0' "$o" "$state" "$found" "$index" && exec head -c "$byte_count"|}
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

let index_of ~language ~question =
  match question, Lsp_process_manager.reference_index_of_language language with
  | Lsp_questions.References, Some index -> Some index
  | Lsp_questions.(Definition | Hover), _ | Lsp_questions.References, None -> None
;;

let project_of ~markers ~index ~state ~found ~index_state =
  match state, index_state, index with
  | "root", "unasked", None when found <> "" ->
    Ok (Project { root = found; reference_index = Lsp_reference_index.Present })
  | "root", "present", Some _ when found <> "" ->
    Ok (Project { root = found; reference_index = Lsp_reference_index.Present })
  | "root", "missing", Some { Lsp_process_manager.build_command; search_root; _ }
    when found <> "" ->
    Ok
      (Project
         { root = found
         ; reference_index =
             Lsp_reference_index.Missing
               { build_command; searched = Filename.concat found search_root }
         })
  | "none", "unasked", (None | Some _) when found = "" -> Ok (No_project { markers })
  | _ ->
    Error
      (Read_failed
         (Printf.sprintf "unreadable answer: root %S at %S, index %S" state found index_state))
;;

let read ~runner ~keeper_root ~path ~language ~question =
  let markers = Lsp_process_manager.root_markers_of_language language in
  let index = index_of ~language ~question in
  let index_operands =
    match index with
    | Some { Lsp_process_manager.search_root; artifact_suffix; _ } ->
      [ "1"; search_root; artifact_suffix ]
    | None -> [ "0"; ""; "" ]
  in
  let argv =
    [ "sh"; "-c"; Backend.confined_open_prelude ^ walk_and_print; "sh"; keeper_root; path ]
    @ index_operands
    @ (string_of_int (document_limit + 1) :: markers)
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
      match fields stdout ~from:0 ~count:4 with
      | Some ([ opened; state; found; index_state ], from) ->
        let length = String.length stdout - from in
        if length > document_limit
        then too_large ()
        else
          Result.map
            (fun project ->
              let text = String.sub stdout from length in
              { document = { Lsp_questions.path = opened; text }; project })
            (project_of ~markers ~index ~state ~found ~index_state)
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
