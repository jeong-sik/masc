(** A check's verdict: the last line of the command's standard output (RFC
    a-production-template-brings-qualified-desks-and-typed-checks, D3).

    {v
{"result": "passed"}
{"result": "failed", "steps": ["render", "text-overlap"]}
{"result": "stopped", "reason": "secret string in page"}
    v}

    The line is read as a closed sum. Anything else is not a verdict, and
    the reason says why; it is never read as a default verdict. *)

type failed_steps = string Failure_progress_laws.items
(** The steps a failure names: at least one. *)

val step_names : failed_steps -> string list

type t =
  | Passed
  | Failed of failed_steps
      (** In the order the command named them: each named once, each one of the
          definition's [steps]. *)
  | Stopped of string
      (** A failure fixing will not mend, such as a leaked key. The reason is
          not blank. *)

val of_output : steps:string list -> string -> (t, string) result
(** Read the verdict on the last line of [stdout]. One line ending is the
    line's own, so ["...\n{\"result\":\"passed\"}\n"] is a verdict; output
    that ends in a blank line is not. The object holds exactly the fields its
    [result] names. [steps] are the definition's: a failed step outside them
    is not a verdict. The line is read by Yojson, which also takes comments
    and field names without quotes. *)

val failed_steps_to_yojson : failed_steps -> Yojson.Safe.t

val failed_steps_of_yojson : Yojson.Safe.t -> (failed_steps, string) result
(** A JSON list of at least one step, each named once. Whether the definition
    has them is not checked. *)
