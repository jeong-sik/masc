(* Execute_script_paths — the closed destination vocabulary for the exec
   lane, and the one operand pass that carries it to the judge.

   Goal task-634 / issue #26289 (operator decision, ask938aaf519a5c543e):
   destination paths reached the process while the approval layer judged
   only the shell's own cwd field and redirects.  The operator picked:
   - read_superset — the READ authority widens to include the same
     objective roots the exec policy judges (implemented on the read
     side, Keeper_alerting_path); the write authority does not move;
   - amend_closed_keys — argv operands of a closed program-key table are
     judged by the same authority (this module's argv pass);
   - cd_promote — the script lane's cd targets are judged too (this
     module's script pass).  open-then-verify was NOT picked: referent
     verification (A3 symlink escape) stays out of scope and recorded.

   Every source converges on one Shell IR at the gate, so
   Exec_policy.validate_shell_ir_paths runs this pass on plain argv
   children, shell-costumed children and the script child alike: argv
   operands come from the closed table, script destinations from
   re-opening the [sh -c] / [bash -c] subscript with the repo's subset
   parser.

   Naming is intentionally partial and fails OPEN, not closed: an
   operand this table cannot cleanly name (a shell variable, a glob, a
   substitution, an unparseable subscript) is left to the box's
   existing authority exactly as it was before this module existed, and
   so is what a line makes of its own folders: a link that an earlier
   step makes is not followed, a step behind [;] is read as if the [cd]
   in front of it had led where it says, and so is [c] in
   [cd a && b || c], which also runs when that [cd] fails; where a line
   can stand in more than two folders it is read from two of them,
   [cd a || cd b || cd c && rm x] from [a] and [c], and
   [cd a || cd b || true && rm x] from [a] and [b] —
   this module only ever narrows what was previously never judged at
   all, it does not newly reject commands the gate already ran. One
   reading asks for more than the shell does: [cd a || exit 1 && rm ../b]
   is refused for the [../b] of the folder in front of the [cd], where
   [exit] ends the line before the [rm]. Every
   destination it DOES name is judged by the caller's own whitelist
   function — the same one that already judges cwd and redirects — so
   there is exactly one judge and one set of error messages, never a
   second containment rule invented here. *)

(* A destination is a path as the command names it. Whether it exists is not
   asked: an earlier step of the same line may make it, and the shell says so
   when a folder is not there. *)
type named =
  | Destinations of string list
  | Outside_vocabulary  (* the box keeps judging this text *)

(* The folder that a name on the line is read from. A [cd] and a [git -C] move
   it; where [cd ~], [cd -] and a pattern lead does not stand on the line. *)
type folder =
  | Here  (* where the reading starts *)
  | Below of string  (* this name, read from there *)
  | Not_on_the_line

(* A relative name read from a folder that is not on the line names nothing:
   the box keeps judging it. *)
let read_from folder name =
  if not (Filename.is_relative name)
  then Some name
  else (
    match folder with
    | Here -> Some name
    | Below parent -> Some (Filename.concat parent name)
    | Not_on_the_line -> None)
;;

let enter folder name =
  match read_from folder name with
  | Some path -> Below path
  | None -> Not_on_the_line
;;

(* Where the shell stands between two steps of a line. Whether a step behind
   [||] runs is not on the line, and it can be a [cd], or run because the [cd]
   in front of it failed. So both folders are kept, and a name is judged from
   each. *)
type place =
  { if_left_out : folder  (* no step behind a [||] has run *)
  ; if_run : folder  (* one has *)
  }

let at folder = { if_left_out = folder; if_run = folder }

let read_from_place { if_left_out; if_run } name =
  List.sort_uniq
    String.compare
    (List.filter_map (fun folder -> read_from folder name) [ if_left_out; if_run ])
;;

let enter_from_place { if_left_out; if_run } name =
  { if_left_out = enter if_left_out name; if_run = enter if_run name }
;;

let bin_name (bin : Masc_exec.Exec_program.t) : string =
  Masc_exec.Exec_program.to_string bin
;;

let bin_base (bin : Masc_exec.Exec_program.t) : string =
  Filename.basename (bin_name bin)
;;

let is_cd_stage (stage : Masc_exec.Shell_ir.simple) : bool =
  String.equal (bin_base stage.bin) "cd"
;;

let looks_like_option (s : string) : bool =
  String.length s >= 2 && String.unsafe_get s 0 = '-'
;;

(* The shell puts a home folder in place of an unquoted [~] in front of a
   word. Which one is not on the line, as with a variable. *)
let rec starts_with_a_home = function
  | Masc_exec.Shell_ir.Lit (text, { Masc_exec.Shell_ir.quoted = false }) ->
    String.starts_with ~prefix:"~" text
  | Masc_exec.Shell_ir.Concat (first :: _) -> starts_with_a_home first
  | Masc_exec.Shell_ir.Concat []
  | Masc_exec.Shell_ir.Lit (_, { Masc_exec.Shell_ir.quoted = true })
  | Masc_exec.Shell_ir.Var _
  | Masc_exec.Shell_ir.Subst _ -> false
;;

let classify_arg arg =
  match Masc_exec.Shell_ir.literal_text arg with
  | Some text when not (starts_with_a_home arg) -> `Lit text
  | Some _ | None -> `Glob_or_dynamic
;;

let rec cd_operands = function
  | [] -> Ok []
  | arg :: rest ->
    (match classify_arg arg with
     | `Lit "--" -> Ok rest
     | `Lit opt
       when String.length opt >= 2
            && opt.[0] = '-'
            && opt.[1] <> '-'
            && String.for_all (function '-' | 'L' | 'P' -> true | _ -> false) opt ->
       cd_operands rest
     | `Lit opt when looks_like_option opt -> Error ()
     | `Lit _ | `Glob_or_dynamic -> Ok (arg :: rest))
;;

(* [cd -] goes back to the folder the shell was in before. Which one that is
   does not stand in the word. *)
let cd_target arg =
  match classify_arg arg with
  | `Lit "-" -> None
  | `Lit target when not (looks_like_option target) -> Some target
  | `Lit _ | `Glob_or_dynamic -> None
;;

let value_after_eq ~prefix (s : string) : string option =
  if String.starts_with ~prefix s
  then (
    let plen = String.length prefix in
    Some (String.sub s plen (String.length s - plen)))
  else None
;;

(* ------------------------------------------------------------------ *)
(* Closed program-key table (operator: amend_closed_keys).             *)
(* ------------------------------------------------------------------ *)

let git_standalone_globals =
  [ "--no-pager"
  ; "-p"
  ; "-P"
  ; "--paginate"
  ; "--no-replace-objects"
  ; "--bare"
  ; "--no-optional-locks"
  ; "--literal-pathspecs"
  ; "--glob-pathspecs"
  ; "--noglob-pathspecs"
  ; "--icase-pathspecs"
  ; "--no-lazy-fetch"
  ; "--no-advice"
  ]
;;

let git_value_globals_non_path =
  [ "-c"; "--config-env"; "--namespace"; "--exec-path"; "--super-prefix" ]
;;

let git_attached_globals_non_path =
  [ "--config-env="; "--namespace="; "--exec-path="; "--super-prefix=" ]
;;

let git_worktree_path ~is_add (args : Masc_exec.Shell_ir.arg list) : named =
  let rec scan ~after_double_dash = function
    | [] -> Destinations []
    | arg :: tail ->
      (match classify_arg arg with
       | `Glob_or_dynamic -> Outside_vocabulary
       | `Lit "--" when not after_double_dash -> scan ~after_double_dash:true tail
       | `Lit s when (not after_double_dash) && looks_like_option s ->
         if is_add
            && (String.equal s "-b"
                || String.equal s "-B"
                || String.equal s "--reason")
         then (
           match tail with
           | [] -> Outside_vocabulary
           | _branch_or_reason :: rest -> scan ~after_double_dash rest)
         else scan ~after_double_dash tail
       | `Lit target ->
         (* [git worktree add <path> <commit-ish>] and [git worktree remove <path>]
            each name one filesystem path; any trailing positional argument on
            [add] is a commit-ish ref, not a destination. *)
         Destinations [ target ])
  in
  scan ~after_double_dash:false args
;;

(* git enters the folder of each [-C] in turn and reads its other paths from
   the last one, also those written in front of it. *)
type git_paths =
  { folder : folder
  ; entered : string list  (* what each [-C] leads to, last one first *)
  ; others : string list  (* as written, last one first *)
  }

let no_git_paths = { folder = Here; entered = []; others = [] }

let add_git_path flag name paths =
  if String.equal flag "-C"
  then
    { paths with
      folder = enter paths.folder name
    ; entered = Option.to_list (read_from paths.folder name) @ paths.entered
    }
  else { paths with others = name :: paths.others }
;;

let git_destinations { folder; entered; others } =
  List.rev entered @ List.filter_map (read_from folder) (List.rev others)
;;

let git_stage_destinations (args : Masc_exec.Shell_ir.arg list) : named =
  let rec scan_globals paths = function
    | [] -> Destinations (git_destinations paths)
    | hd :: tl ->
      (match classify_arg hd with
       | `Glob_or_dynamic -> Outside_vocabulary
       | `Lit "--" -> inspect_subcommand paths tl
       | `Lit (("-C" | "--git-dir" | "--work-tree") as flag) ->
         (match tl with
          | [] -> Destinations (git_destinations paths)
          | next :: rest ->
            (match classify_arg next with
             | `Glob_or_dynamic -> Outside_vocabulary
             | `Lit target ->
               if looks_like_option target
               then Outside_vocabulary
               else scan_globals (add_git_path flag target paths) rest))
       | `Lit flag when String.starts_with ~prefix:"-C" flag ->
         let target = String.sub flag 2 (String.length flag - 2) in
         scan_globals (add_git_path "-C" target paths) tl
       | `Lit flag ->
         (match
            match value_after_eq ~prefix:"--git-dir=" flag with
            | Some _ as hit -> hit
            | None -> value_after_eq ~prefix:"--work-tree=" flag
          with
          | Some target ->
            if String.equal target ""
            then Outside_vocabulary
            else scan_globals (add_git_path flag target paths) tl
          | None ->
            if List.mem flag git_value_globals_non_path
            then (
              match tl with
              | [] -> Destinations (git_destinations paths)
              | _val :: rest -> scan_globals paths rest)
            else if
              List.exists
                (fun prefix -> String.starts_with ~prefix flag)
                git_attached_globals_non_path
              || List.mem flag git_standalone_globals
            then scan_globals paths tl
            else if looks_like_option flag
            then Outside_vocabulary
            else inspect_subcommand paths (hd :: tl)))
  and inspect_subcommand paths = function
    | sub1 :: sub2 :: rest ->
      (match classify_arg sub1, classify_arg sub2 with
       | `Lit "worktree", `Lit (("add" | "remove") as verb) ->
         (match git_worktree_path ~is_add:(String.equal verb "add") rest with
          | Destinations names ->
            Destinations
              (git_destinations { paths with others = List.rev_append names paths.others })
          | Outside_vocabulary -> Outside_vocabulary)
       | `Lit "worktree", `Glob_or_dynamic -> Outside_vocabulary
       | (`Lit _ | `Glob_or_dynamic), (`Lit _ | `Glob_or_dynamic) ->
         Destinations (git_destinations paths))
    | [] | [ _ ] -> Destinations (git_destinations paths)
  in
  scan_globals no_git_paths args
;;

let file_cmd_destinations ~is_mkdir ~allow_short_t
    (args : Masc_exec.Shell_ir.arg list)
  : named
  =
  let rec collect ~after_double_dash acc = function
    | [] -> Destinations (List.rev acc)
    | arg :: tail ->
      (match classify_arg arg with
       | `Glob_or_dynamic -> Outside_vocabulary
       | `Lit "--" when not after_double_dash -> collect ~after_double_dash:true acc tail
       | `Lit s when (not after_double_dash) && looks_like_option s ->
         (match
            match value_after_eq ~prefix:"--target-directory=" s with
            | Some _ as hit -> hit
            | None -> value_after_eq ~prefix:"--output=" s
          with
          | Some target ->
            if String.equal target ""
            then Outside_vocabulary
            else collect ~after_double_dash (target :: acc) tail
          | None ->
            if String.equal s "--target-directory"
               || String.equal s "--output"
               || (allow_short_t && String.equal s "-t")
            then (
              match tail with
              | [] -> Outside_vocabulary
              | next :: rest ->
                (match classify_arg next with
                 | `Glob_or_dynamic -> Outside_vocabulary
                 | `Lit target ->
                   collect ~after_double_dash (target :: acc) rest))
            else if allow_short_t && String.starts_with ~prefix:"-t" s && String.length s > 2
            then (
              let target = String.sub s 2 (String.length s - 2) in
              collect ~after_double_dash (target :: acc) tail)
            else if is_mkdir && (String.equal s "-m" || String.equal s "--mode")
            then (
              match tail with
              | [] -> Outside_vocabulary
              | next :: rest ->
                (match classify_arg next with
                 | `Glob_or_dynamic -> Outside_vocabulary
                 | `Lit _mode -> collect ~after_double_dash acc rest))
            else collect ~after_double_dash acc tail)
       | `Lit s -> collect ~after_double_dash (s :: acc) tail)
  in
  collect ~after_double_dash:false [] args
;;

let stage_extra_destinations (stage : Masc_exec.Shell_ir.simple) : string list =
  let cwd_dest =
    match stage.cwd with
    | None -> []
    | Some scope -> [ Masc_exec.Path_scope.raw scope ]
  in
  let redirect_dests =
    List.filter_map
      (function
        | Masc_exec.Redirect_scope.File { target; _ } ->
          let scope = Masc_exec.Redirect_scope.target_as_written target in
          let raw = Masc_exec.Path_scope.raw scope in
          if Masc_exec.Path_scope.is_discard_sink scope || String.equal raw "/dev/null"
          then None
          else Some raw
        | Masc_exec.Redirect_scope.Fd_to_fd _ | Masc_exec.Redirect_scope.Literal _ -> None)
      stage.redirects
  in
  cwd_dest @ redirect_dests
;;

(* One stage's argv destinations under the closed table.  Non-literal
   operands and glob operands leave the destination set incomplete —
   refused for judging, never partially named. *)
let argv_stage_destinations (stage : Masc_exec.Shell_ir.simple) : named =
  if is_cd_stage stage then
    match cd_operands stage.args with
    | Ok [ arg ] ->
      (match cd_target arg with
       | Some target -> Destinations [ target ]
       | None -> Outside_vocabulary)
    | Ok ([] | _ :: _ :: _) | Error () -> Outside_vocabulary
  else (
    match bin_base stage.bin with
    | "git" -> git_stage_destinations stage.args
    | "mkdir" -> file_cmd_destinations ~is_mkdir:true ~allow_short_t:false stage.args
    | "rm" -> file_cmd_destinations ~is_mkdir:false ~allow_short_t:false stage.args
    | "cp" | "mv" -> file_cmd_destinations ~is_mkdir:false ~allow_short_t:true stage.args
    | _ -> Destinations [])
;;

let literal_file_cmd_destinations ~is_mkdir ~allow_short_t
    (args : Masc_exec.Shell_ir.arg list)
  : string list
  =
  let rec collect ~after_double_dash acc = function
    | [] -> List.rev acc
    | arg :: tail ->
      (match classify_arg arg with
       | `Glob_or_dynamic -> collect ~after_double_dash acc tail
       | `Lit "--" when not after_double_dash -> collect ~after_double_dash:true acc tail
       | `Lit s when (not after_double_dash) && looks_like_option s ->
         (match
            match value_after_eq ~prefix:"--target-directory=" s with
            | Some _ as hit -> hit
            | None -> value_after_eq ~prefix:"--output=" s
          with
          | Some target when not (String.equal target "") ->
            collect ~after_double_dash (target :: acc) tail
          | Some _ -> collect ~after_double_dash acc tail
          | None ->
            if String.equal s "--target-directory"
               || String.equal s "--output"
               || (allow_short_t && String.equal s "-t")
            then (
              match tail with
              | [] -> List.rev acc
              | next :: rest ->
                (match classify_arg next with
                 | `Lit target when not (looks_like_option target) ->
                   collect ~after_double_dash (target :: acc) rest
                 | `Lit _ | `Glob_or_dynamic -> collect ~after_double_dash acc rest))
            else if allow_short_t && String.starts_with ~prefix:"-t" s && String.length s > 2
            then
              collect ~after_double_dash (String.sub s 2 (String.length s - 2) :: acc) tail
            else if is_mkdir && (String.equal s "-m" || String.equal s "--mode")
            then (
              match tail with
              | [] -> List.rev acc
              | _ :: rest -> collect ~after_double_dash acc rest)
            else collect ~after_double_dash acc tail)
       | `Lit s -> collect ~after_double_dash (s :: acc) tail)
  in
  collect ~after_double_dash:false [] args
;;

let literal_git_destinations (args : Masc_exec.Shell_ir.arg list) : string list =
  let rec scan paths = function
    | [] -> git_destinations paths
    | hd :: tl ->
      (match classify_arg hd with
       | `Glob_or_dynamic -> scan paths tl
       | `Lit (("-C" | "--git-dir" | "--work-tree") as flag) ->
         (match tl with
          | [] -> git_destinations paths
          | next :: rest ->
            (match classify_arg next with
             | `Lit target when not (looks_like_option target) ->
               scan (add_git_path flag target paths) rest
             | `Lit _ | `Glob_or_dynamic ->
               if String.equal flag "-C"
               then scan { paths with folder = Not_on_the_line } rest
               else scan paths rest))
       | `Lit flag when String.starts_with ~prefix:"-C" flag ->
         scan (add_git_path "-C" (String.sub flag 2 (String.length flag - 2)) paths) tl
       | `Lit flag ->
         (match
            match value_after_eq ~prefix:"--git-dir=" flag with
            | Some _ as hit -> hit
            | None -> value_after_eq ~prefix:"--work-tree=" flag
          with
          | Some target when not (String.equal target "") ->
            scan (add_git_path flag target paths) tl
          | Some _ | None ->
            if List.mem flag git_value_globals_non_path
            then (
              match tl with
              | [] -> git_destinations paths
              | _ :: rest -> scan paths rest)
            else scan paths tl))
  in
  scan no_git_paths args
