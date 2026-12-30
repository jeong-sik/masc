(** The same browser observation on MCP and the concurrent private channel.
    Reading it never waits for a browser command's result. *)
val of_snapshot : observed_at:float -> Yojson.Safe.t ->
  (Lane_addon_types.output, string) result

(** Why a backend does not serve while the rest of the worker does. A
    connection that ended leaves one of these, so a caller never finds it gone
    without its reason. *)
type unavailable =
  | Ego_user_owned_name of { space : string; ids : int list; observed_at : float }
      (** The operator owns the Space: a name refused at startup, whose [ids]
          are the user-owned Spaces that matched it, or the Space the connection
          was bound to, whose task ended with Pages kept or by the operator. *)
  | Ego_space_missing of { space : string; space_id : int; observed_at : float }
      (** Ego no longer has the Space the connection was bound to: its task was
          finished, or ego dropped it. *)
  | Ego_end_unconfirmed of { space : string; space_id : int; observed_at : float }
      (** The end of the task was sent and no answer settled it. The end is not
          sent again and no Page is reached there, wherever the Space is. *)
val unavailable_to_json : unavailable -> Yojson.Safe.t
val unavailable_of_json : Yojson.Safe.t -> (unavailable, string) result

val publish_client : Browser_lane.client_info ->
  space_observation:Browser_ego_space_observation.t option ->
  space_presence:Browser_ego_space_observation.presence option -> Yojson.Safe.t
(** Add the cached SDK observation to the ordinary connection/activity row.
    No SDK calls. Foreign Space IDs and non-Ego connections publish [null]. *)

(** What a serving browser worker published: its connected clients. *)
type published = {
  clients : Browser_lane.client_info list;
  space_presence : (Browser_lane.client_id * Browser_ego_space_observation.presence) list;
  client_rows : Yojson.Safe.t list;
  (** The client rows as the worker sent them, for a caller that passes them on. *)
  unavailable : unavailable list;
}

val decode_snapshot : Yojson.Safe.t -> (published, string) result
(** Read a browser worker snapshot. Only a serving worker's snapshot reads;
    a retired worker and any other shape are errors. *)

val read : Lane_addon_types.output -> (published, string) result
(** Read back the observation {!of_snapshot} published, from the cached
    output of the browser installation, whose row the runtime has renamed
    under its instance and sequence. *)

(** A worker of this source serves a live connection. *)
val serves_live : Browser_lane.Backend.t -> bool

type live_conflict = Duplicate_client of Browser_lane.client_id | Duplicate_ego_space of Browser_lane.browser * int
val live_conflicts : Browser_lane.client_info list -> live_conflict list
(** Conflicting client IDs or multiple controllers of one native Space. Each
    browser numbers its Spaces itself, so the same number in another browser
    is another Space. *)
val conflicts_with : Browser_lane.client_info -> live_conflict -> bool
val conflict_message : live_conflict -> string

type client_observation = Observed_clients of Browser_lane.client_info list | Unobserved_clients
type ego_identity_knowledge
val ego_identity_knowledge :
  (Browser_lane.Backend.t * client_observation) list -> ego_identity_knowledge
(** Every live-source publisher can report an Ego controller under the current
    snapshot contract. An unreadable or unready live publisher can therefore
    hide a conflicting controller of its own browser's Spaces. It says
    nothing about another browser's. *)
val identities_known : ego_identity_knowledge -> Browser_lane.browser -> bool
val check_ego_identity : ego_identity_knowledge -> Browser_lane.client_info -> (unit, string) result
(** An Ego route requires all possible controllers' identities. Explicit
    non-Ego clients remain usable when another publisher is unreadable. *)

(** What several browser workers published, read as one, with each worker's
    source: unique live clients and unavailable backends of live workers. A
    worker that published nothing is [None]. The host chooses from this, and
    the lane rows read it. Live workers coexist; only actual client/Space
    conflicts are excluded, with metadata and presence filtered to the same
    client set. *)
val merge : (Browser_lane.Backend.t * published option) list -> published
