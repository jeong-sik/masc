(** Shared execution policy for shell-like tool frontends.

    This module is the common policy substrate behind Execute and code-shell
    callers. *)

module Paths = Exec_policy_paths
module Log_sanitize = Exec_policy_log_sanitize

let validate_path = Paths.validate_path

(* Every destination this exec lane can name — a stage's own cwd, a
   redirect target, or (task-634 / #26289, operator: amend_closed_keys +
   cd_promote) a closed-table argv operand or a re-opened [sh -c]
   script's own cd/operand targets — answers to this one function.  The
   argv-operand pass runs even when [workdir] is [None]: plain argv
   children carry no cwd field of their own, so before this pass their
   destinations were never judged at all (the gap task-634 reports).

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
  let judge_operands () =
    Execute_script_paths.judge_operands ~judge:validate_path_value shell_ir
  in
  let rec validate_redirects = function
    | [] -> Ok ()
    | Masc_exec.Redirect_scope.File { target; _ } :: rest ->
      let target =
        Masc_exec.Path_scope.raw (Masc_exec.Redirect_scope.target_as_written target)
      in
      (match validate_path_value target with
       | Ok () -> validate_redirects rest
       | Error _ as err -> err)
    (* A literal names no path, so there is no path boundary to check. *)
    | (Masc_exec.Redirect_scope.Fd_to_fd _ | Masc_exec.Redirect_scope.Literal _)
      :: rest -> validate_redirects rest
  in
  let validate_cwd = function
    | None -> Ok ()
    | Some cwd -> validate_path_value (Masc_exec.Path_scope.raw cwd)
  in
  let rec validate_simple (simple : Masc_exec.Shell_ir.simple) =
    match validate_cwd simple.cwd with
    | Error _ as err -> err
    | Ok () ->
      (match validate_redirects simple.redirects with
       | Error _ as err -> err
       | Ok () ->
         (* A substitution's child stages carry their own cwd and
            redirects — exactly what the jail exists to validate, since
            [Exec_dispatch.eval_substitutions] dispatches them. *)
         validate_each
           (List.concat_map
              Masc_exec.Shell_ir.subst_children_of_arg
              (simple.Masc_exec.Shell_ir.args
               @ List.map snd simple.Masc_exec.Shell_ir.env)))
  and validate_parsed_shell_ir = function
    | Masc_exec.Shell_ir.Simple simple -> validate_simple simple
    | Masc_exec.Shell_ir.Pipeline stages -> validate_each stages
    | Masc_exec.Shell_ir.Sequence { head; tail } ->
      (match validate_parsed_shell_ir head with
       | Error _ as err -> err
       | Ok () -> validate_each (List.map snd tail))
  and validate_each = function
    | [] -> Ok ()
    | part :: rest ->
      (match validate_parsed_shell_ir part with
       | Ok () -> validate_each rest
       | Error _ as err -> err)
  in
  match validate_parsed_shell_ir shell_ir with
  | Error _ as err -> err
  | Ok () -> judge_operands ()
;;

let sanitize_command_for_log_of_ir = Log_sanitize.sanitize_command_for_log_of_ir
let truncate_for_log = Log_sanitize.truncate_for_log
