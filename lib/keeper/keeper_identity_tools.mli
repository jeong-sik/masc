(** What an attached work service offers one Keeper.

    A Keeper that consented to a provider has a token in its own secret
    scope. This asks that provider's MCP server what tools it has and writes
    the answer down beside the workspace.

    Written down rather than asked per turn, on purpose. A turn that had to
    reach Atlassian before it could start would fail whenever Atlassian was
    slow, for a question whose answer changes about never. The catalog is
    refreshed when a Keeper attaches and whenever an operator asks; it is not
    refreshed on a timer, because a stale entry is visible and fixable while
    a timer is a network call nobody asked for.

    Calling a tool still reaches the network. That one is the point. *)

type catalog = {
  provider_id : string;
  provider_label : string;
  discovered_at : float;  (** unix seconds *)
  tools : Mcp_client.tool list;
}

val keepers_with :
  base_path:string -> excluding:string -> (provider_id:string -> string list)
(** Which Keepers hold a catalog for this provider, in any account, sorted.

    A Keeper attaches on its own account -- its token, and the client that
    token was issued to, are its own -- so "who has this already" is a
    question no single Keeper's tab
    can answer, and answering it by opening each of them in turn is how an
    operator loses track of which account went where.

    Supply [base_path] and [excluding] once per listing. The returned
    lookup shares one scan of the other Keepers' readable catalogs across
    all provider rows. Rebuild it for the next request. The caller filters
    the names for its reader before returning them. *)

val attached_provider_ids :
  base_path:string -> keeper_name:string -> (string list, string) result
(** The ids of the providers any of this Keeper's accounts holds a catalog
    file for, sorted and each once. Which accounts is {!attached_accounts}.
    [Ok []] for a Keeper that has never attached to anything, which is a
    catalog directory that does not exist. An [Error] when the directory or
    an account folder in it is there and cannot be listed, is not a
    directory, or cannot be reached (a parent that denies the search). The
    reason names no path.

    A file is named here whether or not it reads: {!load} says which. *)

val load :
  base_path:string ->
  keeper_name:string ->
  provider_id:string ->
  account:Keeper_oauth_account.t ->
  (catalog option, string) result
(** What was written down last time, if anything. [Ok None] means this Keeper
    has never attached to this provider; an [Error] means the file is there
    and unreadable, which is not the same thing and must not be read as
    "no tools". *)

val catalog_path :
  base_path:string -> keeper_name:string -> provider_id:string ->
  account:Keeper_oauth_account.t -> string
(** The file {!load} reads for this Keeper, provider and account: in the
    Keeper's catalog directory for the default account, in its subdirectory
    named for the account otherwise. *)

val attached_accounts :
  base_path:string -> keeper_name:string -> provider_id:string ->
  (Keeper_oauth_account.t list, string) result
(** The accounts this Keeper holds a catalog for at this provider: the
    default account first when it has one, then the others by name. [Ok []]
    for a Keeper that never attached; an [Error] when its catalog directory
    is there and cannot be listed, with a reason that names no path. An
    account whose catalog file cannot be checked is listed, and {!load}
    says why. *)

val forget_catalog_file :
  base_path:string ->
  keeper_name:string ->
  provider_id:string ->
  account:Keeper_oauth_account.t ->
  (bool, string) result
(** Whether there was one to delete. Run under {!Keeper_oauth_pending.change}. *)

val save :
  publication:Keeper_oauth_pending.catalog_publication -> catalog ->
  unit Keeper_oauth_pending.publication
(** Publish through the ticket captured before discovery. Its scope supplies
    the workspace and Keeper; the catalog must name the same provider. *)

val identity_dir : base_path:string -> string
(** [<base_path>/.masc/identity]: operator apps, the clients logins used, tool
    catalogs and detach receipts all live under it. *)

val catalogs_dir : base_path:string -> keeper_name:string -> string
(** [<base_path>/.masc/identity/catalogs/<keeper>]: every written tool catalog
    for this Keeper lives inside it. *)

val clients_dir : base_path:string -> keeper_name:string -> string
(** [<base_path>/.masc/identity/clients/<keeper>]: every recorded OAuth client
    binding for this Keeper lives inside it. *)

val client_binding_path :
  base_path:string -> keeper_name:string -> provider_id:string ->
  account:Keeper_oauth_account.t -> string
