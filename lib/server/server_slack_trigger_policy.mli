(** Which channel messages wake a Keeper: the policy runtime.toml sets, and its load and change. *)

val default_trigger_policy : unit -> Slack_gateway_state.trigger_policy
(** Policy used when none is configured (empty/unset): the value this build's
    config/runtime.toml holds. Raises {!Env_config_core.Config_error} when
    that value does not parse, which is a broken build. *)

type trigger_policy_toml_load =
  | Runtime_toml_missing
  | Trigger_policy_missing
  | Trigger_policy_loaded of Slack_gateway_state.trigger_policy
(** Typed result of reading the optional Slack trigger policy from
    [runtime.toml]. Missing file/key are deliberate no-config outcomes; a
    present value has already passed the canonical policy parser. *)

type trigger_policy_load_error = Connector_trigger_policy.load_error =
  | Runtime_toml_unreadable of { path : string; detail : string }
  | Runtime_toml_invalid of { path : string; detail : string }
  | Trigger_policy_invalid of { path : string; detail : string }
(** Fail-closed configuration errors. They are never converted to the default
    policy: an unparseable [slack.trigger_policy] stops the gateway rather than
    running it on a stance the operator did not write. *)

val load_trigger_policy_from_toml :
  path:string -> (trigger_policy_toml_load, trigger_policy_load_error) result
(** Read and validate the Slack trigger policy at [path]. *)

val trigger_policy_load_error_to_string : trigger_policy_load_error -> string

val resolved_trigger_policy :
  unit -> (Slack_gateway_state.trigger_policy, trigger_policy_load_error) result
(** runtime.toml > default, the same precedence the Discord sibling applies.
    The [slack.trigger_policy] key answers when present and valid; an invalid
    value is a load error (never a silent default); a missing file, missing key
    or blank value yields {!default_trigger_policy}. There is no env plane —
    which inbound messages start a turn is written in the config file. *)

val apply_trigger_policy :
  ?commit_order:Runtime.config_commit_order ->
  ?clear_override_for_base_path:string ->
  ?actor:string ->
  Slack_gateway_state.trigger_policy ->
  unit
(** Publish a live Slack trigger policy behind the shared policy-sync mutex
    and [commit_order] fence so concurrent [config/patch] and hot-enable
    transitions never revert a newer committed policy. *)

val resolved_trigger_policy_for_base_path : base_path:string -> (Slack_gateway_state.trigger_policy, Masc__Connector_trigger_policy.load_error) result

val current_trigger_policy : unit -> Slack_gateway_state.trigger_policy
