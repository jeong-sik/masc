(** A hosted sample is admitted once per caller-chosen UUIDv7 in its
    workspace. Only the identifier, input digest and final verdict are stored.
    An unsettled receipt gives no authority to dispatch again, including after
    the server restarts. *)

type id
val fresh_id : unit -> id
val id_of_string : string -> (id, string) result
val id_to_string : id -> string

type t
val to_json : t -> Yojson.Safe.t
val of_json : expected:id -> Yojson.Safe.t -> (t, string) result
val matches_input : t -> Agent_core_sha256.t -> bool

type ticket
type admission = Fresh of ticket | Existing of t
type error = Different_input | Storage_unavailable

val find : root:string -> id -> (t option, error) result
(** Read the workspace receipt without creating a missing record. *)

val admit : root:string -> id -> input:Agent_core_sha256.t -> (admission, error) result
(** A fresh ticket follows a durable registration. Concurrent submissions
    and repeats read the original receipt or conflict on different input. *)

val finish : ticket -> success:bool -> (unit, error) result
(** Persist the verdict before acknowledging it to the client. *)
