(** Web_search_provider — the web-search providers, the label runtime.toml
    spells for each, what admits each one into the default order, and where
    its API is.

    One definition for the two questions a provider asks about its credential:
    is it there, and what is it. {!Tool_misc_web_search} selects and calls
    providers through this module and [masc web-search-setup] reports them
    through it, so a provider the command shows as usable is one a search tries.
    The variable names used to live in the presence check and again in each
    fetcher, and the two once disagreed: a provider looked selectable and the
    call then found no key (#21972 P2-3).

    {!Keeper_runtime_setting_registry} still lists the same variables as
    documentation rows, with their own descriptions. A test holds every name
    here to a row there. *)

type t =
  | Searxng
  | Brave
  | Brave_llm_context
  | Tavily
  | Exa
  | Ollama
  | Zai
      (** z.ai's Web Search MCP server (GLM Coding Plan). *)
[@@deriving enumerate]
(* [all] is generated, so a provider added to [t] is in it. *)

val label : t -> string
(** The canonical label runtime.toml and the provider plan spell. *)

val of_label : string -> t option
(** The provider a label names, case-insensitively and without surrounding
    blanks. Accepts the canonical labels and the aliases a provider has always
    been read under ([searx], [brave-llm-context]). Any other text is
    [None]. *)

val parse_order : string -> (t list, string) result
(** What a [web_search.provider_order] value names, in its order: provider
    labels separated by commas. Blanks are skipped and a repeat keeps its first
    place. [Ok []] names none, so the default order applies. A name no provider
    has is [Error], saying which without naming the key: dropping it would
    search with an order nobody wrote. runtime.toml validation, the
    [masc web-search-setup] option and the search itself all read the order by
    this. *)

(** What admits a provider into the default order. *)
type admission =
  | Api_key of string list
      (** One of these variables holds the provider's key, in the order a call
          reads them, and one being set admits it. They are read from the
          environment of the process that starts the server: runtime.toml is
          committed, so it holds no key. *)
  | Address_set
      (** The provider takes no key. Its address ({!address_key}) being set
          admits it. *)

val admission : t -> admission
(** {!Address_set} for {!Searxng}, {!Api_key} for every other provider. *)

val admission_names : t -> string list
(** What an operator sets to admit the provider: its {!Api_key} variables, or
    the {!address_key} of an {!Address_set} provider. Messages name these. *)

val credential : t -> string option
(** The key a call sends: the first non-blank {!Api_key} variable, trimmed.
    Read where the server reads: the process environment, then the boot
    overrides runtime.toml seeds into {!Env_config_core.raw_value_opt}.
    [None] for an {!Address_set} provider. *)

val admitted : t -> bool
(** Whether the provider joins the default order: one of its key variables is
    set, or for an {!Address_set} provider its address is. A set address that
    {!parse_address} refuses still admits it, so each search says why. A
    provider list the operator writes is called as written, admitted or not. *)

val address_key : t -> string
(** The runtime.toml key naming where the provider's API is. Brave's web
    search and its LLM context share [web_search.brave_url]. *)

val address_env_name : t -> string
(** The name the boot load stores {!address_key}'s value under. The process
    environment is not read for it. *)

val parse_address : string -> (string option, string) result
(** What an address value names, without trailing slashes. Blank is
    [Ok None]. An http or https URL with a host, and optionally a port and a
    path prefix, is [Ok (Some url)]. Userinfo, a query or a fragment is
    [Error], saying why without naming the key: the caller appends the API
    path. runtime.toml validation and {!configured_address} both decide by
    this. *)

val configured_address : t -> (string option, string) result
(** {!parse_address} of what {!address_key} holds, with the key named in an
    [Error]. Unset is [Ok None]. *)

val address : t -> (string, string) result
(** The base address the provider's API answers on, without trailing slashes.
    The caller adds the API path. An address
    {!configured_address} finds unset is [Error] naming the key: no address is
    written in code. Only a call needs it, so a provider no search reaches
    needs no key. *)

val in_default_order : t -> bool
(** Whether the provider joins the chain when nothing configures one.
    {!Brave_llm_context} does not: it answers with a grounded context envelope
    instead of result rows, which is a caller's choice made through provider
    config and not a fallback. {!Zai} does not either, for another reason: its
    key is the one the [glm-coding] model provider already reads, so the key is
    present on every install that talks to GLM, and a search spends the plan's
    MCP allowance and not a model call. A search joins that allowance only when
    the operator names the provider in [web_search.provider_order]. *)

val default_order : t list
(** The providers {!in_default_order} holds, in the order the chain tries them,
    before credentials filter it. *)
