(** Resolved runtime wire codecs: the runtimes, their admission, and the failover lanes. *)

val runtime_resolved_path : string

(** {1 What a Keeper can be put on} *)

type failover_lane = {
  id : string;
  runtime_ids : string list;
}

type runtime_option = {
  id : string;
  provider_id : string;
  provider : string;
  model : string option;
  declared_reasoning_effort : string option;
  is_local : bool;
  credential_state : Wire_account_usage.credential_state option;
  supports_image_input : bool option;
  supports_image_output : bool option;
}

type runtime_resolved_snapshot = {
  lanes : failover_lane list;
  runtimes : runtime_option list;
}

val decode_runtime_resolved :
  Yojson.Safe.t -> (runtime_resolved_snapshot, string) result
(** Reads GraphQL [Query.runtimeResolved] with one parse. A runtime whose
    credential state this client cannot read, or a lane without a runtime,
    fails the whole read. *)
