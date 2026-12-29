(** System One core types and JSON codecs.
    Order answers carry only a label. Server answers carry their reported values. *)

type choice_question =
  { instructions : string
  ; criteria : (string * string option) list
  }

type score_question =
  { instructions : string
  ; criteria : string list
  }

type noul_question =
  { instructions : string
  ; criteria : (string * string) option (** Optional (true_meaning, false_meaning) *)
  }

type question =
  | Choice of choice_question
  | Score of score_question
  | Noul of noul_question

type choice_answer =
  { choice : string
  ; probabilities : (string * float) list
  ; confidence : float
  }

type score_answer =
  { score : float
  ; probabilities : (int * float) list
  ; confidence : float
  }

type noul_answer =
  { noul : float
  }

type answer =
  | Model_choice of string
  | Choice_answer of choice_answer
  | Score_answer of score_answer
  | Noul_answer of noul_answer

type usage =
  { input_tokens : int
  ; output_tokens : int
  }

type eval_response =
  { model : string
  ; answers : (string * answer) list
  ; usage : usage option
  }

val question_to_yojson : question -> Yojson.Safe.t
val request_to_yojson :
  model:string ->
  state:Yojson.Safe.t ->
  questions:(string * question) list ->
  Yojson.Safe.t

val answer_of_yojson : Yojson.Safe.t -> (answer, string) result
(** Rejects non-finite values in every numeric answer field, including
    confidence and probability maps, before they can enter durable JSON.
    Choice and score confidence must also be within [0, 1]. *)

val answer_to_yojson : answer -> Yojson.Safe.t
val eval_response_of_yojson : Yojson.Safe.t -> (eval_response, string) result
(** Usage is known only when both token counts are non-negative integers.
    Absent or malformed usage stays [None] without rejecting valid answers;
    it is never fabricated as a measured zero. *)

(** The closed option set of one [Choice] question. The request's criteria and
    the decoding of its answer are both built from this one value, so they
    cannot name different options. *)
type 'option choice_set

val choice_set :
  options:'option list ->
  label:('option -> string) ->
  describe:('option -> string option) ->
  ('option choice_set, string) result
(** [label] is the key the request sends for an option and the answer
    returns. [Error] when [options] is empty or two options share a label:
    a question with no option has nothing to ask, and a shared label would
    send one criteria key twice and read an answer back as whichever option
    came first. *)

val choice_of_set : instructions:string -> 'option choice_set -> question
(** A [Choice] question whose criteria are the set's [options], in order. *)

type 'option distribution =
  { reported_probabilities : ('option * float) list
  ; reported_probability_sum : float
  ; confidence : float
  }

type 'option decoded_choice =
  { choice : 'option
  ; distribution : 'option distribution option
      (** Present for the decision protocol. A model order returns the
          chosen label alone and makes no probability claim. *)
  }

val decode_choice :
  'option choice_set -> answer -> ('option decoded_choice, string) result
(** A model order must return one offered label. Only the local order
    adapter constructs [Model_choice]. The server decoder never accepts it.
    A server reply requires each declared option exactly once, finite values in [0, 1],
    and a selected option with positive maximal reported probability. Ties are
    valid. Confidence must be finite and within [0, 1]; it is not an acceptance
    threshold. The provider describes the sum as approximately one without a
    numeric tolerance. These are unmodified reported values, NOT a certified
    normalized distribution. The diagnostic sum uses declared option order,
    independent of JSON member order; reported values retain their original
    order. No normalization,
    rounding, sum tolerance or confidence policy is applied here. *)
