type command_flag =
  | No_command_flag_from_here
  | A_command_flag_from_here

type 'arg words = ('arg * command_flag) list

type shell =
  | Sh
  | Bash
  | Zsh
  | Dash
  | Ksh

type 'arg text =
  | Command_string of string
  | Command_line of
      { operand : string
      ; behind : 'arg words
      }
  | Command_string_among of 'arg words
  | Command_string_among_or_line of
      { shell : shell
      ; args : 'arg words
      ; operand : string
      ; behind : 'arg words
      }
  | No_text

type 'arg reading =
  | Not_a_shell
  | Script of
      { shell : string
      ; script : string
      ; startup_file : bool
      }
  | Shell of 'arg text

let every_shell = [ Sh; Bash; Zsh; Dash; Ksh ]

let name_of = function
  | Sh -> "sh"
  | Bash -> "bash"
  | Zsh -> "zsh"
  | Dash -> "dash"
  | Ksh -> "ksh"
;;

let shells = List.map name_of every_shell

(* The one place a shell name is compared as a string. *)
let shell_named name =
  List.find_opt (fun shell -> String.equal (name_of shell) name) every_shell
;;

let is_shell_name name = Option.is_some (shell_named name)
let names_a_shell program = is_shell_name (Filename.basename program)

(* Letters under which the shell still runs the command string and nothing
   else: allexport, errexit, noglob (pattern words stay as written; zsh also
   skips its startup files), nounset, verbose, xtrace. They change how the
   script behaves, not which text is the script. Two are absent on purpose.
   Under [s] dash runs the command string and then standard input as well.
   Under [k] an argument of the form NAME=value becomes an environment
   assignment. *)
let plain_letter = function
  | 'a' | 'e' | 'f' | 'u' | 'v' | 'x' -> true
  | _ -> false
;;

(* Interactive and login. The shell runs the command string, and a file of the
   home folder in front of it: [.profile] or [.bash_profile] under [l],
   [.bashrc], [.kshrc] or [.zshrc] under [i]. *)
let startup_letter = function
  | 'i' | 'l' -> true
  | _ -> false
;;

(* zsh reads [.zshenv] with no such letter. Under [f] it does not, which is
   not followed here. *)
let always_reads_a_startup_file = function
  | Zsh -> true
  | Sh | Bash | Dash | Ksh -> false
;;

(* The names of the letters above, and [pipefail], which has no letter. A
   closed list because [-o] takes any option the shell has, and some of them
   change how the words of the script are read. *)
let named_option = function
  | "allexport" | "errexit" | "noglob" | "nounset" | "pipefail" | "verbose" | "xtrace" -> true
  | _ -> false
;;

(* Each takes no value. A shell that does not have the flag exits with a usage
   error before it runs anything. *)
let standalone_long_flag = function
  | "--login" | "--norc" | "--noprofile" | "--posix" -> true
  | _ -> false
;;

type cluster =
  { command : bool  (** carries [c] *)
  ; startup_file : bool  (** carries a {!startup_letter} *)
  ; takes_name : bool  (** ends in [o]: the next argument is an option name *)
  }

(* [o] is read only as the last letter. In the middle the shells disagree
   about which argument is its name: given [-oc A B], bash and dash take [A]
   as the name and run [B], ksh runs [A], zsh refuses the cluster.
   [c] is read only behind [-]: POSIX has no [+c]. *)
let cluster_of token =
  let length = String.length token in
  let rec letters index cluster =
    if index = length
    then Some cluster
    else (
      match token.[index] with
      | 'c' when token.[0] = '-' -> letters (index + 1) { cluster with command = true }
      | 'o' when index = length - 1 -> Some { cluster with takes_name = true }
      | letter when startup_letter letter ->
        letters (index + 1) { cluster with startup_file = true }
      | letter when plain_letter letter -> letters (index + 1) cluster
      | _ -> None)
  in
  if length >= 2
  then letters 1 { command = false; startup_file = false; takes_name = false }
  else None
;;

