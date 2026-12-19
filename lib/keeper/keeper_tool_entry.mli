(** A Keeper tool call's entry on the session record: RFC
    a-turn-that-read-others-text-asks-before-acting-outward §3.3. The writers
    its result may bring in go on the record before it runs. A call whose
    writers could not be recorded does not run: refusing it afterwards would
    leave its effect done and invite the model to do it again. *)

val call_network :
  Keeper_meta_contract.keeper_meta -> Keeper_types_profile_sandbox.network_mode option
(** The network a command call runs under (§3.4). The sandbox profile decides
    where a command runs: an SSH endpoint's host is no sandbox masc closes, so
    its network is not known. *)

val record :
  config:Workspace.config ->
  meta:Keeper_meta_contract.keeper_meta ->
  Keeper_tool_effect.t ->
  (unit, string) result
(** Puts {!Keeper_tool_effect.writers_before_call} on the session record of
    [meta]'s trace ({!Keeper_session_record.enter}). [Ok] with no line when
    the call brings in no writer. [Error] when they could not be recorded:
    the call must not run. *)

val before_call :
  config:Workspace.config ->
  meta:Keeper_meta_contract.keeper_meta ->
  Keeper_tool_effect.t ->
  (unit, string) result
(** The step before a call of {!Keeper_tool_runtime.handle}. Writers known
    before the call go on the record, as {!record} puts them. A read
    ([Within]) whose handler names the writers ([At_handler]) adds nothing
    yet, but the record must read: [Error] when it does not, and the call
    must not run. Any other call whose handler names the writers records
    [{Unknown}] now: it does not wait for writers it could not take back. *)

val after_call :
  config:Workspace.config ->
  meta:Keeper_meta_contract.keeper_meta ->
  Keeper_tool_effect.t ->
  read_writers:Outside_text_writer.identity list option ->
  (unit, string) result
(** The step after a call of {!Keeper_tool_runtime.handle}, before its result
    goes back. For the read that waited in {!before_call} the writers its
    handler named ({!Keeper_tool_execution.read_writers}) go on the record,
    and [{Unknown}] when it named none. Every other call put its writers on
    before it ran and adds nothing. [Error] when they could not be recorded:
    the result must not go back. *)

val withheld : string -> string
(** What the model is told of a result held back because the writers of its
    rows could not be recorded. The call ran. Its error code is the one a
    refusal before the call carries ([session_record_unwritten]); the effect
    phase and this text tell the two apart. *)

val refusal : string -> string
(** What the model is told of a call that did not run because its writers
    could not be recorded. *)

val recorded_tool :
  config:Workspace.config ->
  meta:Keeper_meta_contract.keeper_meta ->
  Keeper_tool_effect.t ->
  Agent_core.Tool.t ->
  Agent_core.Tool.t
(** The tool, whose every call first records the given effect's writers
    and does not run when it cannot. For the tools that do not pass
    {!Keeper_tool_runtime.handle}: the Skill reader and the attached-tool
    listing. *)

val native_writers :
  declared_servers:bool -> Runtime_native_tools.posture -> Outside_text_writer.identity list
(** Who wrote what an official client reads without passing masc (§3.5): its
    built-in tools under [Native_read] and [Native_full], and the MCP servers
    the Keeper declared, which Claude Code launches itself
    ([declared_servers]). Those writers are not known, so [{Unknown}]. None
    under [Native_none] with no declared server. *)

val record_native_reads :
  base_path:string ->
  input_source:Keeper_request_source.t ->
  declared_servers:bool ->
  Runtime_native_tools.posture ->
  (unit, Agent_core.Error.t) result
(** The step before an official-client turn runs under the posture it
    resolved: {!native_writers} go on the record of the input's session. A
    sessionless input has no record. [Error] when they could not be
    recorded: the turn must not run, as a guidance preparation that could
    not be made. *)

val record_input_writers :
  config:Workspace.config ->
  meta:Keeper_meta_contract.keeper_meta ->
  Outside_text_writer.identity list ->
  (unit, Agent_core.Error.t) result
(** The step before a direct turn's runtime reads its rendered input: the
    writers of that input ({!Keeper_input_entry.writers}) go on the record of
    the Keeper's session, the one its tool calls add to. [Error] when they
    could not be recorded: the turn must not run, as in
    {!record_native_reads}. *)
