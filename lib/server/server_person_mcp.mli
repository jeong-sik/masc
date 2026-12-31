(* Answers MCP requests for whoever a credential names.
   What a tool does it does as the principal of that credential. *)

(** The MCP endpoint of a person on the account server (plan S1b-1).

    A person's MCP client posts one JSON-RPC message to {!path} with their
    personal access token, and gets one JSON answer. The endpoint keeps
    nothing between two requests:

    - It issues no [Mcp-Session-Id] and reads none. The caller of a request
      is the principal that {!Auth_gate.decide} gives for the credential of
      that request, and no name, header or session id in the request changes
      it. A token that was revoked, or a person who was disabled, is refused
      from the next request on.
    - A notification gets a 202 with no body.
    - The endpoint answers only while the engine starts
      ({!Server_routes_http_common}), and the tool list is the engine's. A
      [tools/list] request therefore waits for the engine and gets the whole
      list. A client replaces the tools it holds with the list it is given,
      so the few tools of this endpoint, given as the list, took the others
      away from every client that listed during a restart (#60566). A client
      that stops waiting keeps the tools it holds.
    - [initialize] says the list changes, and a [subscriptions/listen] request
      (MCP 2026-07-28) opens the stream the ready server opens. When the
      engine is ready it carries [notifications/tools/list_changed], so a
      client that stopped waiting lists the tools again without reconnecting.
      A client of an earlier revision has no such stream here: its [GET]
      stream waits for the engine. If it stops waiting for its first list, it
      has no tools until it connects again.

    The methods are [server/discover], [initialize], [ping], [tools/list],
    [tools/call] and [subscriptions/listen]. A tool calls the function that the person's route
    calls, with the judgment that route makes, so the endpoint lets nothing
    through that the route refuses.

    The tools, each with its route and the judgment of that route:
    - [masc_whoami]: [GET /api/v1/auth/whoami], [Read_auth]
    - [masc_my_runtimes]: no route of its own; [Query.providerAccounts] reads
      the same view, [Manage_own_provider] ({!Auth_preview.person})
    - [masc_my_keepers], [masc_my_keeper_create], [masc_my_keeper_assign],
      [masc_my_keeper_readers]: [GET] and [POST /api/v1/auth/keepers],
      [POST /api/v1/auth/keepers/assign] and
      [POST /api/v1/auth/keepers/readers], [Manage_own_keeper]
      ({!Auth_preview.keeper_owner}). A PAT whose scope lacks the effect is
      refused, and a Keeper or a Runtime of another person is answered as
      one that is not there.
    - [masc_my_keeper_turn]: [POST /api/v1/auth/keepers/turn],
      [Manage_own_keeper] with the namespace of the person and the token
      that authenticated the request ({!Auth_preview.keeper_turn_caller}).
      The scope of a PAT must cover the turn: its Runtime, the [Direct]
      channel, and the effects [invoke_model] and [use_tool]
      ({!Authz_keeper_turn.decide}). The request stays open until the
      Runtime answers or {!Server_preview_keeper_turn} gives the turn up, and
      the result is the JSON of that route.
    - [masc_my_keeper_conversation_new]:
      [POST /api/v1/auth/keepers/conversation], [Manage_own_keeper] with the
      namespace of the person ({!Auth_preview.keeper_turn_caller}). It starts
      no client, so the scope of a PAT needs no more than that effect.
    - [masc_my_keeper_conversation]:
      [GET /api/v1/auth/keepers/conversation], [Manage_own_keeper] and
      [Read_auth] ({!Auth_preview.keeper_conversation_reader}): a PAT needs
      [manage_own_keeper] and [read_state]. The arguments are the query of
      that route.
    - [masc_my_keeper_conversation_delete]:
      [DELETE /api/v1/auth/keepers/conversation/<id>], [Manage_own_keeper]
      with the namespace of the person ({!Auth_preview.keeper_turn_caller}).
      It starts no turn, so the scope of a PAT needs no more than that
      effect. [conversation_id] is the id the path ends in.
    - [masc_my_patches], [masc_my_patch_jacks], [masc_my_patch_save],
      [masc_my_patch_delete]: no route; GraphQL's [Query.patchbay],
      [Mutation.savePatch] and [Mutation.deletePatch] judge the same way.
      The caller must hold [CanReadState] to read
      ({!Auth_preview.patch_reader}) and [CanBroadcast] to save or delete
      ({!Auth_preview.patch_writer}): a PAT needs [read_state] and
      [use_tool]. {!Server_person_patches} answers, and a save or a deletion
      goes through {!Patchbay_patch_store}. A save may name what it
      replaces: [create_only] nothing, or [expected_revision] the patch as
      the caller read it. [module] of [masc_my_patch_jacks] is optional. *)

(** [/mcp]. *)
val path : string

(** The most bytes of one message. *)
val max_message_bytes : int

(** Whether [name] is one of the person-scoped MCP tools ([masc_whoami],
    [masc_my_*]) owned by this endpoint. *)
val is_person_tool : string -> bool

(** JSON tool definitions for the person-scoped MCP tools, for merging into
    the unified [POST /mcp] [tools/list] catalogue (D3). *)
val tool_definitions_json : unit -> Yojson.Safe.t list

(** The installation the endpoint answers for: the zone, where a tool that
    makes or changes a record of the person commits it, the environment of
    the process, from which a turn starts the client, the workspace base
    path, under which the account homes are, and the switch a
    [subscriptions/listen] stream runs on, so the stream does not hold the
    connection that brought it. *)
type installation =
  { zone : Authz_zone.t
  ; env : Eio_unix.Stdenv.base
  ; base_path : string
  ; sw : Eio.Switch.t
  }

(** What a request is judged with: one snapshot the zone could be trusted
    for, the time, and what the server read of the credential. *)
type caller =
  { trusted : Authz_zone.trusted
  ; now_ms : int
  ; gate : Auth_gate.request
  }

type answer =
  { status : Httpun.Status.t
  ; headers : (string * string) list  (** Lowercase names, with [cache-control: no-store]. *)
  ; body : string
  }

(** The answer to the message [body] of an admitted [caller].

    - An [Accept] that does not take both [application/json] and
      [text/event-stream], or MCP routing headers that disagree with the
      body: a 400 with a JSON-RPC error.
    - A message that {!Mcp_request_admission.admit} refuses: its answer.
    - A notification: a 202 with no body.
    - A request: the result of its method. A tool that the caller may not
      use, or whose arguments its definition does not take, answers a tool
      result with [isError], and so does a tool whose route function refuses.

    The status is 200, but a 400 or a 404 where the single-user endpoint
    gives one: an error with a null id, and on a revision that selects its
    protocol per request an error that the revision maps to a status. *)
(** Dispatch a single person-scoped [tools/call] JSON-RPC request and return
    its JSON-RPC response payload, for unified [POST /mcp] routing (D3). *)
val call_tool_jsonrpc
  :  installation
  -> caller
  -> id:Yojson.Safe.t
  -> params:Yojson.Safe.t option
  -> Yojson.Safe.t

(** A [subscriptions/listen] request the endpoint takes: the subscription id
    its notifications carry, the notification types it gets
    ({!Mcp_subscriptions.honoured_filter}), and the headers of the stream. *)
type listen =
  { subscription_id : Yojson.Safe.t
  ; filter : Mcp_transport_protocol.subscription_filter
  ; stream_headers : (string * string) list
  }

type reply =
  | Answer of answer
  | Listen of listen
      (** The caller serves the stream with {!Server_mcp_listen_stream.serve}.
          A listen request whose [notifications] object the specification
          refuses is an [Answer] with the error. *)
  | Tool_list
      (** A [tools/list] request the endpoint takes. The caller answers it
          with the engine's list once the engine is ready. *)

val answer : installation -> caller -> Httpun.Request.t -> body:Mcp_request_body.t -> reply
