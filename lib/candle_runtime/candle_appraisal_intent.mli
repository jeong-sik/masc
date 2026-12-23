(** Immutable Candle request snapshot for the existing Addon submission port.
    Creation is pure: it does not admit a worker, call a provider, persist data or
    authorize a payment. Only the rendered prompt becomes a model message. *)
type question
(** One judgment a payout needs, with everything the model is shown for it. *)
val question : identity:Candle_appraisal.identity -> prompt:string -> Candle_appraisal.request -> (question, string) result
(** Capture the original payout identity, stage, Relation task ID, model input,
    complete consumer schema and rendered prompt. Blank audit identifiers and
    prompts are refused. A changed input is a distinct question, never an
    overwrite of the old one. *)
type t
val attempt : question -> int -> t
(** One asking of the question, numbered from zero. The same attempt of the same
    question has the same request ID, and no other attempt has it
    ([Candle_payout_laws.named_by]). The worker's request does not carry the
    number. *)
val request_id : t -> string
val request : t -> Candle_appraisal.request
(** The original request retained for full domain decoding of an answer. *)
val to_worker_request : t -> Yojson.Safe.t
val submit_arguments : t -> Yojson.Safe.t
val read_arguments : t -> Yojson.Safe.t
