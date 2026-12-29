(** Closed types of the authorization domain: who acts, on which runtime,
    through which channel, for which effects (design 4.1 and 4.4).

    Nothing here reads a store or the clock. Callers build these values from
    verified credentials and stored rows; {!Authz_decision} combines them. *)

module User_id : Authz_id.S
module Service_id : Authz_id.S
module Runtime_id : Authz_id.S
module Provider_account_id : Authz_id.S
module Grant_id : Authz_id.S

(** The name of a Keeper (plan D1-5). It is the owner-scoped name of a
    person's Keeper in the log, and the engine Keeper name is stored beside
    it as {!Engine_name}. *)
module Keeper_id : Authz_id.S

(** The installation-wide engine name of a Keeper (RFC
    a-persons-keeper-runs-on-the-engine, 3.2): non-empty, at most 128 bytes of
    ASCII letters, digits, [.], [_], [-], and neither [.] / [..] nor a
    [keepers/] store directory name. Kept here as an {!Authz_id.S} so
    [masc.auth] does not depend on [masc.keeper]. The engine asks
    {!Keeper_id.Keeper_name}, which accepts fewer names, when it loads the
    Keeper. *)
module Engine_name : Authz_id.S

module Policy_id : Authz_id.S

(** The id of a browser session (plan C3). The cookie carries it with the
    secret of the session; the log names the session by it. *)
module Session_id : Authz_id.S

(** The id of a scoped PAT (plan C4). The token carries it with the secret of
    the PAT; the log names the PAT by it. *)
module Pat_id : Authz_id.S

(** The id of a Service credential (plan C4). The token carries it with the
    secret of the credential; the log names the credential by it. A
    {!Service_id} names the service, and one service may hold several
    credentials over time. *)
module Service_credential_id : Authz_id.S

(** The id of an external guest Player credential (D2). The token carries it
    with the secret of the credential; the log names the credential by it.
    A Player credential holds ONLY [CanPlayMachine] and expires. *)
module Player_credential_id : Authz_id.S

(** The id of a permission set (RFC a-person-is-narrowed-inside-their-role
    2.1). The log names the set by it, and a person's attachment names the set
    they hold. *)
module Permission_set_id : Authz_id.S

(** The guest participant name of a Player credential: starts with a lowercase
    ASCII letter or digit, up to 64 bytes of lowercase ASCII letters, digits,
    [_], or [-]. Strict subset of {!Service_id} and accepts every Play invite
    name. *)
module Player_name : Authz_id.S

module Workspace_id : Authz_id.S
module Invite_id : Authz_id.S

(** The id of an entry of the allowlist: an identity that an Admin registered
    so that its first sign-in makes a Member (plan C2d). *)
module Registration_id : Authz_id.S

(** The name of the directory, inside a workspace, that holds the provider
    account homes of one member (design 4.1 and 5.4). Its alphabet is that of
    {!Authz_id} without the capital letters: the file system may not tell case
    apart (APFS does not by default), and two names that differ only in case
    would name one directory. [of_string] refuses a capital letter with
    [Invalid_byte]. *)
module Account_home_namespace : Authz_id.S

(** The id of a conversation of a person with one of their Keepers (plan
    S1b-3). The conversation records of the account server name a
    conversation by it, and a purge record names the conversation it deletes
    by it and its owner (plan S1b-3c). *)
module Conversation_id : Authz_id.S

(** The id of an integration: a provider entry of [runtime.toml] that a person
    may connect an account of (RFC a-persons-api-key-is-their-own-provider-account,
    3.1). Both a login account and a key account name in the log the
    integration they are for. *)
module Integration_id : Authz_id.S

(** The id of the link of a Slack account to a person (user decision
    2026-12-14). The log names the link by it, and an unlink names the link
    it ends. An id names one link for good. *)
module Slack_link_id : Authz_id.S

(** The id of a grant by which the owner of a Keeper lets a Slack person or a
    Slack channel talk to the Keeper through its Slack app without a masc
    account (user decision 2026-12-14). The log names the grant by it, and a
    revocation names the grant it ends. An id names one grant for good. *)
module Slack_guest_grant_id : Authz_id.S

(** The id Slack gives a workspace: [T...], or [E...] for an Enterprise Grid
    organization. [of_string] accepts 1 to 64 bytes of ASCII capital letters
    and digits, and refuses anything else with the error of {!Authz_id}:
    Slack writes its ids in that alphabet, so nothing else is one. *)
module Slack_team_id : Authz_id.S

