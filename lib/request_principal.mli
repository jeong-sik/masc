(** Who an MCP request is: the caller {!Auth_gate} admitted, as the transport
    and the dispatcher read it
    (RFC-a-request-reads-its-bearer-once-at-the-door).

    Private, so a value always stands for an admission the gate made.
    [agent_name] and [role] are read off [caller]; no one passes them beside
    it. *)
type t = private
  { caller : Auth_gate.authenticated
  ; agent_name : string  (** {!Auth_gate.actor_of_principal} of the caller. *)
  ; role : Masc_domain.agent_role
        (** {!Auth_gate.tool_role}: an Admin's PAT is a [Worker] here, though
            [caller.role] says [Admin]. *)
  }

val of_caller : Auth_gate.authenticated -> t

(** The id of the session, PAT or credential the request came with. *)
val credential_id : t -> string
