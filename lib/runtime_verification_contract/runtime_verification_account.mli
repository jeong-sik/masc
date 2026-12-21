(** Account verification over HTTP. A recorded runtime can only follow a
    successful challenge for that runtime. The person never receives the
    server's private failure detail. *)

type recorded = Made | Existing

type outcome =
  | Recorded of recorded
  | Refused of { code : Runtime_verification_contract.code; message : string }

type t = private
  { runtime_id : string
  ; selected_model : string
  ; observed_model : string option
  ; response : bool
  ; tool_called : bool
  ; tool_roundtrip : bool
  ; outcome : outcome
  }

val path : string
val reply_timeout_s : float
(** Transport wait including client startup and teardown around the exchange. *)

val all_of_recorded : recorded list
val recorded_name : recorded -> string
val status_name : t -> string
val code_name : Runtime_verification_contract.code -> string

val recorded_json : runtime_id:string -> recorded -> Yojson.Safe.t
val of_json :
  provider_account_id:string -> model:string -> Yojson.Safe.t -> (t, string) result
(** [model] is the declaration key sent in the request. Both the report
    and any recorded runtime must belong to this request. *)
