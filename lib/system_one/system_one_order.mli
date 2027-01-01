(** An ordinary model order answering closed-choice questions. No account
    outside the named order can be called. Only the labels travel back to
    the caller. Neither confidence nor probabilities are inferred. *)

type t

val resolve : Runtime_account_access.host_account -> name:string -> (t, string) result
(** Freeze an order's admitted HTTP and official client slots. *)

val name : t -> string
(** The name captured at resolution, even if a later save changes the job. *)

type target =
  { destination_uri : string
  ; model : string
  }

val targets : t -> target * target list

val same_targets : t -> t -> bool
(** Same workspace, admitted slots in the same order, and the same
    published account and model bindings, including credentials. *)

type non_dispatch =
  | Policy_changed
  | Request_withdrawn
  | Local_failure of string
  | Account_held
  | Seats_full

val non_dispatch_detail : non_dispatch -> string

type withdrawal =
  { requested : unit -> bool
  ; await : unit -> unit
  }
(** A job may be withdrawn while its account is occupied. [await] returns
    only when [requested] has become permanently true. Neither interrupts
    a model already serving the request. *)

val check_dispatch :
  ?withdrawal:withdrawal -> is_current:(unit -> bool) -> unit -> (unit, non_dispatch) result
(** Recheck the job and, last, the destination grant before sending. *)

type slot_refusal = string Exact_lane_slot_outcome.unanswered
type refusal =
  | Before_dispatch of non_dispatch
  | Slot of slot_refusal

val slot_detail : slot_refusal -> string

type answer =
  { target : target
  ; response : System_one_types.eval_response
  ; request_body_sha256 : string
  ; passed : (target * refusal) list
  }

val ask :
  ?withdrawal:withdrawal ->
  is_current:(unit -> bool) ->
  clock:[> float Eio.Time.clock_ty ] Eio.Resource.t ->
  state:Yojson.Safe.t ->
  questions:(string * System_one_types.question) list ->
  t ->
  (answer, (target * refusal) * (target * refusal) list) result
(** A change of the decision policy ends a wait for an account and stops
    dispatch, including token measurement, on any remaining slot.
    A malformed answer advances to the next admitted slot. An HTTP receipt
    identifies its wire body. A client receipt identifies its submitted
    prompt including the schema. An order accepts choice questions only. *)
