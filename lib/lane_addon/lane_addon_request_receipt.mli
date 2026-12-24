(** Immutable host observer intents. Payload interpretation and fresh matching
    against the actual registry belong to the original domain owner. *)
type receipt = private {
  observed_at : float;
  payload : Yojson.Safe.t;
  digest : string;
}
val make : observed_at:float -> payload:Yojson.Safe.t -> (receipt, string) result
(** Canonical object payload and finite nonnegative first observer wall time.
    This time is not an inferred model start or measured provider duration. *)
val to_json : receipt -> Yojson.Safe.t
val of_json : Yojson.Safe.t -> (receipt, string) result
(** Exact fields and a digest recomputed from the entire time/payload pair. *)
type stage = Request_progress_laws.observer_stage = Registration | Completion
type ('receipt, 'digest) event_of = ('receipt, 'digest) Request_progress_laws.note =
  | Intended of stage * 'receipt  (** What a registry is about to be told. *)
  | Recorded of stage * 'digest  (** The registry took the receipt with this digest. *)
type event = (receipt, string) event_of
type 'receipt publication_of = 'receipt Request_progress_laws.publication =
  | Unobserved
  | Pending of 'receipt
  | Acknowledged of 'receipt
type publication = receipt publication_of
type 'receipt notes_of = 'receipt Request_progress_laws.notes = private
  { registration : 'receipt publication_of; completion : 'receipt publication_of }
type t = receipt notes_of
(** What the registry was told of one request. Only
    [Lane_addon_request_progress.append] adds to it. *)
val event_to_json : event -> Yojson.Safe.t
val event_of_json : Yojson.Safe.t -> (event, string) result