;;

let literal_stage_destinations (stage : Masc_exec.Shell_ir.simple) : string list =
  if is_cd_stage stage
  then (
    match cd_operands stage.args with
    | Ok args -> List.filter_map cd_target args
    | Error () -> [])
  else (
    match bin_base stage.bin with
    | "git" -> literal_git_destinations stage.args
    | "mkdir" -> literal_file_cmd_destinations ~is_mkdir:true ~allow_short_t:false stage.args
    | "rm" | "chmod" | "touch" | "truncate" ->
      literal_file_cmd_destinations ~is_mkdir:false ~allow_short_t:false stage.args
    | "cp" | "mv" | "ln" ->
      literal_file_cmd_destinations ~is_mkdir:false ~allow_short_t:true stage.args
    | _ -> [])
;;

(* ------------------------------------------------------------------ *)
(* Script pass (operator: cd_promote): re-open the [sh -c] subscript.  *)
(* ------------------------------------------------------------------ *)

(* A word behind a ksh operand as the parser takes one more word. ksh gets
   its text as a value, so nothing in it is unquoted. A glob pattern is a
   literal that keeps its mark, and lands where the parser puts a pattern
   written in the text. The text of a word that holds a variable or a
   substitution is not on the line. *)
let word_behind (arg : Masc_exec.Shell_ir.arg) : Masc_exec_bash_parser.Bash.word_behind =
  match Masc_exec.Shell_ir.literal_text arg, arg with
  | Some text, _ ->
    Masc_exec_bash_parser.Bash.Literal (text, { Masc_exec.Shell_ir.quoted = true })
  | None, Masc_exec.Shell_ir.Lit (text, meta) ->
    Masc_exec_bash_parser.Bash.Literal (text, meta)
  | None, (Masc_exec.Shell_ir.Concat _ | Masc_exec.Shell_ir.Var _ | Masc_exec.Shell_ir.Subst _) ->
    Masc_exec_bash_parser.Bash.Unknown_text
