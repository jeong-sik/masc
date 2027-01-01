(** Host-owned webhook connections in a Lane installation declaration. No key
    bytes belong in this configuration or the worker's binding. *)
type protocol = Webhook_protocol.t =
  | Masc_v1
  | Standard_v1
  | Github_v1
  | Stripe_v1
  | Slack_v1
  | Discord_v1
  | Linear_v1
  | Hmac_sha256_v1
  | Vercel_v1
  | Bearer_v1
  | Cloudevents_v1
  | Cloudevents_hmac_v1
val protocol_to_string : protocol -> string
val inbound_only : protocol -> bool
val protocol_of_string : string -> (protocol, string) result
val is_dynamic_port_package : string -> bool
(** True for host-owned webhook/signal packages ([webhook], [signal-triggers])
    whose declared inbound/outbound bindings dynamically define Patchbay jacks. *)
type identity = Keeper of string | Installation
type direction = Inbound of { output_id : string }
  | Outbound of { action_id : string; destination : string }
type fork = Radio_panel of { guest : string }
(** An operator-declared private line. It does not grant a recipient
    access to a delivery or turn a shared cue into a question. *)

val supports_fork : identity:identity -> protocol:protocol -> bool
(** Inbound origins allowed to carry a fork declaration. Checked both at
    declaration time and when reading an authenticated delivery. *)

type t = private { id : string; identity : identity; direction : direction; secret_name : string; protocol : protocol; timestamp_tolerance_seconds : int option;
  fork : fork option;
      (** Only an installation's inbound masc_v1 connection can name a
          guest. With no declaration the delivery stays ordinary. *)
  deliver_when : Lane_webhook_condition.t;
      (** Only an inbound connection may declare one. A delivery that does not
          meet it is retained and never offered to Patchbay. *)
  turn_context : Lane_webhook_turn_context.t option;
      (** The inbound fields this connection offers as quoted turn input. *)
  event_key : Lane_webhook_event_key.t option
      (** Only an inbound connection may declare one. Without it, each delivery
          that names no ID is a new event. *) }
val parse : Yojson.Safe.t -> (t list, string) result
(** Strict array of connection objects. Unknown fields, duplicate IDs, unsafe
    path components and destinations with credentials, a fragment or a server
    that is not read as it is written fail. *)
val to_json : t -> Yojson.Safe.t
val identity_to_json : identity -> Yojson.Safe.t
val fork_to_json : fork -> Yojson.Safe.t
val is_one_segment : string -> bool
(** Whether a name can stand in a connection's address, and name the directory
    of an installation's keys. *)
val endpoint_prefix : string
(** What every {!endpoint_path} starts with, its last slash included. *)
val endpoint_path : installation_id:string -> binding_id:string -> string
(** The path a sender posts an inbound connection's events to. *)
val validate_ports : ?allow_dynamic_ports:bool -> run_id:string -> installation_id:string ->
  outputs:Lane_addon_types.output_ports -> action_ids:string list -> t list -> (unit, string) result
(** A bound port must belong to the package (unless [allow_dynamic_ports] is
    enabled for the dedicated webhook package) and identify a valid Patchbay
    output or action jack for the installation. *)

val outbound_action_ids : t list -> string list
(** Declared outbound action ports, unique and sorted. *)

val inbound_output_ids : t list -> string list
(** Outputs whose events are exclusively committed by authenticated host ingress. *)

val keeper_owner : t list -> (string option, string) result
(** One installation cannot combine different personal owners or personal and installation identities. *)
