open Runtime_acp_driver

(* The name the drivers whose host takes it as is give their bridge, and the
   stem of the name a bridge gets from a host that does not. *)
let bridge_name_stem = "masc"

(* Vibe's documented override of its [enabled_tools] setting, a JSON list
   that beats the settings file. MASC sets it from the native posture
   ({!vibe_enabled_tools}), so an inherited value is never passed on. *)
let vibe_enabled_tools_env = "VIBE_ENABLED_TOOLS"

(* The API key Grok Build falls back to when it has no session token. *)
let xai_api_key_env = "XAI_API_KEY"

let mistral_key_env = "MISTRAL_API_KEY"

let antigravity_host_credential ~home =
  Filename.concat home ".gemini/antigravity-cli/antigravity-oauth-token"

let profile_of_driver driver =
  let default_command = Runtime_official_cli_install.name (install_client_of_driver driver) in
  match driver with
  | Antigravity ->
    { driver = Antigravity
    ; default_command
    ; default_args = [ "acp" ]
    ; env_set = [ "AGY_CLI_DISABLE_AUTO_UPDATE", "true" ]
    ; allowed_inherited_env = []
    ; default_strip_env = []
    ; default_strip_env_prefixes = []
    ; mcp_wiring = Gemini_dir_mcp_config
    ; bridge_naming = Shared_name bridge_name_stem
    (* Live-verified against agy acp 1.5.14: call_mcp_tool (rawInput ServerName/
       ToolName), mcp(masc/<tool>) permission syntax, mcp_<server>_<tool>, and
       vendor kind="mcp". *)
    ; mcp_identifier_syntaxes =
        [ Mcp_call_wrapper
        ; Mcp_paren_wrapper
        ; Mcp_underscore_prefix
        ; Implicit_vendor_mcp_kind
        ]
    ; system_prompt_channel = Meta_antigravity_append
    (* Live-verified against agy acp 1.5.14: totalTokens = inputTokens +
       cachedReadTokens + outputTokens (outputTokens already includes thoughtTokens). *)
    ; input_accounting = Exclusive_of_cached
    ; output_accounting = Inclusive_of_thought
    ; usage_channel = Usage_over_acp
    ; usage_count_span = Counts_per_prompt
    ; compaction_record = Compaction_in_usage
    ; supports_skills_dir_flag = false
    ; mode_for_native_none = "default"
    ; mode_for_native_read = "default"
    ; mode_for_native_full = "auto"
    ; model_config_id = "model"
    ; effort_channel = Effort_in_session { config_id = "thought_level" }
    (* [AGY_CLI_AUTO_COMPACT_OVERRIDE] reaches only the interactive client:
       with 30000 its /context reads "Auto-compact at 30.0k tokens", while
       [agy acp] with the same variable let a session grow to 51,026 tokens
       over two prompts without compacting. *)
    ; compaction_point = No_compaction_point
    ; message_limit =
        Keeps_messages_through { max_bytes = antigravity_message_max_bytes }
    }
  | Kimi_code ->
    { driver = Kimi_code
    ; default_command
    ; default_args = [ "acp" ]
    ; env_set = []
    ; allowed_inherited_env = [ Runtime_acp_home.variable Runtime_acp_home.Kimi_code ]
    ; default_strip_env = []
    ; default_strip_env_prefixes = []
    ; mcp_wiring = Session_new_http_mcp
    ; bridge_naming = Shared_name bridge_name_stem
    (* Live-verified against kimi acp 2.7.2: session/update tool_call emits
       title = "mcp__<server>__<tool>" with kind = "other" (no _meta/name) and
       session/request_permission emits title = "mcp__<server>__<tool>" with
       kind omitted; foreign MCP servers emit mcp__<other>__<tool>. *)
    ; mcp_identifier_syntaxes = [ Mcp_double_underscore ]
    ; system_prompt_channel = Framed_in_first_prompt
    ; input_accounting = Inclusive_of_cached
    ; output_accounting = Inclusive_of_thought
    ; usage_channel = Usage_over_acp
    ; usage_count_span = Counts_per_prompt
    ; compaction_record = Compaction_in_kimi_session_record
    ; supports_skills_dir_flag = true
    ; mode_for_native_none = "default"
    ; mode_for_native_read = "plan"
    ; mode_for_native_full = "yolo"
    ; model_config_id = "model"
    ; effort_channel = Effort_in_session { config_id = "thinking" }
    (* [kimi acp] takes only --login and --region. The window behind its
       compaction ratio comes from the model in its settings, and the one
       variable that sets it ([KIMI_MODEL_MAX_CONTEXT_SIZE]) is read only for
       a provider named by environment instead of the signed-in one. *)
    ; compaction_point = No_compaction_point
    ; message_limit = Message_limit_not_measured
    }
  | Mistral_vibe ->
    { driver = Mistral_vibe
    ; default_command
    ; default_args = []
    ; env_set = []
    ; allowed_inherited_env = [ Runtime_acp_home.variable Runtime_acp_home.Mistral_vibe ]
    (* Strip MISTRAL_API_KEY so vibe-acp uses the operator's OS-keyring
       Pro subscription rather than a budget-capped API key. Strip the
       tool allowlist too: the posture alone sets it. *)
    ; default_strip_env = [ mistral_key_env; vibe_enabled_tools_env ]
    ; default_strip_env_prefixes = []
    ; mcp_wiring = Session_new_http_mcp
    ; bridge_naming = Shared_name bridge_name_stem
    (* Live-verified against vibe-acp 3.1.0: _meta.tool_name emits
       mcp_<server>.<tool> and <server>_<tool> (plus mcp_<server>_<tool>).
       Implicit_vendor_mcp_kind is deliberately omitted because Vibe shares
       operator [$HOME] ([Shared_or_multi_server]) and cannot prove server
       provenance from an unqualified [kind = "mcp"] frame. *)
    ; mcp_identifier_syntaxes =
        [ Mcp_dot_prefix
        ; Mcp_underscore_prefix
        ; Server_underscore_prefix
        ]
    ; system_prompt_channel = Framed_in_first_prompt
    (* Live-verified against vibe-acp 3.1.0: totalTokens = inputTokens +
       outputTokens (inputTokens already includes cachedReadTokens). *)
    ; input_accounting = Inclusive_of_cached
    ; output_accounting = Inclusive_of_thought
    ; usage_channel = Usage_over_acp
    ; usage_count_span = Counts_per_session
    ; compaction_record = Compaction_in_usage
    ; supports_skills_dir_flag = false
    ; mode_for_native_none = "ask"
    ; mode_for_native_read = "ask"
    ; mode_for_native_full = "auto-approve"
    ; model_config_id = "model"
    ; effort_channel = Effort_in_session { config_id = "thinking" }
    (* [VIBE_AUTO_COMPACT_THRESHOLD] fills only a model without a threshold of
       its own, and the model catalog gives mistral-large-4-0-3 400,000 of its
       own; the settings' environment layer refuses a per-model value. A point
       passed through it could go unused without a word. *)
    ; compaction_point = No_compaction_point
    ; message_limit = Message_limit_not_measured
    }
  | Muse_code ->
    { driver = Muse_code
    ; default_command
    ; default_args = [ "acp" ]
    (* The launcher script checks for a release and replaces the installed
       binary in the background (muse launcher v4, [MUSE_NO_AUTO_UPDATE]).
       A Keeper pool child must not swap the binary under its siblings; the
       operator updates through [muse] itself. *)
    ; env_set = [ "MUSE_NO_AUTO_UPDATE", "1" ]
    ; allowed_inherited_env = []
    ; default_strip_env = []
    ; default_strip_env_prefixes = []
    ; mcp_wiring = Session_new_http_mcp
    (* The host refuses a session MCP server whose name it already has from
       the operator's muse settings, from a plugin or from a [.mcp.json] it
       loads for the workspace: session/new fails with -32030 "session MCP
       server name conflicts with a host or plugin server". A plugin
       installed at user scope counts, approved or not. The host refuses a
       [-c mcpServers...] override of the whole map and of an entry the
       settings define, so the operator's entry cannot be switched off from
       the command line; an override of a name the settings do not define is
       accepted (muse acp 1.4.25, echo provider, 2026-11-25). The operator
       this was found with names its entry for MASC's own server [masc] in
       both the settings and a [.mcp.json].

       Another fixed name does not end this. The check compares names as
       written, and the host registers a tool as [mcp__<server>__<tool>]
       with [-] and [.] in the server name replaced by [_] (other characters
       were not tried). A settings server named [masc-keeper] was accepted
       next to a bridge with the fixed name [masc_keeper], and both
       registered under [mcp__masc_keeper__]; for a tool name they shared,
       the host gave the plain name to the settings server and a hash suffix
       to the bridge's tool. The Keeper tells the bridge's calls from another
       server's by the server name it reads from the tool name, up to the
       first [__], so it would read the bridge's own call as a tool it does
       not list. The bridge therefore takes a name made from its Keeper's
       name: [masc_] and the first eight hex digits of the name's SHA-256. No
       entry has that name by accident. The digits come from the Keeper's
       name, which is not secret, so an entry written to match them would
       still conflict or share the prefix; keeping such entries out of the
       host is a matter of its configuration. The same Keeper gets the same
       name when its host restarts, so
       the history of a session the Keeper resumes names the tools the new
       bridge serves. The name has only [A-Za-z0-9_], no [__] and no trailing
       [_], so the Keeper reads it back whole. *)
    ; bridge_naming = Per_owner_name bridge_name_stem
    (* Live-verified against muse acp 1.4.25 (2026-11-24): session/update
       tool_call emits title = name = "mcp__<server>__<tool>" with kind =
       "other"; native tools use plain names ("read_file", kind "read"). The
       kind "other" held for that stub tool only. For a Keeper on
       muse-spark-1.3 (2026-11-26 and 27) MASC denied 56 permission requests
       for its own bridge's tools: their frames had kind "read", "search" or
       "edit", and a title that adds a summary of the arguments after the
       name. [name] kept "mcp__<server>__<tool>", so MASC reads the server
       from [name] under any kind ([kind_admits_mcp_identifier]). For the
       stub tool the host's default permission profile had a model run
       approve MCP calls and sent no session/request_permission frame. In five
       sessions each call to
       a no-argument stub tool, ordered by the prompt, added one reviewer run
       (a 4,002-token prefix in all five): the host estimated its prompt at
       13.6 to 13.7k tokens in four and 11.6k in the one whose main
       conversation had a single tool, and 1.4 to 4.8 s passed from that
       prompt to the run's tool call. Other tools and arguments were not
       tried, and what the run does with a call it rejects was not observed.
       With settings that selected permissions.default_profile ":ask-me" and
       the client in promptUnmatched, an MCP call produced a frame in both
       sessions run that way (the read call in a third produced none). MASC
       pins onRequest below, and ":ask-me" with onRequest was not tried. The
       frame carries only the toolCallId, so the identity comes from the
       tool_call frame. session/setPermissionProfile and two other method
       names return -32601, and -c permissions.default_profile is refused. *)
    ; mcp_identifier_syntaxes = [ Mcp_double_underscore ]
    ; system_prompt_channel = Framed_in_first_prompt
    (* muse acp reports no per-turn token counts over ACP: the prompt result
       holds only stopReason and usage_update holds [used]/[size] of the
       context window. The host writes the counts of every model request and
       every approval review to its session journal, and those of its observer
       children to their own journals. [prompt] reads them from there. The two
       accounting fields are the ones the journal's counts
       follow: input includes the cached tokens, output includes the reasoning
       tokens ([Runtime_muse_session_log] rejects a record that does not). *)
    ; input_accounting = Inclusive_of_cached
    ; output_accounting = Inclusive_of_thought
    ; usage_channel = Usage_in_muse_session_journal
    ; usage_count_span = Counts_per_prompt
    ; compaction_record = Compaction_in_usage
    ; supports_skills_dir_flag = false
    (* Modes advertised by session/new: allowAll, promptUnmatched, onRequest
       (default), denyUnmatched. Pinning "onRequest" on every session keeps a
       resumed session from keeping a looser mode an earlier turn set. *)
    ; mode_for_native_none = "onRequest"
    ; mode_for_native_read = "onRequest"
    ; mode_for_native_full = "allowAll"
    ; model_config_id = "model"
    (* [-c reasoning_effort="<level>"]. By the protocol schema of muse 1.5.1 an
       effort set on a session (session/setReasoningEffort) is kept with the
       session and overrides the process setting, so MASC sets none there: a
       resumed session runs at the effort of the host that loads it.
       session/new of muse 1.5.1 offered no effort option (2026-12-22), on the
       echo provider without a sign-in, which offers no [model] option either;
       a signed-in session was not tried. *)
    ; effort_channel = Effort_at_start
    (* Its soft fraction must stay below its hard fraction, 0.9 unless set, so
       MASC sets the hard one to the whole limit. On muse-spark-1.3 with a
       60,000 limit and 0.95 the host compacted during the turn, from about
       65,000 tokens to 32,000, yet sent three requests of up to 60,330: its
       own estimate runs a little under the provider's count. The host
       reports the limit it was given as its window ([usage_update.size]), so
       a limit above the model's own window shows up as the provider's
       overflow, not as the start-time window check. *)
    ; compaction_point = Muse_compaction_settings
    ; message_limit = Message_limit_not_measured
    }
  | Grok_build ->
    { driver = Grok_build
    ; default_command
    (* [--no-auto-update] keeps a Keeper child from replacing the installed
       binary under its siblings; the operator updates through [grok update]. *)
    ; default_args = [ "--no-auto-update"; "agent"; "stdio" ]
    (* [start] also gives the child its own empty [HOME] with its own Grok
       home inside, shares only the operator's sign-in file
       ({!grok_home_environment}), writes the permission rules and agent
       profile into that [HOME] ({!Runtime_grok_home}) and names the profile
       in the argv ({!grok_agent_args}).
       [GROK_SUBAGENTS=0] removes [spawn_subagent] (grok 1.0.92: "no
       subagent tool"); a child session's permission request names a
       session MASC did not open, which MASC refuses and Grok answers by
       ending the turn. [GROK_GOAL=0] and [GROK_WORKFLOWS=0] remove Grok's
       own goal tool and background workflows with their [Execute] tool
       (Grok Build docs); a goal tool of kind [think] would pass at the read
       posture. *)
    ; env_set = [ "GROK_SUBAGENTS", "0"; "GROK_GOAL", "0"; "GROK_WORKFLOWS", "0" ]
    ; allowed_inherited_env = []
    (* With a signed-in session the host bills the subscription; it falls
       back to [XAI_API_KEY] only when no session token is active (Grok Build
       docs, auth precedence). Stripping it keeps an expired sign-in from
       moving a Keeper onto API billing without a word. *)
    ; default_strip_env = [ xai_api_key_env ]
    (* Grok reads [GROK_*] variables above every configuration file (Grok
       Build docs, configuration reference, layer 7): one in the server's
       environment, such as [GROK_SANDBOX_AUTO_ALLOW_BASH], would change
       what the host asks about, and [GROK_CODE_XAI_API_KEY] and
       [GROK_AUTH] carry credentials. None reaches the host; MASC sets its
       own above and in {!grok_home_environment}. *)
    ; default_strip_env_prefixes = [ "GROK_" ]
    ; mcp_wiring = Session_new_http_mcp
    (* The host registers an MCP tool as [<server>__<tool>] with no [mcp__]
       prefix, so a server name with [__] would split in the wrong place. The
       owner name has only [A-Za-z0-9_] and no [__]. *)
    ; bridge_naming = Per_owner_name bridge_name_stem
    (* Live-verified against grok 1.0.92 (2026-11-30, stdio MCP stub): the
       host defers MCP tools. The model calls the native [search_tool], then
       the native [use_tool] with rawInput {tool_name = "<server>__<tool>";
       tool_input}. Every frame of the call carries
       [_meta."x.ai/tool".name = "use_tool"]; the tool_call title is
       "use_tool" and the later titles "<server>__<tool>"; kind is absent on
       the tool_call and "other" after it. [search_tool] sent no
       session/request_permission frame. *)
    ; mcp_identifier_syntaxes = [ Grok_use_tool_wrapper ]
    (* Session/new takes [_meta.rules] and [_meta.systemPromptOverride]; how
       either reaches the model was not measured, so MASC frames its prompt
       like the other hosts. *)
    ; system_prompt_channel = Framed_in_first_prompt
    (* Live-verified against grok 1.0.92 (2026-11-30): the prompt result's
       [_meta.usage] sums the turn's model calls (an /imagine turn: modelCalls
       3, inputTokens 95,918), while [_meta.inputTokens] beside it is the last
       call only (34,537). totalTokens = inputTokens + outputTokens (25,871 +
       31 = 25,902), so input includes cachedReadTokens, and a one-word answer
       had outputTokens 31 with reasoningTokens 30, so output includes
       reasoning. *)
    ; input_accounting = Inclusive_of_cached
    ; output_accounting = Inclusive_of_thought
    ; usage_channel = Usage_in_grok_prompt_meta
    ; usage_count_span = Counts_per_prompt
    ; compaction_record = Compaction_in_usage
    ; supports_skills_dir_flag = false
    (* session/new advertises no modes. session/set_mode answers {} for
       "default" and "ask" and refuses "bypassPermissions" (-32602 "unknown
       mode id"); docs name [default] the ask mode, where read-only tools run
       and every other call asks. Under every posture MASC keeps the host in
       it and decides each call in its permission answer. Answering
       reject_once ends the turn with stopReason "cancelled". *)
    ; mode_for_native_none = "default"
    ; mode_for_native_read = "default"
    ; mode_for_native_full = "default"
    ; model_config_id = "model"
    (* configOptions on grok 1.0.92: [reasoning_effort] (category
       thought_level) [xhigh; high; medium; low], default high. *)
    ; effort_channel = Effort_in_session { config_id = "reasoning_effort" }
    ; compaction_point = No_compaction_point
    ; message_limit = Message_limit_not_measured
    }
;;

let check_message_bytes driver ~message_bytes =
  match (profile_of_driver driver).message_limit with
  | Message_limit_not_measured -> Ok ()
  | Keeps_messages_through { max_bytes } ->
    if message_bytes <= max_bytes then Ok () else Error { message_bytes; max_bytes }
;;

(* The digits are the first eight hex digits of the owner's SHA-256. A digest
   gives the same digits on every call, so a Keeper keeps its name when its
   host restarts, and no entry the operator wrote has the name by accident.
   The owner is not secret, so the digits are no defense against an entry
   written to match them. *)
let bridge_owner_hex_digits = 8

let bridge_server_name driver ~owner =
  match (profile_of_driver driver).bridge_naming with
  | Shared_name name -> name
  | Per_owner_name stem ->
    let digest = Agent_core_sha256.hex owner in
    stem ^ "_" ^ String.sub digest 0 bridge_owner_hex_digits
;;

let mode_of_posture driver (posture : Runtime_native_tools.posture) =
  let profile = profile_of_driver driver in
  match posture with
  | Runtime_native_tools.Native_none -> profile.mode_for_native_none
  | Runtime_native_tools.Native_read -> profile.mode_for_native_read
  | Runtime_native_tools.Native_full -> profile.mode_for_native_full
;;
