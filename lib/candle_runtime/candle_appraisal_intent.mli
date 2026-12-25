(** Immutable Candle request snapshot for the existing Addon submission port.
    Creation is pure: it does not admit a worker, call a provider, persist data or
    authorize a payment. Only the rendered prompt becomes a model message. *)
type appraiser = { installation : string; package : string }
(** Who is asked: an Add-on installation and the package it runs. The host keeps
    both with a request, so another one of either is another appraiser. *)
type question
(** One judgment a payout needs, with everything the model is shown for it. *)
val question : appraiser:appraiser -> identity:Candle_appraisal.identity -> prompt:string ->
  Candle_appraisal.request -> (question, string) result
(** Capture who is asked, the original payout identity, stage, Relation task ID,
    model input, complete consumer schema and rendered prompt. Blank audit
    identifiers and prompts are refused. A changed input or another appraiser is
    a distinct question, never an overwrite of the old one: only the worker of
    the appraiser that took an attempt can tell how it ended. *)
type t
val attempt : question -> int -> t
(** One asking of the question, numbered from zero. The same attempt of the same
    question has the same request ID, and no other attempt has it
    ([Candle_payout_laws.named_by]). The worker's request carries neither the
    appraiser nor the number. *)
val request_id : t -> string
val request : t -> Candle_appraisal.request
(** The original request retained for full domain decoding of an answer. *)
val to_worker_request : t -> Yojson.Safe.t
val submit_arguments : t -> Yojson.Safe.t
val read_arguments : t -> Yojson.Safe.t
