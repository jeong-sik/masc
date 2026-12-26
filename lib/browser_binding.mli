(** Authoritative connection in a browser command receipt. Page JSON cannot
    supply or overwrite this identity. An executed live receipt always names
    one concrete client and its transport. *)
type t
val of_client : Browser_selection.selected -> Browser_lane.client_info -> t
(** The identity of the browser the host chose from a worker snapshot. *)
val of_lane : Browser_selection.selected -> t
(** A lane-level selection that names no connection: the live lane answers
    without a client, as when it reclaims a refused ego task space. It
    reports the lane's ego task space transport and no Space. *)
val to_json : t -> Yojson.Safe.t
val selected : t -> Browser_selection.selected
val connection_fields : t -> (string * Yojson.Safe.t) list
val transport : t -> Browser_lane.live_transport
(** How the admitted connection reaches its browser. *)
val same_connection : t -> t -> bool
(** Route, transport and bound Space ID agree; a name change alone does not
    replace the connection. *)
val annotate : t -> Yojson.Safe.t -> Yojson.Safe.t
(** Replace every page-supplied source/lane/selection/connection field with the
    verified receipt values. Non-object payloads are left intact. *)
