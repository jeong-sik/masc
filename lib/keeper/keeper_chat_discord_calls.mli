(** The Discord calls of one turn: each checks the live recipient again just
    before it goes out, and all wait for the pause that a 429 asked for.

    Prior receipts stay intact if authorization changes between parts. *)

(** The requests themselves, bound to one channel and reply target. *)
type transport =
  { post :
      nonce:Discord_rest_client.nonce ->
      content:string ->
      (string, Discord_rest_client.error) result
      (** Create the message of the reply, and return its id. *)
  ; edit : message_id:string -> content:string -> (unit, Discord_rest_client.error) result
  ; delete : message_id:string -> (unit, Discord_rest_client.error) result
      (** Checks its own authority: the bot takes back its own message even
          where it may no longer write. *)
  ; send : content:string -> (unit, Discord_rest_client.error) result
  ; send_embed : Discord_rest_client.embed -> (unit, Discord_rest_client.error) result
  ; prepare_files :
      (files:Discord_rest_client.upload * Discord_rest_client.upload list ->
       (unit -> (string, Discord_rest_client.error) result, string) result)
        option
  }

type t

val create :
  ?now:(unit -> float) ->
  ?sleep:(float -> unit) ->
  ?clock:[> float Eio.Time.clock_ty ] Eio.Resource.t ->
  authorize:Discord_rest_client.authorization ->
  transport ->
  t
(** [sleep] stands in for the clock's. Without either, a write during a
    provider pause returns the refusal. *)

val withdrawn : Discord_rest_client.error -> bool
(** The recipient, or the proof that it may be written to, is gone. *)

val permitted :
  t ->
  (unit -> ('a, Discord_rest_client.error) result) ->
  ('a, Discord_rest_client.error) result

(** {1 Whether a request is out} *)

type flight
(** Shared by the calls whose interruption means the same. *)

val flight : unit -> flight

val in_flight : flight -> bool
(** After a cancellation: a request had gone out and its result never came. *)

(** {1 Writes of the reply}

    These wait out the full Retry-After and try once more after a fresh 429.
    {!delete} declines a long wait. *)

val deliver :
  ?wait:Discord_rest_client.rate_limit_wait ->
  t ->
  (unit -> ('a, Discord_rest_client.error) result) ->
  ('a, Discord_rest_client.error) result
(** For {!post} and {!edit}, which do not wait by themselves. *)

val send_text : t -> flight -> string -> (unit, Discord_rest_client.error) result
val send_embed :
  t -> flight -> Discord_rest_client.embed -> (unit, Discord_rest_client.error) result

val send_files :
  t ->
  flight ->
  files:Discord_rest_client.upload * Discord_rest_client.upload list ->
  (string, Discord_rest_client.error) result

val send_remark : t -> string -> (unit, Discord_rest_client.error) result
(** A message beside the reply. It is no evidence that the reply arrived. *)

val delete : t -> message_id:string -> (unit, Discord_rest_client.error) result

(** {1 The live draft} *)

val post :
  t ->
  flight ->
  nonce:Discord_rest_client.nonce ->
  content:string ->
  (string, Discord_rest_client.error) result

val edit :
  t -> flight -> message_id:string -> content:string -> (unit, Discord_rest_client.error) result

val preview_delay : t -> retire:bool -> float option
(** Whether the draft may change now, and after how many seconds. Ask before it
    is drawn. [retire]: text a reader sees has to go, so only the provider's
    pause can hold it. *)

val edit_preview :
  t ->
  flight ->
  retire:bool ->
  delay:float ->
  message_id:string ->
  content:string ->
  (unit, Discord_rest_client.error) result
(** After the delay that {!preview_delay} gave. *)

val remember_limit : t -> Discord_rest_client.error -> unit
(** Note the pause that a 429 asked for. The writes above do it themselves. *)

val preview_sent : t -> unit
val restart_preview : t -> unit
