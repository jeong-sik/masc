(* These answers make a person's Keeper and give it one
   of their Runtimes in the authorization log. *)

(** The Keeper routes of the localhost preview (plan D1-5): a person makes a
    Keeper, gives it one of their Runtimes, and lists their Keepers. The
    records are those of {!Authz_keeper}, and {!make} also writes the definition
    the engine starts the Keeper from ({!Person_keeper_declaration}). The
    preview command judges the request with {!Auth_preview.keeper_owner} and
    hands the person here. A turn of a Keeper made here runs through
    {!turn_path} (plan D2-8), which the server answers.

    A Keeper or a Runtime of another person is answered as one that is not
    there (404), so the answer does not say whose it is. A Keeper name is a
    person's own: two persons can each make a Keeper of one name, and each
    reads and runs their own (issue #51073).

    A Keeper made here runs its turns under a policy of its owner that allows
    the [autonomous] and [direct] channels; the Runtime it is given and that
    Runtime's Self grant limit the rest. *)

(** [/api/v1/auth/keepers]: [GET] is {!list}, [POST] is {!make}. *)
val keepers_path : string

(** [/api/v1/auth/keepers/assign]: [POST] is {!assign}. *)
val assign_path : string

(** [/api/v1/auth/keepers/readers]: [POST] is {!set_readers}. *)
val readers_path : string

(** [/api/v1/auth/keepers/turn]: [POST] runs one turn of the person's Keeper
    on the Runtime they gave it ([Server_preview_keeper_turn], plan D2-8). *)
val turn_path : string

(** [/api/v1/auth/keepers/conversation]: [POST] starts a new conversation of
    the person's Keeper and [GET] reads what was asked and answered
    ([Server_preview_keeper_conversation], plan S1b-3). *)
val conversation_path : string

(** [/api/v1/auth/keepers/conversation/], followed by the id of a
    conversation: [DELETE] deletes the person's conversation of that id
    ([Server_preview_keeper_conversation.delete], plan S1b-3c). *)
val conversation_entry_prefix : string

(** The id the log keeps a person's Keeper under: the name its owner chose. For
    a text that is no id, the error is the sentence that says why; a route
    answers it 400. Only the name of a new Keeper has to be a
    {!Keeper_id.Keeper_name} ({!make}). *)
val keeper_id_of : string -> (Authz_types.Keeper_id.t, string) result

(** A 200 JSON
    [{"keepers": [{"keeper_id":...,"engine_name":...,"runtime_id":...,"readers":...}]}]:
    the Keepers the person owns, each with its {!Authz_types.Engine_name},
    the [name] its events carry on the observer stream, the Runtime of
    its latest assignment or [null], and who reads it
    ({!Authz_keeper_event.readers_to_string}). *)
val list : Authz_state.t -> Authz_types.User_id.t -> Login_routes.answer

(** What a server reads of a body for {!make}: room for the longest instructions
    however the client escapes them. *)
val max_make_body_bytes : int

(** The body is [{"keeper_id": <name>}], a name of the Keeper grammar
    ({!Keeper_id.Keeper_name}) or one a Keeper of the person already has, with
    ["instructions"] and ["activation_mode"]
    (["on_demand"] or ["autonomous"]) when the person chooses them. The
    defaults are {!Person_keeper_declaration.default_instructions} and
    {!Person_keeper_declaration.default_activation_mode}. When new, a fresh
    installation-wide unique {!Authz_types.Engine_name} is drawn for the
    Keeper: ["kp-"] and 16 random bytes in hex, 35 bytes, short enough to be a
    Board id. A Keeper of that name which another person made does not count.

    A 200 JSON [{"keeper_id":...,"record":...,"definition":...}]. [record] is
    ["made"], or ["existing"] when the person made the Keeper before.
    [definition] is ["written"], or ["existing"] when the Keeper had one with
    every value the request chose. The engine starts the Keeper on a later
    supervisor sweep; this answer does not say that it did.

    - 400: the body is not that, the instructions are longer than 12 KiB, or
      the engine would refuse them. Nothing is recorded.
    - 409: the Keeper has a definition with another value than the request
      chose. The definition stays. When this request made the Keeper and
      another one defined it first, the answer says so.
    - 503: the zone cannot be trusted ({!Login_routes.zone_uncertain}), or the
      Keeper is recorded and its definition could not be read or written.
      Making it again writes a missing one. *)
val make
  :  Authz_zone.t
  -> Authz_types.User_id.t
  -> base_path:string
  -> body:string
  -> Login_routes.answer

(** The body is [{"keeper_id": <name>, "runtime_id": <id>}]. A 200 JSON
    [{"keeper_id":...,"runtime_id":...,"record":"assigned"}], or ["existing"]
    when the Keeper already has that Runtime. The creation form adds
    ["if_unassigned":true] last. In that case a different Runtime already
    connected returns 409 without replacing it. A 404 means that the Keeper
    or the Runtime is not the person's. A zone that cannot be trusted gives
    the 503 of {!make}. *)
val assign : Authz_zone.t -> Authz_types.User_id.t -> body:string -> Login_routes.answer

(** The body is [{"keeper_id": <name>, "readers": "owner_only"}] or
    ["shared_pool"] in place of ["owner_only"] (RFC
    keeper-events-reach-their-readers D6). In the shared pool every credential
    that holds [CanReadState] reads the Keeper's private records in full,
    tool results included, while the owner is active. A 200 JSON
    [{"keeper_id":...,"readers":...,"record":"set"}], or ["existing"] when
    the Keeper already has those readers; a 404 when the Keeper is not the
    person's, and the 503 of {!make} for a zone that cannot be trusted. *)
val set_readers : Authz_zone.t -> Authz_types.User_id.t -> body:string -> Login_routes.answer
