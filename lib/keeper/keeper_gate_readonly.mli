(** Static observation classification for the external-effect Gate.

    [Needs_observation] does not reject a call: the existing boxed execution
    may answer it without a Judge. Unsupported syntax and runtime profiles
    retain their ordinary Gate path. No command is executed by this module. *)

type git_command =
  | Status | Diff | Log | Show | Grep | Reflog | Whatchanged | Blame | Annotate
  | Describe | Merge_base | Cherry | Ls_files | Ls_tree | Name_rev | Branch | Tag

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

val classification_to_yojson : classification -> Yojson.Safe.t
(** Canonical classification and reason tags for the execution record.
    Includes a closed command name when known, never raw arguments. *)

val classify_request
  :  operation:string
  -> sandbox_profile:Keeper_types_profile_sandbox.sandbox_profile option
  -> input:Yojson.Safe.t
  -> classification
(** Classify a [tool_execute] envelope or a [network_read] capability.
    Commands are decoded from argv, command, or an argv shell costume using
    the dispatcher's Shell IR parser. Reasons survive each layer of that
    projection. A static command still requires a disposable-guest profile
    before the whole request is statically observational; envelope sandbox
    labels remain display data only.

    The established [web_search]/[web_fetch] policy is retained. Their
    executors own network destination validation; this function performs no
    DNS lookup or output-location inference. *)

val classify_request_with_shell_ir
  :  shell_ir:Masc_exec.Shell_ir.t option
  -> operation:string
  -> sandbox_profile:Keeper_types_profile_sandbox.sandbox_profile option
  -> input:Yojson.Safe.t
  -> classification
(** Like {!classify_request}, but when [shell_ir] is [Some ir], classifies
    the already-lowered [Shell_ir.t] directly via {!classify_command_ir}
    without re-parsing the JSON [gate_input] envelope. *)

val classify_command_ir : Masc_exec.Shell_ir.t -> classification
(** Classify an already-lowered [Shell_ir.t] directly, unwrapping shell
    costumes ([sh -c script]) on simple commands just as the JSON envelope
    path does. *)

val classify_script : string -> classification
(** Classifies pipeline, sequence and substitution stages through the
    dispatcher's parser. A recognized [Needs_judgment] command takes priority
    over an earlier [Needs_observation] stage. Otherwise the first missing
    static proof supplies the reason. Dynamic or unsupported shell constructs
    that hide the command remain [Unproven_request]. *)

val classify_argv : string list -> classification
(** Git global configuration overrides and some commands whose effects depend
    on repository configuration or options need execution evidence. Recognized
    [file], [uniq], and four Git subcommands instead require the existing Judge
    path before an observation run when Auto Judge reaches this classifier.
    Even harmless recognized forms take that path. Unsupported global options
    and dynamic shell constructs can remain unproven and use the existing
    observation path. Other commands retain the existing policy; this is not
    a complete effect proof for every Git/Unix option. *)

val observation_network_capabilities : string list
val observation_commands : string list
(** Existing static command inventories, exposed for coverage of that policy. *)
