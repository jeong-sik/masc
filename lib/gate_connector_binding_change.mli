(** Bind or unbind one connector row. [POST /api/v1/gate/connector/bind] and
    [.../unbind] and the operator tools [masc_gate_connector_bind] and
    [masc_gate_connector_unbind] call these, so a row changes the same way
    from either path.

    The request is the route's body ({!Gate_connector_binding_request}).
    Connectors report every failure as a string; a missing row and a changed
    owner are two fixed strings, read here once and given back as variants. *)

type bind_error =
  | Bind_invalid of string  (** The request does not parse; nothing ran. *)
  | Bind_keeper_unreadable of string
      (** The Keeper registry could not be read; nothing ran. *)
  | Bind_unknown_keeper of string  (** No Keeper has this name; nothing ran. *)
  | Bind_failed of string  (** The connector refused or failed the write. *)

type unbind_error =
  | Unbind_invalid of string  (** The request does not parse; nothing ran. *)
  | Unbind_not_found  (** No row is bound to the target; nothing ran. *)
  | Unbind_owner_changed
      (** The row belongs to a Keeper other than [keeper_name]; nothing ran. *)
  | Unbind_failed of string  (** The connector failed the removal. *)

val bind :
  config:Workspace.config ->
  actor_name:string ->
  (module Channel_gate_connector.S) ->
  Yojson.Safe.t ->
  (Yojson.Safe.t, bind_error) result
(** Bind the row the request names to its Keeper and return the connector's
    status after the change. The Keeper must exist. *)

val unbind :
  actor_name:string ->
  (module Channel_gate_connector.S) ->
  Yojson.Safe.t ->
  (Yojson.Safe.t, unbind_error) result
(** Remove the row the request names, only while [keeper_name] owns it when
    the request gives one, and return the connector's status after it. *)
