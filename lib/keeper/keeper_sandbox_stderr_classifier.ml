(** Boundary classifier for unstructured container daemon and shell stderr.

    External tools (Docker daemon, OCI/runc runtime, bash) emit unstructured
    diagnostic text on stderr. All raw substring inspection for sandbox
    failure diagnostics is quarantined here behind top-of-module declarative
    rule tables and closed typed outputs. *)

type mount_failure = { mount_path : string }

type exec_stderr_hint =
  | Missing_cwd_directory

(* {1 Declarative boundary rule tables} *)

let max_mount_path_log_len = 4096

let daemon_mount_required_markers =
  [ "error during container init" ]
;;

let daemon_mount_origin_markers =
  [ "Error response from daemon"
  ; "OCI runtime create failed"
  ; "runc create failed"
  ]
;;

let mount_path_quoted_markers =
  [ "error mounting "
  ; "mount_path="
  ]
;;

type exec_stderr_hint_rule =
  { required_substrings : string list
  ; hint : exec_stderr_hint
  }

(* Previously matched the bare 3-char ["cd:"] substring, which fires on user
   output such as [git log --format="cd:%cd"]. Anchor to the bash error shape:
   [bash: cd:] together with [No such file or directory]. Stress test
   2026-05-26. *)
let exec_stderr_hint_rules =
  [ { required_substrings = [ "bash: cd:"; "No such file or directory" ]
    ; hint = Missing_cwd_directory
    }
  ]
;;

(* {1 Classification} *)

let find_char_from s ch pos =
  let rec loop i =
    if i >= String.length s
    then None
    else if Char.equal s.[i] ch
    then Some i
    else loop (i + 1)
  in
  loop pos
;;

let extract_quoted_value_after output marker =
  match String_util.find_substring output marker with
  | None -> None
  | Some marker_at ->
    let quote_at = marker_at + String.length marker in
    if quote_at >= String.length output || not (Char.equal output.[quote_at] '"')
    then None
    else (
      let value_start = quote_at + 1 in
      let value_end =
        match find_char_from output '"' value_start with
        | Some i -> i
        | None -> String.length output
      in
      if value_end <= value_start
      then None
      else
        let value_len = value_end - value_start in
        let bounded_len = min value_len max_mount_path_log_len in
        Some (String.sub output value_start bounded_len))
;;

let looks_daemon_originated_mount_failure output =
  List.for_all (String_util.contains_substring output) daemon_mount_required_markers
  && List.exists (String_util.contains_substring output) daemon_mount_origin_markers
;;

let classify_mount_failure output =
  if not (looks_daemon_originated_mount_failure output)
  then None
  else
    List.find_map (extract_quoted_value_after output) mount_path_quoted_markers
    |> Option.map (fun mount_path -> { mount_path })
;;

let classify_exec_stderr_hint output =
  List.find_map
    (fun rule ->
       if List.for_all (String_util.contains_substring output) rule.required_substrings
       then Some rule.hint
       else None)
    exec_stderr_hint_rules
;;
