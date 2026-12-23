(** Shared execution policy for shell-like tool frontends.

    This module is the common policy substrate behind Execute and code-shell
    callers. *)

module Paths = Exec_policy_paths
module Log_sanitize = Exec_policy_log_sanitize

let resolve_path = Paths.resolve_path
let validate_path = Paths.validate_path

let path_is_existing_dir ?workdir path =
  let resolved = resolve_path ?base_dir:workdir path in
  Fs_compat.is_directory resolved
;;

(* Largest number of sibling directory names surfaced in a
   [Cwd_not_directory] hint. Bounds the operator-facing message when the
   nearest existing ancestor holds many entries. *)
let max_cwd_hint_siblings = 12

let existing_sibling_dirs_hint ?workdir path =
  let resolved = resolve_path ?base_dir:workdir path in
  let is_dir p = try Sys.is_directory p with Sys_error _ -> false in
  let rec nearest_existing_ancestor p =
    let parent = Filename.dirname p in
    if String.equal parent p
    then None (* reached the filesystem root without an existing directory *)
    else if is_dir parent
    then Some parent
    else nearest_existing_ancestor parent
  in
  match nearest_existing_ancestor resolved with
  | None -> None
  | Some ancestor ->
    (match Sys.readdir ancestor with
     | exception Sys_error _ -> None
     | entries ->
       let dirs =
         entries
         |> Array.to_list
         |> List.filter (fun e -> is_dir (Filename.concat ancestor e))
         |> List.sort String.compare
       in
       (match dirs with
        | [] -> None
        | _ ->
          let total = List.length dirs in
          let shown, omitted =
            if total > max_cwd_hint_siblings
            then
              ( List.filteri (fun i _ -> i < max_cwd_hint_siblings) dirs
              , total - max_cwd_hint_siblings )
            else dirs, 0
          in
          let suffix =
            if omitted > 0 then Printf.sprintf ", +%d more" omitted else ""
          in
          let vars =
            [ "ancestor", Filename.basename ancestor
            ; "dirs", String.concat ", " shown
            ; "suffix", suffix
            ]
          in
          (match
             Prompt_registry.render_prompt_template
               Prompt_names.exec_policy_cwd_existing_siblings_hint
               vars
           with
           | Ok text -> Some (String.trim text)
           | Error detail ->
             (* Bare data, never inline prose: the sibling list still reaches
                the model when the managed hint template is missing. *)
             Log.Misc.warn
               "exec_policy cwd hint did not render, falling back to the bare data: %s"
               detail;
             Some (String.concat ", " shown ^ suffix))))
;;

(* Every destination this exec lane can name — a stage's own cwd, a
   redirect target, or (task-634 / #26289, operator: amend_closed_keys +
   cd_promote) a closed-table argv operand or a re-opened [sh -c]
   script's own cd/operand targets — answers to this one function.  The
   argv-operand pass runs even when [workdir] is [None]: plain argv
   children carry no cwd field of their own, so before this pass their
   destinations were never judged at all (the gap task-634 reports). *)
let validate_shell_ir_paths
      ?(requires_existing_dir = true)
      ?workdir
      ?(host_extra_roots = [])
      ?(host_mount_aliases = [])
      ~extra_roots
      shell_ir
  =
  let validate_path_value ~requires_existing_dir value =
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
      else if requires_existing_dir && not (path_is_existing_dir ?workdir host_value)
      then
        Error
          (Keeper_path_check_error.(
             to_message
               (Cwd_not_directory
                  { path = value
                  ; hint = existing_sibling_dirs_hint ?workdir host_value
                  })))
      else Ok ())
  in
  let judge_operands () =
    Execute_script_paths.judge_operands
      ~judge:(fun ~requires_existing_dir:is_cd value ->
        (* A cd operand must name an existing directory only where the
           command runs on this filesystem: [requires_existing_dir] is false
           for a guest (micro-VM, SSH, delegated) whose checkouts the host
           cannot see. Judging every cd operand with [is_cd] alone refused
           "cd masc" on every microvm keeper for a checkout its own prompt
           listed -- 145 tool_execute rejections on 2026-09-22. *)
        validate_path_value ~requires_existing_dir:(is_cd && requires_existing_dir) value)
      ~limit:16
      shell_ir
  in
  let rec validate_redirects = function
    | [] -> Ok ()
    | Masc_exec.Redirect_scope.File { target; _ } :: rest ->
      let target =
        Masc_exec.Path_scope.raw (Masc_exec.Redirect_scope.target_as_written target)
      in
      (match validate_path_value ~requires_existing_dir:false target with
       | Ok () -> validate_redirects rest
       | Error _ as err -> err)
    (* A literal names no path, so there is no path boundary to check. *)
    | (Masc_exec.Redirect_scope.Fd_to_fd _ | Masc_exec.Redirect_scope.Literal _)
      :: rest -> validate_redirects rest
  in
  let validate_cwd = function
    | None -> Ok ()
    | Some cwd ->
      Masc_exec.Path_scope.raw cwd
      |> validate_path_value ~requires_existing_dir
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
