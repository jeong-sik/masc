(** One public game conversation per workspace, shared by MSX/DOS viewers,
    invited players, operators and Keepers. No private transcript is read.
    SQLite calls run off the Eio scheduler. Messages survive process restarts. *)
type speaker = Keeper | Participant
type message = {
  id : int; at : float; who : string; speaker : speaker;
  machine : Machine_lane.t; text : string;
}
type member = { name : string; speaker : speaker; machine : Machine_lane.t; seen_at : float }
type snapshot = { messages : message list; members : member list; has_more : bool }
type error = Invalid_request of string | Conflict of string | Unavailable of string
type operation = Join | Read of int option | Say of { message_id : string; text : string } | Leave
type action
val operation : action -> operation
(** What a parsed action does: join or leave the room, read its history before
    a message id, or say one message. *)
type change = {
  machine : Machine_lane.t;
  message_committed : bool;
  membership_changed : bool;
}

val history_page_size : int
val presence_seconds : float
val parse_action : Yojson.Safe.t -> (action, error) result
(** Strict object: action=[join|read|say|leave], client_id, machine=[msx|dos].
    [say] also requires message_id and text (1..4096 UTF-8 bytes).
    [read] accepts a positive [before] message id for older history.
    Only join renews presence. Read and say do not upsert membership. *)
type presence_operation = Join | Leave
val presence : action -> (presence_operation * string) option
(** The presence operation and its client identity, or [None] for Read/Say. *)
val perform : base_path:string -> who:string -> speaker:speaker -> now:float ->
  action -> (snapshot, error) result
(** Identity comes from the authenticated request/tool principal, never the body.
    An identical (actor, client_id, message_id) retry returns the existing
    message; reusing the id with different contents conflicts without a write. *)
val perform_with_change : base_path:string -> who:string -> speaker:speaker -> now:float ->
  action -> (snapshot * change, error) result
(** As {!perform}, with the actual transaction effects. Public per-name
    membership excludes seen_at. Expiry is measured from the previous committed
    action's public projection, so already-invisible raw-row cleanup is silent. *)
val read : base_path:string -> now:float -> before:int option -> (snapshot, error) result
(** Read only; does not renew presence. [None] reads the most recent page. *)
val snapshot_json : ?viewer:string -> snapshot -> Yojson.Safe.t
(** Authenticated transports supply their verified viewer identity; it is
    response metadata and is never persisted as part of the shared history. *)
val snapshot_of_json : Yojson.Safe.t -> (snapshot, string) result
(** Decode an HTTP snapshot without treating malformed/unavailable data as an empty room. *)
val view_of_json : Yojson.Safe.t -> (string * snapshot, string) result
(** Decode the authenticated viewer and snapshot together. Missing viewer
    identity is an error, never inferred from message text or ordering. *)
val error_message : error -> string

val dirname : string
(** The Play directory below [<base>/.masc]. *)
