(** Typed Execute input projections (quote, render). *)

val assoc_upsert : string -> Yojson.Safe.t -> Yojson.Safe.t -> Yojson.Safe.t

val git_grep_argv : Yojson.Safe.t -> string list
(** Materialize a validated public [git_grep] request before authorization.
    The query is a separate argument to the embedded program. *)

val typed_input_command_text : Keeper_tool_execute_typed_input.execute_input -> string

val typed_input_call_summary
  :  Keeper_tool_execute_typed_input.execute_input
  -> string option
(** An Execute approval names the query and possible fetch for the exact
    {!git_grep_argv} program. Other commands show the first non-blank line of
    {!typed_input_command_text}, whole. Both include the stored result the
    command reads when it names one. This is the Execute tool's declared
    call summary; the Gate request carries it and the replay engine recovers
    it from the approved input through the same function. [None] when the
    command text is blank. *)

val default_timeout_sec : float
(** Wall-clock budget for an Execute call whose caller named none. *)

type timeout_budget =
  | Named_by_caller of float
  | Default of float
      (** The caller named no budget, so {!default_timeout_sec} applies. Kept
          apart from a caller's own value because a run stopped at a limit
          nobody chose has to be able to say so. *)

val typed_input_timeout_budget
  :  Keeper_tool_execute_typed_input.execute_input
  -> timeout_budget

val typed_input_timeout_sec : Keeper_tool_execute_typed_input.execute_input -> float
(** The call's wall-clock budget. An absent [timeout_sec] resolves to
    {!default_timeout_sec} here, so nothing downstream can run unbounded. *)
