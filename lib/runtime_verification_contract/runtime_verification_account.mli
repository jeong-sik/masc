(** Account verification over HTTP. A recorded runtime can only follow a
    successful challenge for that runtime. The person never receives the
    server's private failure detail. *)

(** What one check asks of an account. A value nobody chose is sent as [null]. *)
type request =
  { provider_account_id : string
  ; model : string  (** The name the service calls the model. *)
  ; effort : string option  (** [None] leaves the depth to the service. *)
  ; thinking : bool option
      (** The on/off switch of an HTTP model that has one. [None] sends none. *)
  }

val request_json : request -> Yojson.Safe.t
val request_of_json : Yojson.Safe.t -> (request, string) result
(** Takes the four members and no other. Whether the account can be asked for
    this is the server's to say. *)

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
val of_json : Yojson.Safe.t -> (t, string) result
(** The answer to the request it came back on. The server spells the id of the
    runtime, so a reader compares the two ids of an answer with each other, and
    makes none itself. *)
