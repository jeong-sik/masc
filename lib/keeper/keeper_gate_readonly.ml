(** Pure static observation classification for the external-effect Gate.

    A missing static proof sends the request to the existing boxed execution
    or configured Judge path. Git diff-family commands may run configured
    helpers or write an output file, and a global configuration override can
    change the effect of an otherwise observational command. Their reasons
    remain typed through argv, Shell IR and the request projection.

    This bounded Git correction retains the established policy for other
    commands; it is not a complete effect proof for every Unix/Git option. *)

type git_command =
  | Status | Diff | Log | Show | Grep | Reflog | Whatchanged | Blame | Annotate
  | Describe | Merge_base | Cherry | Ls_files | Ls_tree | Name_rev | Branch | Tag
[@@deriving enumerate]

type prior_judgment_command =
  | File
  | Uniq
  | Git_ls_remote
  | Git_cat_file
  | Git_rev_list
  | Git_shortlog

type observation_reason =
  | Git_configuration_override
  | Git_command_requires_execution of git_command
  | Unproven_request

type classification =
  | Static_observation
  | Needs_observation of observation_reason
  | Needs_judgment of prior_judgment_command

let git_command_name = function
  | Status -> "status"
  | Diff -> "diff"
  | Log -> "log"
  | Show -> "show"
  | Grep -> "grep"
  | Reflog -> "reflog"
  | Whatchanged -> "whatchanged"
  | Blame -> "blame"
  | Annotate -> "annotate"
  | Describe -> "describe"
  | Merge_base -> "merge-base"
  | Cherry -> "cherry"
  | Ls_files -> "ls-files"
  | Ls_tree -> "ls-tree"
  | Name_rev -> "name-rev"
  | Branch -> "branch"
  | Tag -> "tag"
;;

let prior_judgment_command_name = function
  | File -> "file"
  | Uniq -> "uniq"
  | Git_ls_remote -> "git ls-remote"
  | Git_cat_file -> "git cat-file"
  | Git_rev_list -> "git rev-list"
  | Git_shortlog -> "git shortlog"
;;