(** A verified installation's Slack App ID. *)
module Slack_app_id : Authz_id.S

(** The bot that posted a Slack message. Its member ID is separately used
    for access checks, and its app ID for installation checks. *)
module Slack_bot_id : Authz_id.S

(** The id Slack gives a user: [U...] or [W...]. The same alphabet and length
    as {!Slack_team_id}. *)
module Slack_user_id : Authz_id.S

(** The id Slack gives a conversation: [C...] for a public channel, [G...]
    for a private one, [D...] for a direct message. The same alphabet and
    length as {!Slack_team_id}. *)
module Slack_channel_id : Authz_id.S

(** A file reference retained for a Slack upload receipt. Uses the same
    alphabet and length bound as {!Slack_team_id}. *)
module Slack_file_id : Authz_id.S

(** The generation of the key of a key account (the same RFC, 3.2 and 3.7).
    The key a person registers is the first. The path of a key file names its
    generation, so a reader opens the file of the generation the log says and
    no other. *)
module Key_generation : sig
  type t

  val first : t

  (** The generation of the key that replaces a key of this one. *)
  val next : t -> t

  (** The generation an integer of a record names: {!first} or one after
      it. [None] for an integer before {!first}. *)
  val of_int : int -> t option

  (** [1] for {!first}. *)
  val to_int : t -> int

  val equal : t -> t -> bool
end

module Principal : sig
  type t =
    | Human of User_id.t
    | Service of Service_id.t

  val equal : t -> t -> bool

  (** A label for logs. It is not an identifier and is not parsed back. *)
  val to_string : t -> string
end

(** What a request wants to do. The set is closed: a new effect is denied
    everywhere until a grant lists it. *)
module Effect : sig
  type t =
    | Read_state
    | Invoke_model
    | Use_tool
    | Manage_own_provider
    | Manage_own_runtime
    | Manage_own_grant
    | Manage_own_keeper
    | Manage_operator_keeper
        (** For a PAT whose scope names it and whose owner is an Admin: read
            Operator Keepers like an Admin session, and with
            [Manage_own_keeper] also change them. [All] does not name it
            (RFC keeper-events-reach-their-readers D7). *)
    | Manage_machine_shared
    | Admin_disable_block
    | Read_audit_metadata
  [@@deriving enumerate]

  (** The label of an effect, such as [read_state]. A scoped PAT record holds
      it on disk (plan C4-1b), so renaming one orphans every record written
      with it. *)
  val to_string : t -> string

  (** The effect of a label of {!to_string}. *)
  val of_string : string -> t option

  (** The six [Manage_*] effects and [Admin_disable_block]: the ones that
      change who may do what, or whether something runs. A PAT that asks for
      one must name the channel and the effects; [All] in either does not
      count, and its runtimes may stay [All] (design 4.4). Every effect is
      placed by an exhaustive match, so a new one cannot skip this question. *)
  val is_management : t -> bool

  module Set : Set.S with type elt = t
end

(** How a request reached the runtime. *)
module Channel : sig
  type t =
    | Direct
    | Delegate
    | Schedule
    | Board_trigger
    | Retry
    | Resume
    | Fusion
    | Vision
    | Verifier
    | Autonomous

  (** The label of a channel, such as [board_trigger]. A scoped PAT record
      holds it on disk (plan C4-1b), so renaming one orphans every record
      written with it. *)
  val to_string : t -> string

  (** The channel of a label of {!to_string}. *)
  val of_string : string -> t option

  val equal : t -> t -> bool

  module Set : Set.S with type elt = t
end

module Runtime_scope :
  Authz_scope.S with type elt = Runtime_id.t and module Set = Runtime_id.Set

module Channel_scope : Authz_scope.S with type elt = Channel.t and module Set = Channel.Set
module Effect_scope : Authz_scope.S with type elt = Effect.t and module Set = Effect.Set

(** The limits one source puts on a request (design 4.4). *)
module Authorization_scope : sig
  type t =
    { runtimes : Runtime_scope.t
    ; channels : Channel_scope.t
    ; allowed_effects : Effect_scope.t
    }

  (** Puts no limit on any dimension. *)
  val all : t

  val inter : t -> t -> t
  val equal : t -> t -> bool
end

module Pat_scope : sig
  type t =
    { scope : Authorization_scope.t
    ; expires_at : float option
        (** Seconds since the epoch. A scope is expired when the clock is not
            before this instant. *)
    }
end

(** [Not_pat] is a request that does not authenticate with a PAT. It limits
    nothing, but it does not skip the grant, policy, or channel checks. *)
module Pat_binding : sig
  type t =
    | Not_pat
    | Pat of Pat_scope.t

  val scope : t -> Authorization_scope.t
end

module Delegate_policy : sig
  type t =
    { id : Policy_id.t
    ; initiator : Principal.t
    ; executor : Principal.t
    ; scope : Authorization_scope.t
    }

  (** The filter used when the initiator is the executor and the channel is
      [Direct]: every runtime and effect, [Direct] only. It is not a stored
      policy and grants nothing. *)
  val neutral_direct : Authorization_scope.t
end

(** The effects a request asks for. It is never empty, so a request cannot
    pass an effects check by asking for nothing. *)
module Effect_request : sig
  type t

  val make : Effect.t -> Effect.t list -> t
  val to_set : t -> Effect.Set.t
end

module Execution_context : sig
  type t =
    { initiator : Principal.t
    ; executor : Principal.t
    ; channel : Channel.t
    ; stored_scope : Authorization_scope.t
    ; pat_scope : Pat_binding.t
    }
end
