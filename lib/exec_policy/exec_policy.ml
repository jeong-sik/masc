(** Shared execution policy for shell-like tool frontends.

    This module is the common policy substrate behind Execute and code-shell
    callers. *)

module Paths = Exec_policy_paths
module Log_sanitize = Exec_policy_log_sanitize

let validate_path = Paths.validate_path

(* Every destination this exec lane can name — a stage's own cwd, a
   redirect target, or (task-634 / #26289, operator: amend_closed_keys +
   cd_promote) a closed-table argv operand or a re-opened [sh -c]
   script's own cd/operand targets — answers to this one function.
   [Execute_script_paths] walks the command and names them, also when
   [workdir] is [None]: plain argv children carry no cwd field of their
   own, and what they name is judged all the same.

   The question is where a path leads. Whether anything is there is the
   command's own to find out: a step in front of [cd] may make the folder. *)
let validate_shell_ir_paths
      ?workdir
      ?(host_extra_roots = [])
      ?(host_mount_aliases = [])
      ~extra_roots
      shell_ir
  =
  let validate_path_value value =
    if String.equal value "/dev/null"
    then Ok ()
    else (
      let host_value =
        Paths.project_host_mount_aliases ~aliases:host_mount_aliases value
      in
      if not (validate_path ?workdir ~host_extra_roots ~extra_roots host_value)
      then
        Error
          (Keeper_path_check_error.(
             to_message
               (Path_outside_whitelist
                  { path = value; for_keeper_command = true })))
      else Ok ())
  in
  Execute_script_paths.judge_operands ~judge:validate_path_value shell_ir
;;

let sanitize_command_for_log_of_ir = Log_sanitize.sanitize_command_for_log_of_ir
let truncate_for_log = Log_sanitize.truncate_for_log
