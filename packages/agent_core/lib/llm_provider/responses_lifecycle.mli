type response = private {
  id : string option;
  status : Responses_stop_reason.status;
  documented : bool;
}

val response : Yojson.Safe.t -> (response, string) result
val terminal : response -> bool
(** A uniquely identified Responses object with a documented terminal status. *)

val created_id : prior_id:string option -> Yojson.Safe.t -> (string option, string) result
val standalone_failure : Yojson.Safe.t -> bool
val event_response : event:string -> prior_id:string option -> Yojson.Safe.t ->
  (Yojson.Safe.t * response * bool, string) result
(** Read the nested response and check it against this stream's identity.
    The last value records whether the JSON itself named the SSE event. *)
