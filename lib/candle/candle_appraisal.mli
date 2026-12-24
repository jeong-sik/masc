(** Closed appraisal requests. Only [input] reaches the model; payout identity
    and execution traces are audit metadata, never extra grading evidence. *)
type identity = { goal_id : string; request_id : string; verification_run_id : string }
type goal = { title : string; measure : Goal_measure.t; procedure : string }
type task = { task_id : string; title : string; keeper : string }
type relation = Related | Unrelated
type trace = { run_id : string; slot_id : string }
type task_relation = { task_id : string; relation : relation; trace : trace }
(** [Relation.task_id] identifies the original candidate for audit and request
    retention. [input] omits it, even when two candidates have the same title. *)
type request =
  | Grade of { goal : goal; grades : (Candle_grade.t * string) list }
  | Relation of { goal : goal; task_id : string; task_title : string }
  | Weights of { goal : goal; tasks : task list; keepers : string list; weight_max : int }
type decision = Grade_decided of Candle_grade.t | Relation_decided of relation
  | Weights_decided of (string * int) list
type answer = { decision : decision; trace : trace }
type error =
  | Transport_unavailable of string
  | Asked_again of string
      (** A lost judgment was asked for once more, and that attempt has no
          answer yet. The event that allowed it is used up. *)
  | Invalid_response of string
  | Execution_rejected of string
      (** An authentication, configuration or local admission refusal prevents
          the declared executions from serving this request, only some of its
          model slots refused the input, its outcome is unknown, or another
          Add-on installation than the present one took it. Keep the
          obligation pending and await a change event instead of replaying the
          same appraisal on a pulse. An unusable model *output* is
          [Invalid_response], not this variant. *)
  | Judgment_refused of { appraisal_id : string; detail : string }
      (** No model slot can take this input, so asking again comes out the same.
          The obligation ends with a typed failure that names the refused
          request. *)
type runner = identity:identity -> request -> (answer, error) result
val stage : request -> string
val input : request -> Yojson.Safe.t
val schema : request -> Yojson.Safe.t
val decode : request -> Yojson.Safe.t -> (decision, string) result
val decision_json : decision -> Yojson.Safe.t
val validate_weights : keepers:string list -> weight_max:int -> (string * int) list -> (unit, string) result
val trace_json : trace -> Yojson.Safe.t
val trace_of_json : Yojson.Safe.t -> (trace, string) result
val relation_json : task_relation -> Yojson.Safe.t
val relation_of_json : Yojson.Safe.t -> (task_relation, string) result
val grade_of_json : Yojson.Safe.t -> (Candle_grade.t, string) result
val as_int : Yojson.Safe.t -> (int, string) result

val error_to_string : error -> string