let starts_an_option token = String.length token >= 1 && (token.[0] = '-' || token.[0] = '+')

(* What the five shells agree on for an argument list: the command string of
   [-c] under the table above, no command string, or an option outside the
   table. Only the first is a [Script]. *)
type agreed =
  | Runs_command_string of
      { script : string
      ; startup_file : bool
      }
  | Runs_no_command_string
  | Outside_the_table

let agreed ~text args =
  let operand ~command ~startup_file = function
    | first :: _ when command ->
      (match text first with
       | Some script -> Runs_command_string { script; startup_file }
       | None -> Runs_no_command_string)
    | _ :: _ | [] -> Runs_no_command_string
  in
  let rec options ~command ~startup_file = function
    | [] -> Runs_no_command_string
    | arg :: rest as all ->
      (match text arg with
       | None -> Outside_the_table
       | Some ("--" | "-") -> operand ~command ~startup_file rest
       | Some token when standalone_long_flag token ->
         let startup_file = startup_file || String.equal token "--login" in
         options ~command ~startup_file rest
       | Some token when starts_an_option token ->
         (match cluster_of token with
          | None -> Outside_the_table
          | Some cluster ->
            let command = command || cluster.command in
            let startup_file = startup_file || cluster.startup_file in
            if not cluster.takes_name
            then options ~command ~startup_file rest
            else (
              match rest with
              | name :: rest ->
                (match text name with
                 | Some name when named_option name -> options ~command ~startup_file rest
                 | Some _ | None -> Outside_the_table)
              | [] -> Outside_the_table))
       | Some _ -> operand ~command ~startup_file all)
  in
  options ~command:false ~startup_file:false args
;;

(* ksh 93u+: the option letters that take a value. A value letter inside a
   cluster takes the rest of the cluster, or the next argument when it is the
   last letter. *)
let ksh93_takes_value = function
  | 'o' | 'R' | 'T' -> true
  | _ -> false
;;

(* What ksh 93u+ runs from its arguments. It runs [-c]'s first operand as a
   command string, reads standard input under [-s], and otherwise runs the
   first operand as [OPERAND "$@"] when that operand names no file. [-c] and
   [-s] count behind [-] only; [--], [-] and [+] end the options. *)
type 'arg ksh93_reading =
  | Ksh_command_string of string
  | Ksh_line of
      { operand : string
      ; behind : 'arg list
      }
  (* A word whose text is not known, at or in front of the first operand,
     may be an option, [-c], the operand, or nothing at all. *)
  | Ksh_unplaced
  | Ksh_no_text

let ksh93 ~text args =
  let operand ~command ~stdin = function
    | [] -> Ksh_no_text
    | first :: behind ->
      (match text first with
       | None -> Ksh_unplaced
       | Some script when command -> Ksh_command_string script
       | Some _ when stdin -> Ksh_no_text
       | Some operand -> Ksh_line { operand; behind })
  in
  let rec options ~command ~stdin = function
    | [] -> Ksh_no_text
    | arg :: rest as all ->
      (match text arg with
       | None -> Ksh_unplaced
       | Some ("--" | "-" | "+") -> operand ~command ~stdin rest
       | Some token when String.starts_with ~prefix:"--" token -> options ~command ~stdin rest
       | Some token when starts_an_option token ->
         let length = String.length token in
         let sets = token.[0] = '-' in
         let rec letters index ~command ~stdin =
           if index = length
           then options ~command ~stdin rest
           else (
             match token.[index] with
             | letter when ksh93_takes_value letter ->
               if index < length - 1
               then options ~command ~stdin rest
               else (
                 match rest with
                 | [] -> Ksh_no_text
                 | _value :: rest -> options ~command ~stdin rest)
             | 'c' when sets -> letters (index + 1) ~command:true ~stdin
             | 's' when sets -> letters (index + 1) ~command ~stdin:true
             | _ -> letters (index + 1) ~command ~stdin)
         in
         letters 1 ~command ~stdin
       | Some _ -> operand ~command ~stdin all)
  in
  options ~command:false ~stdin:false args