let classification_to_yojson = function
  | Static_observation -> `Assoc [ "kind", `String "static_observation" ]
  | Needs_judgment command ->
    `Assoc
      [ "kind", `String "needs_judgment"
      ; "reason", `Assoc
          [ "kind", `String "effect_capable_command"
          ; "command", `String (prior_judgment_command_name command) ]
      ]
  | Needs_observation reason ->
    let reason_fields =
      match reason with
      | Git_configuration_override -> [ "kind", `String "git_configuration_override" ]
      | Git_command_requires_execution command ->
        [ "kind", `String "git_command_requires_execution"
        ; "command", `String (git_command_name command)
        ]
      | Unproven_request -> [ "kind", `String "unproven_request" ]
    in
    `Assoc
      [ "kind", `String "needs_observation"
      ; "reason", `Assoc reason_fields
      ]
;;

let static_if proven =
  if proven then Static_observation else Needs_observation Unproven_request
;;

(* ── Command tables ──────────────────────────────────────────────────── *)

(* Observation-only: the only outputs of each command are stdout, stderr and
   its exit status, whether these words are executed as they stand or a shell
   runs them. Commands that acquire a write or exec mode through a flag are not
   listed here; they are guarded case by case in [classify_argv].
   A bare name is required: an argv[0] carrying a path (e.g. "/bin/rm")
   matches no entry and falls through. *)
let observation_commands =
  [ "ls"; "cat"; "head"; "tail"; "wc"; "pwd"; "echo"
  ; "stat"; "du"; "df"; "whoami"; "uname"; "printenv"
  ; "which"; "basename"; "dirname"; "realpath"; "readlink"
  ; "md5sum"; "sha1sum"; "sha256sum"; "sha512sum"
  ; "cmp"; "column"; "nl"; "tac"; "cut"; "tr"; "grep"
    (* Added 2026-09-05 from two days of judged requests: [true] closes a
       [read || true] line (6), [base64] decodes or encodes what it is given
       (4), [jq] has no builtin that writes a file (2), [id] and [uptime]
       print (1 each). None takes an argument that writes. *)
  ; "true"; "false"; "base64"; "jq"; "id"; "uptime"
  ]

(* git-status may execute the repository-configured core.fsmonitor hook.
   git-diff/git-log document --output and external helpers. git-grep may
   invoke a pager; reflog includes write/delete/expire actions. Whatchanged
   shares log's machinery, and builtin/blame.c enables textconv for both
   blame and annotate. git-ls-remote can invoke an upload-pack program supplied
   by argv or repository configuration, and git-cat-file --filters can invoke
   a repository-configured smudge filter. git-rev-list and git-shortlog accept
   --output and can write a file. Absence of a flag on this argv proves none
   of the repository-configured effects absent.
   Sources: git-scm.com/docs/{git-config,git-diff,git-log,git-grep,git-reflog,git-whatchanged};
   github.com/git/git/blob/v2.50.1/builtin/blame.c (allow_textconv). *)
let git_command_requiring_execution s = List.find_opt (fun v -> String.equal (git_command_name v) s) all_of_git_command
;;

(* gh subcommands that only read, keyed by their family. A family is listed
   with the exact verbs that read; every other verb of that family — and every
   family not listed — falls through to the judge. [pr checkout] and [repo
   clone] write the working tree, [pr merge]/[create]/[comment] write on
   GitHub, and [auth login] writes credentials, so none of them appear.

   The network read itself is not what the judge is for: the [web_fetch]
   capability is admitted here. What the judge answers is whether an effect
   lands. This correction does not change the existing gh policy.

   Without [-R], gh finds the repository through git, and through [ssh -G] for
   a remote written as [git@github.com:...]. The home configuration of ssh can
   have it run a program then ([Match exec]). Like git's [trace2.*], that is
   not looked for. *)
(** The gh verbs that only read, keyed by family. Closed on purpose: a verb
    that is not listed goes to the judge, and admitting one is a reviewed
    change here rather than a configuration knob. *)
let gh_read_verbs_by_family =
  [ "pr", [ "list"; "view"; "diff"; "checks"; "status" ]
  ; "issue", [ "list"; "view"; "status" ]
  ; "run", [ "list"; "view" ]
  ; "repo", [ "view"; "list" ]
  ; "release", [ "list"; "view" ]
  ; "workflow", [ "list"; "view" ]
  ; "label", [ "list" ]
  ; "cache", [ "list" ]
  ; "gist", [ "list"; "view" ]
  ; "search", [ "prs"; "issues"; "repos"; "code"; "commits" ]
  ; "auth", [ "status" ]
  ]

(* [--web] leaves the guest: it opens a browser on the host. Catch [--web=*]
   and clustered short flags carrying [-w] as well. *)
let gh_flag_leaves_the_guest flag =
  String.equal flag "--web"
  || String.starts_with ~prefix:"--web=" flag
  || (String.length flag >= 2
      && flag.[0] = '-'
      && flag.[1] <> '-'
      && String.contains flag 'w')
;;

(* gh sends its request to the host that an address, [HOST/OWNER/REPO] or
   [git@HOST:OWNER/REPO] names, also when the word is attached to an option.
   What a read of another host reaches is for the judge. gh takes no host with
   a blank in it, which leaves out a jq program such as [.name // "none"]. *)
let may_name_another_host word =
  match String.split_on_char '/' word with
  | in_front :: _ :: _ :: _ ->
    (not (String.contains in_front ' '))
    && not (String.starts_with ~prefix:"https://github.com/" word)
  | [] | [ _ ] | [ _; _ ] -> String_util.contains_substring word "git@"
;;

(* [gh api] is a GET only while nothing on the line makes it anything else.
   A field flag alone flips the method to POST, which is why they are refused
   here rather than only the explicit method flags.

   This includes [graphql] subcommands carrying a query via [-f]/[--field]:
   measured 2026-09-05, `gh api graphql -f query={ viewer { login } }` was
   deferred to the judge and, once approved, exited 0 with pure read data
   ({"viewer":{"login":…}}, 779ms) — the read itself is real. Deciding
   read-ness from the query text would mean parsing GraphQL (queries and
   mutations share one POST endpoint), which is a string classifier over an
   open language and exactly what this table refuses to become. A field flag
   therefore stays a write-shaped request and keeps its judge turn, whatever
   the query says. *)
(* Parse only the API options whose semantics are known to be reads.
   [--hostname] is none of them: it chooses the host. Short options may cluster
   ([-ifquery=...] means [-i -f query=...]); a value-taking option consumes the
   rest of its token, not more option letters. *)
type gh_api_option = Api_switch | Api_value | Api_unclassified

let gh_api_long_option = function
  | "--include" | "--paginate" | "--silent" | "--slurp" | "--verbose"
  | "--help" -> Api_switch
  | "--cache" | "--header" | "--jq" | "--preview" | "--template" -> Api_value
  | _ -> Api_unclassified
;;

let gh_api_short_option = function
  | 'i' -> Api_switch
  | 'H' | 'q' | 'p' | 't' -> Api_value
  | _ -> Api_unclassified
;;

(* A path is asked of GitHub, and a whole address as it stands. gh decides that
   after it has filled in [{owner}] and [:repo] from the remote of the checkout,
   so what stands in front of the first slash or question mark must be plain
   text. Behind one of the two no host can begin: gh sends no request for
   [x?y=http://ghe.example/x]. *)
let gh_api_endpoint_is_a_path word =
  let rec plain_from index =
    index = String.length word
    ||
    match word.[index] with
    | '/' | '?' -> true
    | ':' | '{' -> false
    | _ -> plain_from (index + 1)
  in
  plain_from 0
;;

let gh_api_argv_is_read argv =
  let rec parse ~endpoint = function
    | [] -> endpoint
    | "--" :: [ word ] -> (not endpoint) && gh_api_endpoint_is_a_path word
    | "--" :: _ -> false
    | token :: rest when String.starts_with ~prefix:"--" token ->
      let name, attached =
        match String.index_opt token '=' with
        | None -> token, false
        | Some index -> String.sub token 0 index, true
      in
      (match gh_api_long_option name with
       | Api_switch -> parse ~endpoint rest
       | Api_value when attached -> parse ~endpoint rest
       | Api_value -> consume_value ~endpoint rest
       | Api_unclassified -> false)
    | token :: rest when String.length token > 1 && token.[0] = '-' ->
      short ~endpoint token 1 rest
    | word :: rest ->
      (not endpoint) && gh_api_endpoint_is_a_path word && parse ~endpoint:true rest
  and consume_value ~endpoint = function
    | [] -> false
    | _ :: rest -> parse ~endpoint rest
  and short ~endpoint token index rest =
    if index = String.length token then parse ~endpoint rest
    else
      match gh_api_short_option token.[index] with
      | Api_switch -> short ~endpoint token (index + 1) rest
      | Api_value ->
        if index + 1 < String.length token then parse ~endpoint rest
        else consume_value ~endpoint rest
      | Api_unclassified -> false
  in
  parse ~endpoint:false argv
;;

let gh_argv_is_read argv =
  match argv with
  | [] -> false
  | "api" :: rest ->
    gh_api_argv_is_read rest
  | family :: verb :: rest -> (
    match List.assoc_opt family gh_read_verbs_by_family with
    | None -> false
    | Some verbs ->
      List.mem verb verbs
      && (not (List.exists gh_flag_leaves_the_guest rest))
      (* The words of a search are its query. It asks the host gh is signed
         in to. *)
      && (String.equal family "search" || not (List.exists may_name_another_host rest)))
  | [ _ ] -> false
;;

(* git global options that consume the next argv slot before the
   subcommand. *)
let git_global_flag_with_value = [ "-C"; "--git-dir"; "--work-tree" ]

let git_global_standalone =
  [ "--no-pager"; "--no-optional-locks"; "--literal-pathspecs"; "--no-replace-objects" ]
;;

(* ── Guard predicates ────────────────────────────────────────────────── *)

let find_flag_writes_or_execs flag =
  String.equal flag "-delete"
  || String.equal flag "-fls"
  || String.starts_with ~prefix:"-exec" flag
  || String.starts_with ~prefix:"-ok" flag
  || String.starts_with ~prefix:"-fprint" flag
;;

(* [sed] is deliberately not fast-pathed. Its write ([w]/[W]) and execute
   ([e]) verbs live in the script argument, not in a flag, so no flag
   denylist can prove a [sed] invocation observation-only -- [sed 's/a/b/e' f]
   runs a shell and [sed 'w /path' f] writes a file, both with no [-i]. It
   falls through to the configured judge like any unclassified command. *)

let writes_to_file flag =
  String.equal flag "-o" || String.starts_with ~prefix:"--output" flag
;;

let base64_writes_to_file flag =
  writes_to_file flag
  || (String.length flag >= 2
      && flag.[0] = '-'
      && flag.[1] <> '-'
      && String.contains flag 'o')
;;

(* A shell runs a [printf] of its own, and some options and conversions do more
   with their argument than print it. A format of plain text and [%s] only
   prints. ksh reads escapes before conversions, so an escape has to be one of
   the four that name no character code. The format is the text the command
   receives: {!printf_format_is_on_the_line} says whether the line shows it. *)
let printf_format_only_prints format =
  let rec text = function
    | [] -> true
    | '\\' :: ('n' | 't' | 'r' | '\\') :: rest -> text rest
    | '\\' :: _ -> false
    | '%' :: '%' :: rest -> text rest
    | '%' :: '-' :: rest | '%' :: rest -> width rest
    | _ :: rest -> text rest
  and width = function
    | '0' .. '9' :: rest -> width rest
    | '.' :: rest -> precision rest
    | 's' :: rest -> text rest
    | [] | _ :: _ -> false
  and precision = function
    | '0' .. '9' :: rest -> precision rest
    | 's' :: rest -> text rest
    | [] | _ :: _ -> false
  in
  match List.of_seq (String.to_seq format) with
  | '-' :: _ -> false
  | characters -> text characters
;;

(* ── argv classification ─────────────────────────────────────────────── *)

(* Decode a long-option token at '=' before comparing its exact name.
   This is Git's --config-env=<name>=<envvar> syntax, not a substring search
   over a command or the configuration value. Unknown option spellings stay
   unproven. In particular, Git does not accept global -cVALUE. *)
let option_name token =
  match String.index_opt token '=' with
  | None -> token
  | Some index -> String.sub token 0 index
;;

(* The options of [date] that choose what is printed, spelled out. A shortened
   long option, an option that is not listed and an operand other than
   [+FORMAT] stay unproven. Short options may stand in one word, where what
   follows [-I], [-d], [-f] or [-r] is its value. *)
let rec date_only_prints = function
  | [] -> true
  | word :: rest when String.starts_with ~prefix:"--" word ->
    let name = option_name word in
    (match name with
     | "--utc" | "--universal" | "--rfc-email" | "--iso-8601" | "--debug" | "--resolution"
     | "--help" | "--version" -> date_only_prints rest
     | "--date" | "--file" | "--reference" | "--rfc-3339" ->
       if String.equal name word then date_prints_after_value rest else date_only_prints rest
     | _ -> false)
  | word :: rest when String.length word > 1 && word.[0] = '-' -> date_short_only_prints word 1 rest
  | word :: rest -> String.starts_with ~prefix:"+" word && date_only_prints rest

and date_prints_after_value = function
  | [] -> false
  | _value :: rest -> date_only_prints rest

and date_short_only_prints word index rest =
  if index = String.length word then date_only_prints rest
  else
    match word.[index] with
    | 'u' | 'R' -> date_short_only_prints word (index + 1) rest
    | 'I' -> date_only_prints rest
    | 'd' | 'f' | 'r' ->
      if index + 1 = String.length word then date_prints_after_value rest else date_only_prints rest
    | _ -> false
;;

(* The options of [hostname] that print a name or an address. *)
let hostname_option_only_prints = function
  | "--alias" | "--all-fqdns" | "--all-ip-addresses" | "--domain" | "--fqdn" | "--long"
  | "--ip-address" | "--short" | "--yp" | "--nis" | "--help" | "--version" -> true
  | word ->
    String.length word > 1
    && word.[0] = '-'
    && String.for_all
         (function
           | 'a' | 'A' | 'd' | 'f' | 'i' | 'I' | 's' | 'y' | 'h' | 'V' -> true
           | _ -> false)
         (String.sub word 1 (String.length word - 1))
;;

(* Only a known literal subcommand is enough to require prior judgment. Walk
   the supported global options without interpreting their values as verbs. *)
let rec git_prior_judgment_command = function
  | "-c" :: _value :: rest -> git_prior_judgment_command rest
  | "--config-env" :: _value :: rest -> git_prior_judgment_command rest
  | flag :: rest when String.equal (option_name flag) "--config-env" ->
    git_prior_judgment_command rest
  | flag :: rest
    when List.mem (option_name flag) [ "--git-dir"; "--work-tree"; "--namespace"; "--exec-path" ]
         && not (String.equal flag (option_name flag)) ->
    git_prior_judgment_command rest
  | flag :: _value :: rest when List.mem flag git_global_flag_with_value ->
    git_prior_judgment_command rest
  | flag :: rest when List.mem flag git_global_standalone ->
    git_prior_judgment_command rest
  | ("--bare" | "--no-lazy-fetch" | "--no-advice" | "--paginate" | "-p" | "-P") :: rest ->
    git_prior_judgment_command rest
  | "ls-remote" :: _ -> Some Git_ls_remote
  | "cat-file" :: _ -> Some Git_cat_file
  | "rev-list" :: _ -> Some Git_rev_list
  | "shortlog" :: _ -> Some Git_shortlog
  | [] | _ :: _ -> None
;;

(* From this many hexadecimal digits on, git takes a word for the beginning of
   an object's id. *)
let fewest_id_digits = 4

(* A plain branch, tag or remote-branch name: not a revision expression, not a
   commit id. *)
let names_a_ref word =
  let may_begin_an_id text =
    String.length text >= fewest_id_digits
    && String.for_all
         (function
           | '0' .. '9' | 'a' .. 'f' | 'A' .. 'F' -> true
           | _ -> false)
         text
  in
  let last = List.fold_left (fun _ part -> part) "" (String.split_on_char '-' word) in
  String.length word > 0
  && word.[0] <> '-'
  && String.for_all
       (function
         | 'A' .. 'Z' | 'a' .. 'z' | '0' .. '9' | '_' | '-' | '.' | '/' -> true
         | _ -> false)
       word
  && not (String_util.contains_substring word "..")
  && not (may_begin_an_id word)
  && not
       (String.starts_with ~prefix:"g" last
        && may_begin_an_id (String.sub last 1 (String.length last - 1)))
;;

(* The git reads answered at once: what the refs and the configuration say.
   Every other form is answered like [git status]. *)
let git_reads_refs_only subcommand arguments =
  match subcommand, arguments with
  | "branch", [ "--show-current" ] | "remote", ([] | [ "-v" ] | [ "--verbose" ]) -> true
  | "rev-parse", arguments ->
    List.for_all
      (fun word ->
        match option_name word with
        | "--short" | "--abbrev-ref" | "--symbolic-full-name"
        | "--verify" | "--quiet" | "-q"
        | "--show-toplevel" | "--show-prefix" | "--show-cdup"
        | "--git-dir" | "--absolute-git-dir" | "--git-common-dir" | "--path-format"
        | "--is-inside-work-tree" | "--is-inside-git-dir" | "--is-bare-repository" -> true
        | _ -> names_a_ref word)
      arguments
  | _ -> false
;;

let classify_git_argv argv =
  let rec globals = function
    | "-c" :: _ -> Needs_observation Git_configuration_override
    | flag :: _ when String.equal (option_name flag) "--config-env" ->
      Needs_observation Git_configuration_override
    | flag :: rest when List.mem flag git_global_flag_with_value ->
      (match rest with
       | [] -> Needs_observation Unproven_request
       | _value :: tail -> globals tail)
    | flag :: rest when List.mem flag git_global_standalone -> globals rest
    | sub :: rest when git_reads_refs_only sub rest -> Static_observation
    | sub :: _ ->
      (match git_command_requiring_execution sub with
       | Some command -> Needs_observation (Git_command_requires_execution command)
       | None -> Needs_observation Unproven_request)
    | [] -> Needs_observation Unproven_request
  in
  globals argv
;;

(* rg and sort keep the ordinary execution-observation path. The commands
   below require judgment before observation: an applied Observe box can
   return a nonzero payload result without proof of a denied effect, so it
   cannot safely be replayed after judgment. *)
let classify_argv argv =
  (* A NUL in an argv element is not expressible at the exec boundary; a
     request carrying one has no static proof and takes the judge path. *)
  if List.exists (fun element -> String.contains element '\000') argv
  then Needs_observation Unproven_request
  else match argv with
  | [] | "" :: _ -> Needs_observation Unproven_request
  | "file" :: _ -> Needs_judgment File
  | "uniq" :: _ -> Needs_judgment Uniq
  | "git" :: rest ->
    (match git_prior_judgment_command rest with
     | Some command -> Needs_judgment command
     | None -> classify_git_argv rest)
  | command :: rest ->
    let rejected predicate = List.exists predicate rest in
    static_if
      (match command with
       | "env" -> rest = [] (* [env CMD …] executes CMD; only bare [env] prints. *)
       | "find" -> not (rejected find_flag_writes_or_execs)
       | "diff" -> not (rejected writes_to_file)
       | "base64" -> not (rejected base64_writes_to_file)
       | "date" -> date_only_prints rest
       | "printf" ->
         (match rest with
          | format :: _ -> printf_format_only_prints format
          | [] -> false)
       | "hostname" -> List.for_all hostname_option_only_prints rest
       | "gh" -> gh_argv_is_read rest
       | command -> List.mem command observation_commands)
;;

(* ── Script classification through the shell IR ────────────────────── *)

module Shell_gate = Masc_exec_command_gate.Shell_command_gate
module Ir = Masc_exec.Shell_ir

(* A script is classified on the IR the same bash-subset parser gives the
   dispatcher, never on the text. The parser resolves what the shell would
   resolve before any program runs — quotes, word boundaries (space and tab
   alike), connectors, pipes, redirects — and names what it cannot decide:
   a glob, a variable, a substitution, a subshell, a heredoc. Each of those
   is a place where the argv a command receives depends on the guest at run
   time, so each keeps the judge. Everything the IR does show is judged by
   the same closed tables as a real argv. *)

(* The text of a word is [Ir.literal_text]'s: the path judgment reads the
   same one, so the two cannot take different texts for one word. *)
let literal_of_arg = Ir.literal_text

(* The name of a folder may hold a conversion: in a folder [%n],
   [printf ~+ PATH] sets [PATH] in bash. *)
let printf_format_is_on_the_line = function
  | format :: _ -> not (Ir.may_hold_a_home format)
  | [] -> true
;;

let rec literals_of_args = function
  | [] -> Some []
  | arg :: rest ->
    (match literal_of_arg arg, literals_of_args rest with
     | Some text, Some texts -> Some (text :: texts)
     | None, _ | _, None -> None)
;;

let rec literal_prefix_of_args = function
  | [] -> []
  | arg :: rest ->
    (match literal_of_arg arg with
     | Some text -> text :: literal_prefix_of_args rest
     | None -> [])
;;

(* A redirect is observation when nothing lands on a file: an fd joined to
   another fd (2>&1), a file read as stdin, or bytes discarded into the
   sink. A write or append to any other target is a filesystem effect. *)
let redirect_is_observation = function
  | Masc_exec.Redirect_scope.Fd_to_fd _ -> true
  | Masc_exec.Redirect_scope.File { mode = Masc_exec.Redirect_scope.Read; _ } -> true
  | Masc_exec.Redirect_scope.File
      { mode = Masc_exec.Redirect_scope.Write | Masc_exec.Redirect_scope.Append
      ; target
      ; _
      } ->
    Masc_exec.Path_scope.is_discard_sink (Masc_exec.Redirect_scope.target_as_written target)
  | Masc_exec.Redirect_scope.Literal _ -> false
;;

(* [cd] is the shell's own step: it moves the directory of the shell that
   runs the rest of the line and of nothing else, so a line that changes
   directory before observing is still an observation. *)
let shell_directory_step = "cd"

(* Environment assignments a simple command may carry without changing what
   it does. The IR already separates them from argv into [simple.Ir.env],
   so the question is only which names are inert. [NO_COLOR=1 gh pr list]
   used to lose its observation fast path to a judge turn that inspected
   nothing the assignment could change.

   Stripping is sound only for names on a closed list. Arbitrary names are
   not inert: PATH=. swaps interpreter lookup; LD_PRELOAD injects code;
   BASH_ENV/ENV run shell startup scripts; GIT_EXTERNAL_DIFF makes a
   [git diff] exec a chosen program; GIT_CONFIG_COUNT with
   GIT_CONFIG_KEY_n/VALUE_n injects arbitrary config (core.pager exec);
   GIT_INDEX_FILE redirects the stat cache [git status] refreshes;
   PAGER/GH_PAGER spawn a process; GIT_SSH_COMMAND swaps the transport. A
   denylist of known-bad names would enumerate an open world; the
   uncertain-goes-to-judge rule this module follows asks instead for a
   closed set of names whose effect is confined to output formatting. *)
let inert_env_assignment_names =
  [ "NO_COLOR"; "CLICOLOR"; "CLICOLOR_FORCE"; "TERM"; "TZ"; "LANG"; "LC_ALL" ]
;;

(* [true] when every assignment the command carries is inert. The names are
   on the closed list above, and [TZ] additionally requires a value that is
   not a tzfile reference: glibc treats a value starting with [:] (or any
   value containing [/]) as a path to open and parse as a timezone file,
   which turns [TZ=:/etc/passwd git log] into a file-existence oracle. A
   bare zone name ([UTC], [Asia/Seoul] is POSIX form, but a value with [/]
   could also be a path) — so the guard is: reject [:] prefix and [/]. The
   shell puts a home folder, which is a path, in place of a [~], and no zone
   name holds one. *)
let env_assignment_inert (name : string) (value : string) : bool =
  match name with
  | "TZ" ->
    (* Zone abbreviations like [UTC] or [EST5EDT] are inert; anything that
       could name a file is not. *)
    not (String.length value > 0 && value.[0] = ':')
    && not (String.contains value '/')
    && not (String.contains value '~')
  | name -> List.mem name inert_env_assignment_names
;;

(* [true] when every assignment the command carries is inert — the names
   are on the closed list above, whatever their values, except [TZ] whose
   value must not be a tzfile reference (see [env_assignment_inert]). *)
let env_assignments_inert (env : (string * Ir.arg) list) : bool =
  List.for_all
    (fun (name, value) ->
      match Ir.literal_text value with
      | Some value -> env_assignment_inert name value
      (* An unevaluated substitution is not inert; [classify_simple]
         classifies the child stages it carries. *)
      | None -> false)
    env
;;

(* Prior judgment takes priority over an earlier unproven stage because the
   whole script is admitted and dispatched as one request. Otherwise retain
   the first missing static proof in the original stage order. *)
let choose_classification classifications =
  let rec choose first_unproven = function
    | [] -> Option.value first_unproven ~default:Static_observation
    | (Needs_judgment _ as classification) :: _ -> classification
    | (Needs_observation _ as classification) :: rest ->
      let first_unproven = match first_unproven with
        | Some _ -> first_unproven
        | None -> Some classification
      in
      choose first_unproven rest
    | Static_observation :: rest -> choose first_unproven rest
  in
  choose None classifications
;;

let rec classify_simple (simple : Ir.simple) =
  let children =
    List.concat_map Ir.subst_children_of_arg
      (simple.Ir.args @ List.map snd simple.Ir.env)
  in
  let bin = Masc_exec.Exec_program.to_string simple.Ir.bin in
  let prefix_classification = classify_argv (bin :: literal_prefix_of_args simple.Ir.args) in
  let self =
    match prefix_classification with
    | Needs_judgment _ as classification -> classification
    | Static_observation | Needs_observation _ ->
      if children <> []
         || not (env_assignments_inert simple.Ir.env)
         || not (List.for_all redirect_is_observation simple.Ir.redirects)
      then Needs_observation Unproven_request
      else
        match literals_of_args simple.Ir.args with
        | None -> Needs_observation Unproven_request
        | Some args ->
          if String.equal bin shell_directory_step then Static_observation
          else if String.equal bin "printf"
                  && not (printf_format_is_on_the_line simple.Ir.args)
          then Needs_observation Unproven_request
          else classify_argv (bin :: args)
  in
  choose_classification (List.map classify_ir children @ [ self ])

and classify_ir = function
  | Ir.Simple simple -> classify_simple simple
  | Ir.Pipeline [] -> Needs_observation Unproven_request
  | Ir.Pipeline stages -> classify_stages stages
  | Ir.Sequence { head; tail } -> classify_stages (head :: List.map snd tail)
and classify_stages stages =
  choose_classification (List.map classify_ir stages)
;;

(* The dispatcher's own syntax policy: pipes and redirects are representable,
   and the tables above decide what each stage may do with them. The sandbox
   context is evidence only inside the parser; the sandbox decision for this
   request is the typed [sandbox_profile] the caller checks. [decide_raw]
   writes no log line, so classifying here leaves no trace of a dispatch
   that did not happen. *)
let classify_script script =
  match
    Shell_gate.decide_raw
      ~text:script
      ~syntax_policy:{ Shell_gate.redirect_allowed = true; allow_pipes = true }
      ~sandbox:Shell_gate.host_sandbox
  with
  | Shell_gate.Allow { Shell_gate.ast; _ } -> classify_ir ast
  | Shell_gate.Reject _ | Shell_gate.Cannot_parse _ | Shell_gate.Too_complex _ ->
    Needs_observation Unproven_request
;;

(* A shell that runs a file of the home folder in front of the script runs
   more than the script: the Keeper writes that folder. What the script itself
   says still counts, so a command that needs judgment keeps its judge. *)
let classify_costume { Keeper_tooling.Shell_costume.script; startup_file; shell = _ } =
  let script = classify_script script in
  if startup_file
  then choose_classification [ script; Needs_observation Unproven_request ]
  else script
;;

(* The parsed command is what the dispatcher runs. A simple command wearing a
   shell costume ([sh -c script], a [command] field) is classified as the
   script it is. *)
let classify_command_ir = function
  | Ir.Simple simple as ir ->
    (match
       if List.concat_map Ir.subst_children_of_arg
            (simple.Ir.args @ List.map snd simple.Ir.env) = []
          && env_assignments_inert simple.Ir.env
          && List.for_all redirect_is_observation simple.Ir.redirects
       then literals_of_args simple.Ir.args
       else None
     with
     | Some args ->
       let argv = Masc_exec.Exec_program.to_string simple.Ir.bin :: args in
       (match Keeper_tooling.Shell_costume.of_argv argv with
        | Some costume -> classify_costume costume
        | None -> classify_ir ir)
     | None -> classify_ir ir)
  | (Ir.Pipeline _ | Ir.Sequence _) as ir -> classify_ir ir
;;

(* ── network_read ────────────────────────────────────────────────────── *)

(* [network_read] with a capability in this set is observation-only in the
   same deterministic sense as the argv table: it runs in the server
   process and its only output is the response payload — no filesystem,
   no exec.

   [web_search] hands the query to a configured search provider; there is
   no caller-chosen address at all.

   [web_fetch] takes a caller-chosen URL, and the one question that matters
   for it — which address the host process reaches — is answered before a
   byte leaves the process: [Tool_misc_web_fetch] refuses loopback,
   link-local, private-network, unspecified, and localhost destinations on
   the initial URL and on every redirect hop. That check reads the URL
   literally, and a judge handed the same string reads it the same way;
   neither resolves DNS. So the judge could not refuse an address the fetch
   admits, and in practice never did: 2026-09-01..02 the Gate judged 319
   network_read requests, approved 319, denied 0, and each fetch waited a
   median 173 s (p90 447 s) between request and replay for the 98 measured
   after the 09-02 restart. Closed on purpose, like the command tables
   above. *)
let observation_network_capabilities = [ "web_search"; "web_fetch" ]

let network_capability_of_gate_input input =
  match input with
  | `Assoc fields ->
    (match List.assoc_opt "capability" fields with
     | Some (`String value) when value <> "" -> Some value
     | _ -> None)
  | _ -> None
;;

(* A missing/remote profile cannot turn a static command into an unboxed
   observation request. A command-specific reason still survives that
   profile check, so execution records can say why Git needed the box.

   The sandbox labels in [input], including the network mode, are for the
   judge and for matching an approval. They prove no isolation, and mounted
   files are written whatever they say, so they are not read here. *)
let classify_request ~shell_ir ~operation ~sandbox_profile ~input =
  match Keeper_gate_types.replayable_operation operation with
  | Some Keeper_gate_types.Replay_execute ->
    let command_classification =
      match shell_ir with
      | Some ir -> classify_command_ir ir
      | None -> Needs_observation Unproven_request
    in
    (match command_classification with
     | (Needs_observation _ | Needs_judgment _) as classification -> classification
     | Static_observation ->
       static_if
         (match sandbox_profile with
          | Some profile -> Keeper_types_profile_sandbox.runs_in_disposable_guest profile
          | None -> false))
  | Some Keeper_gate_types.Replay_network_read ->
    static_if
      (match network_capability_of_gate_input input with
       | Some capability -> List.mem capability observation_network_capabilities
       | None -> false)
  | Some
      ( Keeper_gate_types.Replay_write
      | Replay_connector_post
      | Replay_connector_reaction
      | Replay_connector_thread
      | Replay_connector_slack_session
      | Replay_identity
      | Replay_voice_speak
      | Replay_media_read
      | Replay_code_query )
  | None -> Needs_observation Unproven_request
;;
