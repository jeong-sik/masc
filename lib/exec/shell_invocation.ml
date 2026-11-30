(* HIGH-RISK-UNREVIEWED: see the note at the top of [shell_invocation.mli]. *)

type candidate =
  { command_string : string
  ; command_line : string Lazy.t option
  }

type reading =
  | Not_a_shell
  | Script of
      { shell : string
      ; script : string
      }
  | Unread of
      { shell : string
      ; may_run : candidate list
      }

let shells = [ "sh"; "bash"; "zsh"; "dash"; "ksh" ]
let is_shell_name name = List.exists (String.equal name) shells
let names_a_shell program = is_shell_name (Filename.basename program)

(* Letters under which the shell still runs the command string and nothing
   else: allexport, errexit, noglob (pattern words stay as written; zsh also
   skips its startup files), interactive, login, nounset, verbose, xtrace.
   They change how the script behaves, not which text is the script. Two are
   absent on purpose. Under [s] dash runs the command string and then standard
   input as well. Under [k] an argument of the form NAME=value becomes an
   environment assignment. *)
let plain_letter = function
  | 'a' | 'e' | 'f' | 'i' | 'l' | 'u' | 'v' | 'x' -> true
  | _ -> false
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
  ; takes_name : bool  (** ends in [o]: the next argument is an option name *)
  }

(* [o] is read only as the last letter. In the middle the shells disagree
   about which argument is its name: given [-oc A B], bash and dash take [A]
   as the name and run [B], ksh runs [A], zsh refuses the cluster.
   [c] is read only behind [-]: POSIX has no [+c]. *)
let cluster_of token =
  let length = String.length token in
  let rec letters index command =
    if index = length
    then Some { command; takes_name = false }
    else (
      match token.[index] with
      | 'c' when token.[0] = '-' -> letters (index + 1) true
      | 'o' when index = length - 1 -> Some { command; takes_name = true }
      | letter when plain_letter letter -> letters (index + 1) command
      | _ -> None)
  in
  if length >= 2 then letters 1 false else None
;;

let starts_an_option token = String.length token >= 1 && (token.[0] = '-' || token.[0] = '+')

(* What a shell may run from arguments this module does not read. An argument
   is taken two ways, because which one is the operand is not known here: as
   the command string of a [-c], and as a first operand that names no file.
   ksh 93u+ runs such an operand as a command line with the arguments behind
   it appended as words: [ksh 'echo a' b] prints [a b]. The other shells exit
   with an error there. The last argument has nothing behind it, so its
   command line is its command string.

   A command line is built only for a shell that may run one: ksh, and any
   program written with a directory, which is whatever file sits at that
   path and may be a ksh. A bare sh, bash, zsh or dash exits at such an
   operand, so it contributes only the command-string reading. Together
   the lines of one argument list are as long as the square of its length,
   and most callers read none. *)
let may_run_of ~build_lines args =
  let rec candidates = function
    | [] -> []
    | [ last ] -> [ { command_string = last; command_line = None } ]
    | text :: (_ :: _ as behind) ->
      { command_string = text
      ; command_line =
          (if build_lines
           then Some (lazy (String.concat " " (text :: List.map Filename.quote behind)))
           else None)
      }
      :: candidates behind
  in
  candidates (List.filter_map Fun.id args)
;;

let read ~program args =
  if not (names_a_shell program)
  then Not_a_shell
  else (
    let shell = Filename.basename program in
    let build_lines = not (is_shell_name program && not (String.equal shell "ksh")) in
    let unread () = Unread { shell; may_run = may_run_of ~build_lines args } in
    let operand ~command = function
      | Some script :: _ when command -> Script { shell; script }
      | Some _ :: _ | None :: _ | [] -> unread ()
    in
    let rec options ~command = function
      | [] | None :: _ -> unread ()
      | Some ("--" | "-") :: rest -> operand ~command rest
      | Some token :: rest when standalone_long_flag token -> options ~command rest
      | Some token :: rest when starts_an_option token ->
        (match cluster_of token with
         | None -> unread ()
         | Some cluster ->
           let command = command || cluster.command in
           if not cluster.takes_name
           then options ~command rest
           else (
             match rest with
             | Some name :: rest when named_option name -> options ~command rest
             | Some _ :: _ | None :: _ | [] -> unread ()))
      | Some _ :: _ as rest -> operand ~command rest
    in
    (* A program written with a directory is whatever file sits at that path,
       so its arguments are not read as a shell's. The Gate's argv table takes
       bare program names for the same reason. *)
    if is_shell_name program then options ~command:false args else unread ())
;;

let of_argv = function
  | [] -> Not_a_shell
  | program :: args -> read ~program (List.map Option.some args)
;;
