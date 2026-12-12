(** Private coordinates of an Add-on output. A Join or stalled signal has a
    new event id, but each contributing reference still names its own native
    observation or confirmed action. Webhook bodies stay in the ingress store. *)
type origin =
  | Observation of { instance_id : string; sequence : int; output_id : string }
  | Completion

type t = private {
  event_id : string;
  pointer : Patchbay_first_class.payload_ref;
  origin : origin;
}

val observation_identity : instance_id:string -> sequence:int -> output_id:string -> string * string
(** The event id of the output and the revision shared by the commit. *)

val observation_output : Patchbay_signal.trigger_envelope ->
  (string * Patchbay_first_class.payload_ref,string) result
(** The declared output and its sole pointer, checked on admission and replay. *)

val observation : instance_id:string -> sequence:int -> event:Patchbay_signal.trigger_envelope ->
  (t,string) result
val completion : event:Patchbay_signal.trigger_envelope -> (t,string) result
val to_yojson : t -> Yojson.Safe.t
val of_yojson : Yojson.Safe.t -> (t,string) result