;;

(* [-c] is a letter of a cluster behind one [-]; sh, bash, zsh and dash also
   take it behind [+]. An argument whose text is not known may be one. *)
let may_be_command_flag ~text arg =
  match text arg with
  | None -> true
  | Some token ->
    starts_an_option token
    && (not (String.starts_with ~prefix:"--" token))
    && String.contains token 'c'
;;

(* Which shell a name stands for is not known here: [sh] is whichever shell a
   system installs under that name, and a program written with a directory is
   whatever file sits at that path. So a [Script] is claimed for a bare name
   only, and only for what all five shells run, and any other call is read as
   what any of the five may run. Four of them run argument text only as the
   command string of [-c]; ksh 93u+ also runs a first operand as a line.

   The table finds no command string: no shell of the four runs an argument
   as text, so the call is read as ksh reads it.

   An option outside the table stands in front of an argument that may be
   [-c]: a shell of the four may run any one argument as its command string,
   and ksh runs what [ksh93] finds. When that is a line with words behind
   its operand, neither reading holds the other, and both are given, with the
   name the program is called by, so that a caller that takes one name for one
   shell can follow one reading alone under a name it has already taken.
   Every other answer of [ksh93] is a text among the arguments, which
   [Command_string_among] already holds. *)
let as_ksh93_reads ~args = function
  | Ksh_command_string script -> Command_string script
  | Ksh_line { operand; behind } -> Command_line { operand; behind }
  | Ksh_unplaced -> Command_string_among args
  | Ksh_no_text -> No_text
;;

let no_words = []
let arguments words = List.map fst words

let first = function
  | [] -> None
  | (arg, _) :: behind -> Some (arg, behind)
;;

(* [written] in front of [handed]. Each place holds whether the argument
   there, or one behind it, may be [-c]: its own answer, or else the answer of
   the place behind it. [handed] has its answers already, so the text of a
   handed argument is not read again however many shells it passes. *)
let in_front ~text written handed =
  List.fold_left
    (fun behind arg ->
       let from_here =
         if may_be_command_flag ~text arg
         then A_command_flag_from_here
         else (
           match behind with
           | [] -> No_command_flag_from_here
           | (_, from_behind) :: _ -> from_behind)
       in
       (arg, from_here) :: behind)
    handed
    (List.rev written)
;;

let read ~program ~text ~handed written =
  match shell_named (Filename.basename program) with
  | None -> Not_a_shell
  | Some shell ->
    let args = in_front ~text written handed in
    let text (arg, _) = text arg in
    let bare = is_shell_name program in
    (match agreed ~text args, shell with
     | Runs_command_string { script; startup_file }, (Sh | Bash | Zsh | Dash | Ksh) when bare ->
       Script
         { shell = name_of shell
         ; script
         ; startup_file = startup_file || always_reads_a_startup_file shell
         }
     | Runs_command_string { script; startup_file = _ }, (Sh | Bash | Zsh | Dash) ->
       Shell (Command_string script)
     | Runs_command_string _, Ksh | Runs_no_command_string, (Sh | Bash | Zsh | Dash | Ksh) ->
       Shell (as_ksh93_reads ~args (ksh93 ~text args))
     | Outside_the_table, (Sh | Bash | Zsh | Dash | Ksh) ->
       (match args with
        | [] | (_, No_command_flag_from_here) :: _ ->
          Shell (as_ksh93_reads ~args (ksh93 ~text args))
        | (_, A_command_flag_from_here) :: _ ->
          (match ksh93 ~text args with
           | Ksh_line { operand; behind = _ :: _ as behind } ->
             Shell (Command_string_among_or_line { shell; args; operand; behind })
           | Ksh_line { operand = _; behind = [] }
           | Ksh_command_string _ | Ksh_unplaced | Ksh_no_text ->
             Shell (Command_string_among args))))
;;

let of_argv = function
  | [] -> Not_a_shell
  | program :: args -> read ~program ~text:Option.some ~handed:no_words args
;;