;;

(* What a shell stage runs from its arguments, as [Masc_exec.Shell_invocation]
   reads it. The Gate reads an argv through the same module, and both take
   the text of a word from [Masc_exec.Shell_ir.literal_text]. *)
let shell_reading ~handed (written : Masc_exec.Shell_ir.simple)
  : Masc_exec.Shell_ir.arg Masc_exec.Shell_invocation.reading
  =
  Masc_exec.Shell_invocation.read
    ~program:(bin_name written.bin)
    ~text:Masc_exec.Shell_ir.literal_text
    ~handed
    written.args
;;

(* ------------------------------------------------------------------ *)
(* The operand pass: one walk over the IR the gate already holds.      *)
(* The caller supplies the judge, so this module never invents a       *)
(* second whitelist or error message — it only names destinations for  *)
(* [Exec_policy.validate_shell_ir_paths]'s own [validate_path_value]   *)
(* to judge, the same function that already judges cwd and redirect    *)
(* targets.                                                            *)
(* ------------------------------------------------------------------ *)

let rec judge_destinations ~(judge : string -> (unit, string) result) = function
  | [] -> Ok ()
  | destination :: rest ->
    (match judge destination with
     | Ok () -> judge_destinations ~judge rest
     | Error _ as err -> err)
;;

(* What a shell name has been taken for on the way to a stage. The walk takes
   the file behind a name for one shell: one that runs a first operand as a
   line (ksh 93u+), or one that runs an argument as a command string (sh,
   bash, zsh, dash). A call that can be read both ways does not say which, so
   it is read both ways, and each reading holds the name to what it took it
   for: down the line it follows and inside every text it opens. *)
type taken_for =
  | A_shell_that_runs_a_line
  | A_shell_that_runs_an_argument

(* What a line hands to its last command: nothing, or the words behind its
   operand that the parser has not put in the line. They are none when a
   single literal word was all of them. *)
type handed =
  | Nothing_handed
  | Handed of Masc_exec.Shell_ir.arg Masc_exec.Shell_invocation.words

let judge_operands
    ~(judge : string -> (unit, string) result)
    (ir : Masc_exec.Shell_ir.t)
  : (unit, string) result
  =
  (* [handed] is what an enclosing ksh hands to the last command of [node]:
     the arguments behind an operand it runs as a command line. They are
     values already, so the stage they land on reads them as arguments and
     looks for no substitution inside them. *)
  let rec walk
      ~(names : (Masc_exec.Shell_invocation.shell * taken_for) list)
      ~(effective_cwd : place ref)
      ~(handed : handed)
      (node : Masc_exec.Shell_ir.t)
    : (unit, string) result
    =
    match node with
    | Masc_exec.Shell_ir.Simple written ->
      let handed_words =
        match handed with
        | Nothing_handed -> Masc_exec.Shell_invocation.no_words
        | Handed rest -> rest
      in
      let stage_cwd =
        match written.cwd with
        | Some scope -> ref (enter_from_place !effective_cwd (Masc_exec.Path_scope.raw scope))
        | None -> effective_cwd
      in
      let extras =
        List.concat_map (read_from_place !effective_cwd) (stage_extra_destinations written)
      in
      (match judge_destinations ~judge extras with
       | Error _ as err -> err
       | Ok () ->
         let subst_children =
           List.concat_map
             Masc_exec.Shell_ir.subst_children_of_arg
             (written.Masc_exec.Shell_ir.args @ List.map snd written.Masc_exec.Shell_ir.env)
         in
         (match walk_subshells ~names ~parent_cwd:!stage_cwd subst_children with
          | Error _ as err -> err
          | Ok () ->
            let parent_cwd = !stage_cwd in
            (match shell_reading ~handed:handed_words written with
             | Masc_exec.Shell_invocation.Script { script; shell = _; startup_file = _ }
             | Masc_exec.Shell_invocation.Shell
                 (Masc_exec.Shell_invocation.Command_string script) ->
               walk_text ~names ~parent_cwd script
             | Masc_exec.Shell_invocation.Shell
                 (Masc_exec.Shell_invocation.Command_line { operand; behind }) ->
               walk_line ~names ~parent_cwd operand behind
             | Masc_exec.Shell_invocation.Shell (Masc_exec.Shell_invocation.Command_string_among args) ->
               walk_arguments ~names ~parent_cwd (Masc_exec.Shell_invocation.arguments args)
             (* Two readings, neither inside the other. Which one the file
                runs depends on the shell it is, and the walk takes that to be
                the same wherever its name is called again down the line it
                follows and inside the texts it opens. So a name met for the
                first time is read both ways, and each reading goes on with
                the name taken for the kind of shell that reading needs; a
                name already taken is read that one way. A reading is followed
                to its end, at any depth. What is left out is one name
                standing for two different shells along that way. Calls side
                by side in a list or a pipeline do not take names from each
                other. A text is then read once for each way of taking the
                names in front of it, and the five names can be taken in 2^5
                ways. *)
             | Masc_exec.Shell_invocation.Shell
                 (Masc_exec.Shell_invocation.Command_string_among_or_line
                   { shell; args; operand; behind }) ->
               let as_command_strings names =
                 walk_arguments ~names ~parent_cwd (Masc_exec.Shell_invocation.arguments args)
               in
               let as_a_line names = walk_line ~names ~parent_cwd operand behind in
               (match List.assoc_opt shell names with
                | Some A_shell_that_runs_a_line -> as_a_line names
                | Some A_shell_that_runs_an_argument -> as_command_strings names
                | None ->
                  (match as_command_strings ((shell, A_shell_that_runs_an_argument) :: names) with
                   | Error _ as err -> err
                   | Ok () -> as_a_line ((shell, A_shell_that_runs_a_line) :: names)))
             | Masc_exec.Shell_invocation.Shell Masc_exec.Shell_invocation.No_text -> Ok ()
             | Masc_exec.Shell_invocation.Not_a_shell ->
               let stage =
                 { written with
                   args = written.args @ Masc_exec.Shell_invocation.arguments handed_words
                 }
               in
               let named = argv_stage_destinations stage in
               let destinations =
                 match named with
                 | Destinations ds -> ds
                 (* The words that do name a path are still judged. The box
                    ran the rest unjudged before this module existed. *)
                 | Outside_vocabulary -> literal_stage_destinations stage
               in
               (match
                  judge_destinations ~judge
                    (List.concat_map (read_from_place !stage_cwd) destinations)
                with
                | Error _ as err -> err
                | Ok () ->
                  (if is_cd_stage stage
                   then
                     effective_cwd
                     := (match named with
                         | Destinations [ name ] -> enter_from_place !stage_cwd name
                         | Destinations ([] | _ :: _ :: _) | Outside_vocabulary ->
                           at Not_on_the_line));
                  Ok ()))))
    | Masc_exec.Shell_ir.Pipeline stages ->
      walk_subshells_last ~names ~parent_cwd:!effective_cwd ~handed stages
    | Masc_exec.Shell_ir.Sequence { head; tail } ->
      (match tail with
       | [] -> walk ~names ~effective_cwd ~handed head
       | _ :: _ ->
         let started_in = !effective_cwd in
         (match walk ~names ~effective_cwd ~handed:Nothing_handed head with
          | Error _ as err -> err
          | Ok () -> walk_sequence ~names ~effective_cwd ~started_in ~handed tail))
  (* Each step is read as if the ones in front of it had done what they say.
     Then a step behind [||] does not run. It runs when the step in front of it
     did not succeed, and the shell is then still in [started_in], where that
     step began: [cd a || rm x] removes no [a/x], and [cd a || cd b && rm x]
     removes [a/x] or [b/x]. A step that leaves the folder as it is counts when
     the line goes on behind it with [&&]: [cd a || mkdir a && rm x] removes
     [a/x] or [x]. Behind [;] the first folder is taken alone, because the step
     that stands there is mostly [exit].
     In [cd a && b || c] the [cd] can be the one that failed. [c] is read from
     [a] alone: a judge that followed every folder would have up to twice as
     many of them at each further [cd]. *)
  and walk_sequence ~names ~effective_cwd ~started_in ~handed = function
    | [] -> Ok ()
    | (connector, part) :: rest ->
      let effective_cwd_here =
        match connector with
        | Masc_exec.Shell_ir.Or_if -> ref started_in
        | Masc_exec.Shell_ir.And_if | Masc_exec.Shell_ir.Seq -> effective_cwd
      in
      let started_in = !effective_cwd_here in
      let handed_here =
        match rest with
        | [] -> handed
        | _ :: _ -> Nothing_handed
      in
      (match walk ~names ~effective_cwd:effective_cwd_here ~handed:handed_here part with
       | Ok () ->
         let ended_in = !effective_cwd_here in
         let without_it = !effective_cwd in
         let goes_on_behind_it =
           match rest with
           | (Masc_exec.Shell_ir.And_if, _) :: _ -> true
           | (Masc_exec.Shell_ir.(Or_if | Seq), _) :: _ | [] -> false
         in
         if ended_in <> started_in
            || (goes_on_behind_it && without_it.if_run = without_it.if_left_out)
         then effective_cwd := { without_it with if_run = ended_in.if_run };
         walk_sequence ~names ~effective_cwd ~started_in ~handed rest
       | Error _ as err -> err)
  (* A text is judged from the cwd of the stage that runs it. *)
  and walk_parsed ~names ~parent_cwd ~handed = function
    | Masc_exec.Parsed.Parsed sub_ir ->
      walk ~names ~effective_cwd:(ref parent_cwd) ~handed sub_ir
    | Masc_exec.Parsed.Too_complex _
    | Masc_exec.Parsed.Parse_error _
    | Masc_exec.Parsed.Parse_aborted _ -> Ok ()
  and walk_text ~names ~parent_cwd script =
    walk_parsed ~names
      ~parent_cwd
      ~handed:Nothing_handed
      (Masc_exec_bash_parser.Bash.parse_string script)
  (* [operand "$@"]. The first word behind goes through the parser, which
     settles whether it continues the last command of [operand], starts a
     new one, or is a redirect target; every later word is an argument of
     the command that word landed in. A first word that holds a variable or
     a substitution goes as a word whose text is not known. The parser takes
     it as an argument only and leaves it out of the line, so it is handed
     down with the words behind it; the stage that wrote it has walked what
     it holds, from its own directory. Where it would name the program or a
     redirect target, the line does not parse. When the line does not parse,
     what ksh makes of the words is not known, so [operand] and each word
     behind are judged as texts of their own, as for
     [Command_string_among]. *)
  and walk_line ~names ~parent_cwd operand behind =
    let line, handed =
      match Masc_exec.Shell_invocation.first behind with
      | None -> Masc_exec_bash_parser.Bash.parse_string operand, Nothing_handed
      | Some (first, rest) ->
        let word = word_behind first in
        let rest =
          match word with
          | Masc_exec_bash_parser.Bash.Literal _ -> rest
          | Masc_exec_bash_parser.Bash.Unknown_text -> behind
        in
        ( Masc_exec_bash_parser.Bash.parse_string_then_word operand word
        , Handed rest )
    in
    match line with
    | Masc_exec.Parsed.Parsed _ -> walk_parsed ~names ~parent_cwd ~handed line
    | Masc_exec.Parsed.Too_complex _
    | Masc_exec.Parsed.Parse_error _
    | Masc_exec.Parsed.Parse_aborted _ ->
      (match walk_text ~names ~parent_cwd operand with
       | Ok () ->
         walk_arguments ~names ~parent_cwd (Masc_exec.Shell_invocation.arguments behind)
       | Error _ as err -> err)
  and walk_arguments ~names ~parent_cwd = function
    | [] -> Ok ()
    | arg :: rest ->
      (match
         match Masc_exec.Shell_ir.literal_text arg with
         | Some text -> walk_text ~names ~parent_cwd text
         | None -> Ok ()
       with
       | Ok () -> walk_arguments ~names ~parent_cwd rest
       | Error _ as err -> err)
  and walk_subshells ~names ~parent_cwd stages =
    walk_subshells_last ~names ~parent_cwd ~handed:Nothing_handed stages
  and walk_subshells_last ~names ~parent_cwd ~handed = function
    | [] -> Ok ()
    | stage :: rest ->
      let handed_here =
        match rest with
        | [] -> handed
        | _ :: _ -> Nothing_handed
      in
      (match walk ~names ~effective_cwd:(ref parent_cwd) ~handed:handed_here stage with
       | Ok () -> walk_subshells_last ~names ~parent_cwd ~handed rest
       | Error _ as err -> err)
  in
  walk ~names:[] ~effective_cwd:(ref (at Here)) ~handed:Nothing_handed ir
;;
