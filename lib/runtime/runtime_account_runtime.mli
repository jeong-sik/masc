(** The runtime that calls a person's own account once, while the person waits: a
    check of a model, a preview turn, a job of one conversation. It is made for
    that call on the login or the key of the account, and nothing is written or
    published. {!Runtime_person_template} says which model the account answers
    with, and makes the runtime that turns of a Keeper run on. *)

(** What the account runs on (RFC
    a-persons-api-key-is-their-own-provider-account 3.4). *)
type account =
  | Login  (** The login a client keeps in the home of the account. *)
  | Key of { key_file : string }
      (** The API key in this file
          ({!Runtime_account_home_layout.key_file}). *)

type error =
  | Key_missing
      (** The key file of a key account is not there
          ({!Runtime_api_key_file.read}). No client starts. *)
  | Key_unreadable of Runtime_api_key_file.unreadable
      (** The key file of a key account is there and gives no key. No client
          starts. *)
  | Not_made of Runtime_person_template.error

val error_to_string : error -> string

(** Whether a provider configuration in [runtime.toml] declares an HTTP
    [Agent_core] API endpoint that takes a person-owned API key in stage 2
    (RFC a-persons-api-key-is-their-own-provider-account 3.9). Catalog
    providers whose binding requires an API key take a person key even when
    operator credentials are omitted from [runtime.toml]; uncatalogued HTTP
    endpoints take a person key when they declare [credentials].
    [vertex-gemini] (which uses Google ADC) and official CLI providers return
    [false]. *)
val http_provider_takes_key : Runtime_schema.provider -> bool

(** The runtime that asks the account [provider_id] what the last argument says,
    as an account of [template] ({!Runtime_person_template.question}).

    The provider of the runtime takes its credential from [account] and never
    from the template: none for a [Login], the key file for a [Key]. Operator
    credentials and headers from the template never follow into the account.
    Official-client templates take [Some home] for [account_home]; HTTP
    [Agent_core] provider templates have no CLI account home and take [None].

    The key file of a [Key] is read before the runtime is made, so a file
    that is missing or gives no key is [Key_missing] or [Key_unreadable] and
    not a sentence of a diagnostic. The adapter reads it again when it makes
    the runtime. *)
val of_template
  :  Runtime_schema.config
  -> template:string
  -> provider_id:string
  -> account_home:string option
  -> account:account
  -> Authz_runtime_event.asked
  -> (Runtime_instance.t, error) result
