(** The runtime of a person's own provider account.

    runtime.toml names neither the account nor the runtime. The account runs as
    one of its providers does, the [template]: the same service, on the same
    client or endpoint. What it is asked for is the person's to say, and it is
    bound and refused as a step of an order is ({!Runtime_schema.order_step}).
    What the operator's own steps ask changes nothing here. Three things of the
    file hold for a person too: the tables of the service, which describe a model
    the catalog does not list, the [max-context] of the template, and
    [\[runtime\].max-context]. An order can state a window of its own past the
    last one. A person has no order.

    {!Runtime} looks up a person's runtimes through this module, so it depends on
    none of {!Runtime}. *)

type error =
  | Template_not_declared of string  (** No provider of the configuration has this id. *)
  | Refused of string
      (** The account cannot be asked for this. The sentence says why, and names
          no path of the server. *)
  | Not_materialized of string
      (** The runtime does not load. The diagnostic can name a path of the
          server, so it is for the log. *)

val error_to_string : error -> string

(** An account and what it is asked for, which a load would take. *)
type question = private
  { template : Runtime_schema.provider
  ; binding : Runtime_schema.binding
      (** The runtime of the step on the account. Its id is spelled from the
          account and what it is asked for, as the runtimes of any step are. *)
  }

val question
  :  Runtime_schema.config
  -> template:string
  -> provider_id:string
  -> Authz_runtime_event.asked
  -> (question, error) result
(** Refuses all that a load refuses of a step: a model whose window nobody
    states, a window its client does not take, thinking the model does not take,
    a declaration its client never reads. It reads no file and starts nothing.
    What is left to find out is the same for every model of the account: its home
    or its key, the client on this computer, and what the template declares of
    itself. *)

val made
  :  (Runtime_instance.t, Runtime_config_error.drop_reason) result
  -> (Runtime_instance.t, error) result
(** The runtime made of the binding of a question. *)

val http_provider_takes_key : Runtime_schema.provider -> bool

val materialize_person_binding
  :  Runtime_schema.config
  -> question
  -> provider_account_id:Authz_types.Provider_account_id.t
  -> integration_id:Authz_types.Integration_id.t
  -> account_home:string option
  -> (Runtime_instance.t, error) result

val of_person_template
  :  Runtime_schema.config
  -> template:string
  -> provider_account_id:Authz_types.Provider_account_id.t
  -> integration_id:Authz_types.Integration_id.t
  -> account_home:string option
  -> runtime_id:Authz_types.Runtime_id.t
  -> Authz_runtime_event.asked
  -> (Runtime_instance.t, error) result
(** The runtime of a Runtime the authorization log holds, with the id its record
    gives it.
    - Official clients ([Claude_code], [Codex_app_server]) take [Some home] and
      carry credential-free person seals ({!Runtime_account_access.seal_person}).
    - HTTP [Agent_core] providers ([Messages_api], [Chat_completions_api],
      [Ollama_api], [Gemini_api]) have no CLI account home, take
      [account_home = None], drop operator credentials and custom headers,
      preserve catalog provider identity, and carry a credential-free person
      API seal ({!Runtime_account_access.seal_person_api}).

    Reads no key file, home configuration, or process environment at table-build
    time (RFC §3.4 / §3.9). *)
