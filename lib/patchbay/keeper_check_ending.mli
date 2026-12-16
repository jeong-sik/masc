(** How a group check run ended, as its record keeps it and its event carries
    it (RFC a-production-template-brings-qualified-desks-and-typed-checks,
    D3).

    masc works out a failure's progress once, when the run ends, and the record
    of check runs ([Keeper_check_run_record]) holds it. The patchbay event
    ({!Patchbay_signal.trigger_fact}'s [Check_ended]) is made from the same
    value ({!event}) and leaves out only what the check wrote ({!words}). *)

type failed_steps = string Failure_progress_laws.items
(** The steps a failure names: at least one. *)

val step_names : failed_steps -> string list

(** What a failure's steps are beside its chain's earlier failures
    ([Keeper_check_chain]). *)
type progress =
  | First  (** No failure since the chain last passed counts before it. *)
  | Shrunk
      (** Its steps are a proper subset of those of the last failure that
          counts. *)
  | Unread
      (** The record did not read when the run ended, so its steps were
          compared with nothing. The failure does not count. *)

type stop =
  | By_check of string
      (** The command said so: a failure fixing will not mend. The reason is
          not blank. *)
  | Not_shrinking of { previous : failed_steps; current : failed_steps }
      (** The command failed at [current], and masc compared that with the last
          failure that counts, [previous]: it is no proper subset. *)

(** The command's verdict with its place in the chain. It is worked out once,
    when the run ends, and never again. *)
type verdict =
  | Passed
  | Failed of { steps : failed_steps; progress : progress }
  | Stopped of stop

(** An end that rings a jack: the definition's command ran to its end or past
    its limit. An end masc or a person caused (a cancel, a restart, a box
    that did not answer) is no value here. *)
type t =
  | Judged of verdict
  | Not_judged of string
      (** The command ended without a verdict; the text says what was wrong
          with its output. *)
  | Timed_out of { limit_sec : int }
      (** The command ran past the definition's [timeout_sec]. *)

val reason_text : string -> string
(** A reason as a sentence shows it: on one line and cut. *)

(** The end as its event carries it. A cable takes closed names and pointers
    and no prose (RFC a-patch-cable-connects-named-jacks-across-modules §3),
    so a reason is not here: {!words} has it, and it goes to a Keeper beside
    the event, as a deliberation's answer does. *)
module Event : sig
  type t =
    | Passed
    | Failed of { steps : failed_steps; progress : progress }
    | Stopped_by_check
    | Not_shrinking of { previous : failed_steps; current : failed_steps }
    | No_verdict
    | Timed_out of { limit_sec : int }

  val text : t -> string
  (** The end in words that follow the check's name: ["passed"],
      ["failed at schema, render"]. *)

  val to_yojson : t -> Yojson.Safe.t
  val of_yojson : Yojson.Safe.t -> (t, string) result
end

val event : t -> Event.t

val words : t -> string option
(** The reason of an end that has one, as {!reason_text} gives it: why the
    check said to stop, or what was wrong with its output. *)

val text : t -> string
(** {!Event.text} with the {!words} after it. The record has the reason
    whole. *)

val failed_steps_to_yojson : failed_steps -> Yojson.Safe.t

val failed_steps_of_yojson : Yojson.Safe.t -> (failed_steps, string) result
(** A JSON list of at least one step, each named once. Whether the definition
    has them is not checked. *)

val verdict_to_yojson : verdict -> Yojson.Safe.t
val verdict_of_yojson : Yojson.Safe.t -> (verdict, string) result