(** Where the client a Keeper's login used is recorded
    ({!Keeper_oauth_client_store.binding}): beside the workspace, next to the
    tool catalogs, and never in the Keeper's own projection, because a
    client secret is not the Keeper's to hold. *)

val write_json_snapshot : path:string -> Yojson.Safe.t -> (unit, string) result
(** Write a private JSON snapshot beside its target: [Filename.temp_file]
    creates the temp in the same directory, unique per call and 0600, and the
    rename leaves the snapshot whole and either old or new. Two writers never
    share a temp file. The OAuth catalog and — via
    [Server_keeper_oauth] — the disconnect receipt both go through this. *)

type local_detachment = private {
  refresh_token : string option;
  client : (Keeper_oauth_client_store.binding option, string) result;
      (** The client the login used, read before its record is deleted, for
          the same best-effort revocation as [refresh_token]: [Ok None] when
          there was no record, [Error] when the record could not be read.
          Deletion never depends on it. *)
  client_issuer : string option;
      (** Authorization server issuer recorded beside [client] when present
          (SEP-2352), so revocation refuses a mismatched issuer. *)
  tools_removed : bool;
  left_a_shared_login : bool;
      (** The Keeper used a login that others may still use. That login is where
          it was; only this Keeper's use of it is gone. *)
}

type detachment_error =
  | Detach_refused of string
  | Detach_unconfirmed of string

val detach_local :
  base_path:string ->
  keeper_name:string ->
  provider:Keeper_oauth_provider.t ->
  account:Keeper_oauth_account.t ->
  revoke:bool ->
  (local_detachment, detachment_error) result
(** Retire the scope before reading the refresh token and removing local
    credential entries, the client record and the catalog, under the existing
    publication owner. [revoke] says that the caller will ask the service to
    revoke the login. [Detach_refused] precedes retirement, including when
    other Keepers still use that login. [Detach_unconfirmed] is an error
    after retirement started and may follow earlier deletions. The returned token is solely for the server's
    best-effort revocation outside the lock; it must never be serialized. *)

(** How the provider is reached: the MCP session, and the two OAuth hops a
    renewal makes. Every production call goes through {!http_transports};
    tests inject their own, because a test that needs network is a test that
    does not run. *)
type transports = {
  mcp_post : Mcp_client.post;
      (** Sends from this host, with a bearer this host holds. *)
  endpoint_post : Keeper_github_login_lane.endpoint -> Mcp_client.post;
      (** Sends from a Remote_ssh Keeper's endpoint, with the GitHub login gh
          holds there; the token never reaches this host. *)
  token_post : Keeper_oauth_post.t;
  discover : mcp_url:string -> (Keeper_oauth_discovery.t, Keeper_oauth_discovery.error) result;
}

val http_transports : clock:[> float Eio.Time.clock_ty ] Eio.Resource.t -> transports
(** The production transports, every request bounded on the clock. Each
    request of the MCP session runs under
    {!Keeper_runtime_resolved.provider_call_deadline_sec}, the keeper's
    no-progress threshold: a tools/call is work the model waits on and the
    attempt watchdog does not watch a tool in flight, so this deadline is the
    only liveness the call has. MCP catalog pages, the tool request,
    operator input and explicit continuations share the operation deadline.
    Discovery
    and the token endpoint are short JSON round trips of the same class as
    the Slack and Discord REST calls and run under
    {!Masc_http_client.default_request_timeout_sec}; a catalog refresh is an
    MCP request and runs under the threshold, not that timeout. A caller
    without a clock cannot build these, which is the point: the shared HTTP
    client's default arm is unbounded, and a server that accepted and never
    answered held the keeper turn for as long as the socket stayed open. *)

val anonymous_catalog :
  transports:transports ->
  provider:Keeper_oauth_provider.t ->
  (string * Mcp_client.listing, Mcp_client.error) result
(** The provider's MCP server asked with no credential, as a [no_credential]
    attach asks it: the negotiated protocol version and the tool list. Nothing
    is stored. *)

val refresh :
  ?github_account:Keeper_github_login_lane.account ->
  attachment:Keeper_oauth_pending.attachment ->
  transports:transports ->
  config:Workspace.config ->
  keeper_name:string ->
  provider:Keeper_oauth_provider.t ->
  now:float ->
  unit ->
  (catalog, string) result
(** Connect as this Keeper, ask what tools exist, and write the answer down.

    The token comes from the Keeper's own projected environment -- the same
    array its runtime would be handed -- rather than from this process's
    environment, so a variable of the same name here cannot be mistaken for
    a Keeper's credential. A GitHub CLI provider's credential is the Keeper's
    gh login, found through {!Keeper_github_login_lane.credential}: a token
    read on this host, or, for a Remote_ssh Keeper, a session whose every
    request is sent from its endpoint. With [github_account], fail before
    discovery on a host or account mismatch. Bind all requests to the
    checked credential and refuse publication if it changes. *)

type catalog_check_error =
  | Check_changed
  | Check_disabled
  | Check_unattached
  | Check_storage
  | Check_credential
  | Check_expired
  | Check_protocol of Mcp_client.error

type catalog_check = {
  protocol : string;
  stored : int;
  live : int;
  added : int;
  removed : int;
}

val check_catalog :
  attachment:Keeper_oauth_pending.attachment ->
  transports:transports ->
  config:Workspace.config ->
  provider:Keeper_oauth_provider.t ->
  admitted:(unit -> bool) ->
  now:(unit -> float) ->
  unit -> (catalog_check, catalog_check_error) result
(** Read the live tool list for one attached, enabled account. [admitted]
    rechecks the caller's authority and declaration. Counts compare names
    only. A complete empty list is a successful response. The catalog and
    login are never written and no tool is called. *)

(** Which of the Keeper's accounts a call to an offered tool reaches. *)
type account_choice =
  | Only of Keeper_oauth_account.t
      (** The service has one connected account, whatever its name: the
          model sees the remote schema unchanged and every call goes to this
          account, named when the turn's tools were built. *)
  | Named_by_call of Keeper_oauth_account.t * Keeper_oauth_account.t list
      (** The service has several: the model schema adds a required
          {!account_parameter} listing these -- the accounts whose catalog
          has this tool, never none -- and each call names one. *)

val choice_accounts : account_choice -> Keeper_oauth_account.t list
(** The accounts a call may reach, in the order offered. Never empty. *)

val account_named_by : account_choice -> string option -> (Keeper_oauth_account.t, string) result
(** Which account a call names in its {!account_parameter} argument. A call
    offered with several accounts takes the one it names, and names it even
    when one of them is left. A call with one account takes no such argument,
    but a model that saw several in an earlier turn may still send one:
    naming the one account is accepted, and naming another is refused rather
    than sent as this one. The error says what to name. *)

val account_parameter : string
(** ["account"]: the argument a {!Named_by_call} tool takes, which masc
    removes before the call is approved or sent. *)

val schema_takes_account : Yojson.Safe.t -> bool
(** Whether a remote input schema names {!account_parameter} itself, as a
    property or a required argument. Such a tool is not offered
    {!Named_by_call}; offered {!Only}, its [account] is the service's. *)

type offered_tool = {
  schema : Agent_core.Types.tool_schema;
      (** Model-facing name is the provider id prefixed onto the remote
          name. A provider is free to call something [search], and so is
          masc; the model would otherwise be handed two tools with one name
          and no way to mean either. For {!Named_by_call} its input schema
          also takes {!account_parameter}. *)
  remote_input_schema : Yojson.Safe.t;
      (** The provider schema shown when this tool was offered, including
          routing annotations that must remain bound to an approval. *)
  read_only : bool option;
      (** The provider's own [annotations.readOnlyHint], written down at
          attach time. [None] means the service said nothing, which is not
          the same as saying no. *)
  provider : Keeper_oauth_provider.t;
  remote_name : string;
  account_choice : account_choice;
}

type offering = {
  offered : offered_tool list;
  unusable : (string * string) list;
      (** Tools the provider named that cannot be offered, each with why.
          Kept rather than dropped: a shorter tool list with no reason for
          it is the shape that has an operator reading code to find out
          what happened. *)
}

val model_tool_name : provider:Keeper_oauth_provider.t -> remote_name:string -> string
(** The name a turn offers a service's tool under, whichever account answers
    the call. The tool-call ledger names the call by it. *)

val agent_tools :
  provider:Keeper_oauth_provider.t -> account:Keeper_oauth_account.t -> catalog -> offering
(** Project one account's written catalog onto data a Keeper's runtime can
    place, every tool {!Only} that account.

    Data rather than closures on purpose: what runs an offered tool is
    {!Keeper_identity_gate}, which decides per call whether the durable Gate
    is consulted first, and it needs the provider and remote name to do
    that. This module keeps the catalog and the wire; it holds no
    authorization opinion. *)

(** Which request of a call failed. A call connects and then sends the
    [tools/call]; a transport error names no step, so the phase does. *)
type call_phase =
  | Session_open
      (** the session never came up; the [tools/call] was never sent and no
          effect happened *)
  | Tool_call
      (** the [tools/call] was handed to the transport; whether it left the
          host, and whether the effect happened, is the service's to say,
          not this process's *)

(** Where the credential a session presented lives, which is where a refused
    one has to be renewed. *)
type credential_place =
  | This_host
      (** a bearer this host holds: a projected access token, or the gh
          login in the Keeper's host directory *)
  | Keeper_endpoint
      (** the gh login on the Keeper's Remote_ssh endpoint *)

val provider_authority_sha256 : Keeper_oauth_provider.t -> string
(** One fingerprint for Gate approvals and the provider declaration
    retained by each live input request. *)

type call_error =
  | Input_stopped of Mcp_client_input.stop
      (** The service has already received the call. Even a subsequent
          authorization failure cannot authorize starting it again. *)
  | Precondition of string
      (** no credential, or a renewal this Keeper needed failed permanently;
          nothing was sent *)
  | Transient_precondition of string
      (** a renewal failed for a reason a retry may clear (a network blip, a
          5xx/429 from the token endpoint); nothing was sent *)
  | Session_record_unwritten of string
      (** the writers of the answer could not go on the session record, so
          the answer could not enter the session; nothing was sent *)
  | Mcp of {
      phase : call_phase;
      error : Mcp_client.error;
      credential : credential_place;
    }

val run_call :
  transports:transports ->
      (** {!http_transports} in production; a test's own recorded answers
          otherwise, including the token endpoint and discovery the reactive
          refresh on a 401 reaches. *)
  config:Workspace.config ->
  keeper_name:string ->
  provider:Keeper_oauth_provider.t ->
  account:Keeper_oauth_account.t ->
      (** Whose credential the call carries. An account with no credential
          fails the call; it is never sent as another account. A provider
          that takes only the default account ({!Keeper_oauth_provider.accepts_account})
          refuses any other before anything is sent. *)
  remote_name:string ->
  arguments:Yojson.Safe.t ->
  ?catalog_authority:Mcp_client.catalog_authority ->
  ?input_clock:[> float Eio.Time.clock_ty ] Eio.Resource.t ->
      (** Enables operator input on a host-bound, owner-scoped connection.
          A remote endpoint owns its login, so it never advertises forms. *)
  unit ->
  (Mcp_client.tool_result, call_error) result
(** One call to one attached provider's tool, as this Keeper.

    The wire and nothing else: authorization lives in
    {!Keeper_identity_gate}, which decides before this runs — over the
    durable Gate, so a deferral survives a Keeper nobody is watching — and
    spends a granted approval by host replay from the stored input rather
    than waiting for a byte-identical re-emission (#25947).

    A call reads the token and connects independently rather than holding a
    connection for the turn. Bound calls read the current catalog and check
    its schema and hint against the approval before sending a tool request.

    Three refusals rewrite this Keeper's written catalog from a fresh listing
    on the same session: a schema/hint mismatch before send, a bound pre-check
    finding a catalogued tool absent from the live catalog, and a -32601 after
    send for a tool the written catalog lists. The next turn then offers what
    the service lists now. The refused call still fails and is not sent again;
    a call against the new schema is a new request with its own Gate decision.

    What it buys: a token refreshed mid-turn is picked up, an expired
    session heals by itself, and two concurrent tool calls have no shared
    connection to agree about. Worth paying until someone measures the
    latency and decides otherwise; holding one session per turn needs a
    mutable cell two fibers share, and that is the part to get right
    deliberately rather than on the way past. *)

val resolve_transports :
  ?transports:transports ->
  ?clock:float Eio.Time.clock_ty Eio.Resource.t ->
  unit ->
  (transports * float Eio.Time.clock_ty Eio.Resource.t option, call_error) result
(** Injected transports are a test's. Production builds bounded ones from
    {!http_transports}: the clock given, else the process's. The clock is
    returned for the operator input a call may need. A process with no clock
    cannot bound a request and makes none: that is a precondition failure
    like a missing credential, and the model is told it is deterministic. *)

val read_transports :
  ?transports:transports ->
  ?clock:float Eio.Time.clock_ty Eio.Resource.t ->
  unit ->
  (transports, string) result
(** The same decision for a read, in the read's own words. *)

val effect_disposition_of_call_error : call_error -> Tool_result.failure_effect_disposition
(** What a failed call proves about the requested effect, in replay's
    vocabulary. A local precondition failure, failure to open the session,
    or an explicitly marked pre-send failure proves the effect never began.
    Once the tool request has been sent, even a remote error response does
    not independently prove that no effect occurred. A call proves nothing
    more than these two, which is why the
    proof has two values and not {!Tool_result}'s three. Replay reads this
    as the execution's disposition and {!tool_result_of_call} reads the same
    proof as whether a retry is safe, so the two cannot disagree. *)

val call_error_to_string : call_error -> string

type call_projection = private
  { tool_result : Agent_core.Types.tool_result
  ; whole_text : string
      (** All the text of the result. Where the result is stored, [tool_result] has
          only its beginning and a marker. The text that the service addressed to the
          assistant alone is in it. *)
  ; model_artifact : Tool_output.artifact_ref option
      (** Complete model-visible result, already durable. [None] means the
          result is inline. Private received envelopes never enter this field. *)
  ; shared_view : Keeper_mcp_view.t option
  ; shared_images : Keeper_mcp_content.shared_image list
      (** Native images jointly addressed to the assistant and the user,
          only after a successful call and complete model projection. *)
  }

(** What a producer uses to describe a failure of its own kind through
    {!project}. The stores are the ones the success path writes through, so
    a failure's words are held to the same inline ceiling as an answer.
    [scope_failure] is the MCP challenge; a producer that never meets one
    leaves it unused. *)
type failure_tools =
  { failed_with :
      recoverable:bool ->
      error_class:Agent_core.Types.tool_error_class option ->
      compose:(string -> string) -> string -> (Agent_core.Types.tool_output, Agent_core.Types.tool_error) result
  ; scope_failure :
      post_send:bool -> credential:credential_place -> Mcp_client.scope_challenge ->
      (Agent_core.Types.tool_output, Agent_core.Types.tool_error) result
  ; failed :
      recoverable:bool ->
      error_class:Agent_core.Types.tool_error_class option ->
      string -> (Agent_core.Types.tool_output, Agent_core.Types.tool_error) result
  }

val project :
  ?resource_source:string ->
  base_path:string ->
  inline_ceiling_bytes:int ->
  accepts_image_input:bool ->
  retain_artifacts:(Tool_output.artifact_ref list -> unit) ->
  describe_failure:(failure_tools -> 'e -> (Agent_core.Types.tool_output, Agent_core.Types.tool_error) result) ->
  describe_retained_failure:(failure_tools -> string -> (Agent_core.Types.tool_output, Agent_core.Types.tool_error) result) ->
  (Mcp_client.tool_result, 'e) result ->
  call_projection
(** The model's view of one received answer, whatever producer asked for
    it: {!tool_result_of_call} and {!tool_result_of_read} are this with the
    two failures they have. A producer with another kind of failure calls
    this with how that failure reads, in [describe_failure], and how a
    failure to keep an answer reads, in [describe_retained_failure].

    [resource_source] names where a resource block of the answer comes from,
    in the words the model reads beside it and in the text fallback. It is
    an attached service's, {!Keeper_mcp_content.mcp_source}, unless a
    producer that carries bytes under the same shape names itself.

    The received answer is stored durably before anything is projected, and
    every stored root is handed to [retain_artifacts] as it is written. The
    inline ceiling, the stored artifact, the head block and the audience
    filtering are one code path for every producer. What reaches here is
    shown as it is: a producer whose answer may hold a secret redacts it
    first. *)

val tool_result_of_call :
  base_path:string ->
  inline_ceiling_bytes:int ->
  accepts_image_input:bool ->
  retain_artifacts:(Tool_output.artifact_ref list -> unit) ->
  (Mcp_client.tool_result, call_error) result ->
  call_projection
(** The model's view of one call. A transport or server failure is
    recoverable only when the failure proves the effect never began
    ({!effect_disposition_of_call_error}). An unknown outcome is not
    recoverable merely because the remote tool claims to be read-only.

    Received content, structured content and error flag are stored durably
    before projection. [retain_artifacts] registers every stored root with
    the exact execution owner; raw result references never enter model text
    or metadata. Audience filtering and native media projection are shared
    with replay. Native images require [accepts_image_input] and a supported
    MIME type. Other media become individually readable durable byte artifacts,
    owned by a public manifest containing only references this producer created.
    External declarations of either internal manifest or private receipt MIME
    are stored as ordinary binary bytes; their original MIME stays in the
    description and raw receipt and grants no retention authority.
    An exact manifest marker remains in both the fallback and authoritative
    blocks, so history alone retains those children after execution logs retire.
    A tool-reported error uses byte references for all visible media because
    its error carrier has no native blocks. Original MIME values stay in the
    model-facing descriptions. Text exceeding [inline_ceiling_bytes] becomes a reference to
    only model-visible text, present in both the summary and authoritative
    blocks beside native media. Storage or projection failure after receipt
    is nonrecoverable with unknown effect, never proof that the call had no
    effect. Transport error retry safety keeps its phase-based contract. *)

type read =
  | List_documents
      (** every document address the provider publishes *)
  | Read_document of { uri : string }
      (** the document at one address, named by the provider or by one of its
          tools *)

type read_error =
  | Read_refused of string
      (** No read was sent, and the same call will not answer until something
          outside it changes: this process has no clock to bound the request
          with, this Keeper holds no credential the service takes, or the
          service publishes no resources. Learning the last one opens a
          session, which is a request of its own. *)
  | Read_unavailable of string
      (** No read was sent, for a reason a later attempt may clear: a network
          blip, or a 5xx or 429 from the token endpoint while renewing. *)
  | Read_failed of { error : Mcp_client.error; credential : credential_place }
      (** The session did not open, the service answered and said no, or its
          answer could not be read. Which request failed is not kept: a read
          has no outcome to preserve, so one failure means the same before
          and after the request. *)

val run_read :
  transports:transports ->
  config:Workspace.config ->
  keeper_name:string ->
  provider:Keeper_oauth_provider.t ->
  account:Keeper_oauth_account.t ->
  read ->
  unit ->
  (Mcp_client.tool_result, read_error) result
(** One read of an attached provider's documents, as this Keeper's account
    there.

    The session is the one a tool call opens, with the same renewal: the
    token is renewed first when its expiry is near, and a credential the
    service refuses is renewed once and the read sent again wherever the
    refusal came from, because nothing was changed. No approval is asked and
    no catalog is compared: a read has no effect to authorize and no remote
    schema to check. A server that did not declare [resources] is asked
    nothing but the session: opening it is how masc learns that, and the
    read itself is not sent.

    The answer has the shape a tool answer has
    ({!read_answer_of_contents}, {!read_answer_of_listing}), so that
    {!tool_result_of_read} projects it the same way. *)

val read_answer_of_contents : Mcp_client_offer.contents list -> Mcp_client.tool_result
(** A [resources/read] answer in the shape a projection reads. Every item
    becomes the embedded resource block MCP defines for it, with its address,
    media type and the annotations the service put on it, so that a document
    addressed to the assistant alone reaches the model and not a person, and
    one addressed to a user alone reaches nobody's model: the document is
    named to the model, and a blob no runtime shows natively is kept as a byte
    artifact under its own address. The answer is not an error and carries no
    structured content. [text] is empty and the output contract the empty
    one: nothing on this path reads either. *)

val read_answer_of_listing : Mcp_client_offer.resource list -> Mcp_client.tool_result
(** A [resources/list] answer in the same shape: one text block holding every
    address as JSON, so an address is copied exactly. *)

val tool_result_of_read :
  base_path:string ->
  inline_ceiling_bytes:int ->
  retain_artifacts:(Tool_output.artifact_ref list -> unit) ->
  (Mcp_client.tool_result, read_error) result ->
  call_projection
(** The model's view of one read. The received answer and the document are
    kept and shown the way a tool answer is ({!tool_result_of_call}): held to
    [inline_ceiling_bytes], stored with its beginning as a block of its own
    when it is longer, filtered by audience. A read sends no media natively to
    the model: a document that is an image is a byte artifact the model reads
    by its address.

    Only the failure differs. A read changes nothing on the service, so no
    failure speaks of an effect or of a state to check, and every one is
    safe to send again. [recoverable] says whether the same call can answer
    later. *)

val for_turn : base_path:string -> keeper_name:string -> offering
(** Every attached provider's tools, for one turn.

    Reads the declarations through {!Keeper_oauth_declarations} -- the same
    reader the operator screens use, so what a Keeper can call and what a
    screen says it can call cannot disagree -- and then the catalog each one
    wrote down. A provider this Keeper never attached to contributes nothing
    and is not a problem; one whose catalog is unreadable is reported in
    [unusable] rather than passed over.

    A provider an operator switched off ({!Keeper_identity_switch})
    contributes nothing either, and is not [unusable]: nothing is broken,
    the identity screen says off, and the audit log says who threw the
    switch. An unreadable switch store marks every declared provider
    unusable rather than offering tools that may have been turned off.

    A provider with one connected account is offered as {!Only} that
    account. One with several is offered once, each tool {!Named_by_call}
    the accounts whose catalog lists it. Several is the count of accounts
    listed, so one whose catalog does not read still leaves the others
    {!Named_by_call}; it is reported as [<provider> as <account>]. A tool
    whose schema or read-only hint differs between accounts is offered as
    the most recently listed catalog has it: the call is checked against
    the service's own list before sending. A tool whose remote schema
    already takes {!account_parameter} is [unusable] when there are
    several. *)

type attached_service = {
  provider : Keeper_oauth_provider.t;
  choice : account_choice;
      (** The accounts this Keeper holds at the service, read whether their
          catalogs read or not. One account or several is this listing's
          count, not the count of catalogs that read. *)
  catalogs : (Keeper_oauth_account.t * catalog) list;
      (** The accounts whose catalog reads, in account order. *)
  unreadable : (Keeper_oauth_account.t * string) list;
      (** The accounts whose catalog does not read, each with why. *)
}

type service_state =
  | Unreadable_declaration of { id : string; problem : string }
  | Unusable of { provider : Keeper_oauth_provider.t; problem : string }
      (** Which services are switched off could not be read, or this
          Keeper's accounts at the service could not be listed. An unreadable
          switch store makes every declared service unusable, rather than
          offering tools an operator may have turned off. *)
  | Switched_off of Keeper_oauth_provider.t
      (** By an operator. Nothing is broken. *)
  | Not_attached of Keeper_oauth_provider.t
  | Attached of attached_service

val load_attached :
  base_path:string -> keeper_name:string -> provider:Keeper_oauth_provider.t ->
  first:Keeper_oauth_account.t -> rest:Keeper_oauth_account.t list -> attached_service
(** Read one enabled service for the accounts returned by {!attached_accounts}.
    The caller checks the service switch. A missing or unreadable catalog
    never makes calls meant for a named account go to another account. *)

val service_states : base_path:string -> keeper_name:string -> service_state list
(** Every declared service as this Keeper's turn finds it, in declaration
    order. A disk read of what was written down when each account attached,
    not a call to a provider. The whole read is one pool job. {!for_turn}
    offers tools from what is read here. *)

val offering_of_service : attached_service -> offering
(** The tools a turn offers from one attached service, and what it could not
    offer from it. *)

val read_admission :
  base_path:string ->
  keeper_name:string ->
  kept:(offered_tool list -> (offered_tool list, string) result) ->
  provider_id:string ->
  (account_choice * Keeper_oauth_provider.t, string) result
(** Whether a read can reach the service a call names, right now, and through
    which of this Keeper's accounts.

    A tool call is admitted by being offered: a switched-off service and a
    detached account leave no tool to call. A tool that takes the service's
    name from the model has to be admitted when it is called. A read reaches
    a service on the same terms as its tools in the turn: attached with a
    catalog that reads, not switched off, and with at least one tool the
    Keeper's profile keeps in the offering. The accounts the choice holds are
    the ones whose catalog reads, as they are for a tool call: a read that
    names an account whose catalog does not read is refused, not sent as
    another. [kept] narrows a service's offered tools to that selection, and
    is asked only when something depends on it. The error says why the
    service cannot be read and which services can. *)

type renewal_error =
  | Renew_transient of string
      (** the renewal failed for a reason a later attempt may clear (a network
          blip, a 5xx/429 from the token endpoint) *)
  | Renew_permanent of string
      (** the renewal cannot succeed without re-attaching the provider (a
          revoked refresh token, no registered client) *)

val renewal_error_message : renewal_error -> string
(** The human-readable reason, without the transient/permanent distinction. *)

type credential = private {
  access_token : string;
  attachment : Keeper_oauth_pending.attachment;
}
val renew_if_needed :
  attachment:Keeper_oauth_pending.attachment ->
  token_post:Keeper_oauth_post.t ->
  discover:
    (mcp_url:string ->
     (Keeper_oauth_discovery.t, Keeper_oauth_discovery.error) result) ->
  base_path:string ->
  keeper_name:string ->
  provider:Keeper_oauth_provider.t ->
  now:float ->
  access_token:string ->
  unit ->
  (credential, renewal_error) result
(** The access token to use right now, exchanged for a fresh one first if
    the stored expiry is inside the declaration's renewal window.

    Done where the token is read rather than on a timer. The only moment
    freshness matters is the moment before a call, and a Keeper nobody is
    running does not need a new credential -- a timer would mint one anyway
    and spend a refresh token to do it.

    A stored expiry that is missing or unreadable renews nothing: replacing
    a working credential on a guess costs the refresh token and gains
    nothing. A provider that rotates its refresh token has the new one
    written down; one that does not keeps what is on disk.

    A login without a refresh token cannot be renewed. Its token is the answer
    until the stored expiry; from that moment on the login is noted as ended
    and the answer is an error.

    A login that was renewed after [attachment] was captured, by this Keeper or
    by one that shares it, is not a failure: the answer holds the new token and
    the attachment it belongs to. One renewal of a login is asked for at a
    time, and once it is sent, cancelling the caller does not lose the answer. *)

val with_fresh_bearer_token :
  transports:transports ->
  config:Workspace.config ->
  keeper_name:string ->
  provider:Keeper_oauth_provider.t ->
  account:Keeper_oauth_account.t ->
  now:float ->
  (access_token:string -> [ `Ok of 'a | `Unauthorized | `Error of string ]) ->
  ('a * Keeper_oauth_pending.attachment, string) result
(** Invoke [f] with this Keeper's host-stored bearer token for [provider] and
    [account], refreshing proactively via {!renew_if_needed} and retrying once
    after a forced refresh if [f] reports [`Unauthorized].

    Returns the result alongside the {!Keeper_oauth_pending.attachment} token
    whose login still went on when [f] completed; if a concurrent disconnect,
    re-login, or keeper purge superseded that attachment while [f] ran, returns
    [Error] so callers never cache or return stale cross-account data. A renewal
    alone does not: it is the same account.

    The bearer token is passed only to [f] and never returned to the caller.
    Providers whose credential lives on a remote Keeper endpoint are refused. *)

type catalog_watch_error =
  | Watch_unavailable
  | Watch_changed
  | Watch_login_required
  | Watch_delegated
  | Watch_refused
  | Watch_discovery_failed

type catalog_watch = private {
  current : unit -> bool;
  listen :
    transport:Mcp_client_listen.transport ->
    max_frame_bytes:int ->
    resources:string list ->
    on_closing:(unit -> unit) ->
    on_event:(Mcp_client_listen.event -> bool) ->
    Mcp_client_listen.ending;
}

val catalog_watch_selection :
  config:Workspace.config -> keeper_name:string -> provider:Keeper_oauth_provider.t ->
  account:Keeper_oauth_account.t -> authorized:(unit -> bool) -> now:(unit -> float) ->
  (catalog * string, catalog_watch_error) result
(** Read the catalog and a fresh opaque selection for the host login.
    For an authorized operator account picker only. No remote call. *)

val prepare_catalog_watch :
  post:Mcp_client.post -> config:Workspace.config -> keeper_name:string ->
  provider:Keeper_oauth_provider.t -> account:Keeper_oauth_account.t ->
  discovered_at:float -> revision:string -> authorized:(unit -> bool) -> now:(unit -> float) ->
  (catalog_watch, catalog_watch_error) result
(** A read-only stream bound to the account whose catalog the operator
    selected. Recheck the active principal, service switch, credential and
    attachment on every send and observed event. The caller rechecks
    [current] on quiet streams as well. An expired bearer requires login.
    A watch never renews a credential or refreshes the catalog. *)

val identity_dirname : string
(** The directory {!identity_dir} names below [<base>/.masc]. *)
