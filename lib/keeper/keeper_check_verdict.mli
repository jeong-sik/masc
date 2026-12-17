(** A check's verdict: the last line of the command's standard output (RFC
    a-production-template-brings-qualified-desks-and-typed-checks, D3).

    {v
{"result": "passed"}
{"result": "failed", "steps": ["render", "text-overlap"]}
{"result": "stopped", "reason": "secret string in page"}
    v}

    The line is read as a closed sum. Anything else is not a verdict, and
    the reason says why; it is never read as a default verdict. *)

type t =
  | Passed
  | Failed of Keeper_check_ending.failed_steps
      (** In the order the command named them: each named once, each one of the
          definition's [steps]. *)
  | Stopped of string
      (** A failure fixing will not mend, such as a leaked key. The reason is
          not blank. *)

val line_max_bytes : int
(** The longest line that can be a verdict. The run's record keeps what the
    line says whole, and a submission that names the run sends the record to
    the judge whole, so a line that repeats the page it checked is refused
    here. *)

val of_output : steps:string list -> string -> (t, string) result
(** Read the verdict on the last line of [stdout]. One line ending is the
    line's own, so ["...\n{\"result\":\"passed\"}\n"] is a verdict; output
    that ends in a blank line is not. The object holds exactly the fields its
    [result] names. [steps] are the definition's: a failed step outside them
    is not a verdict, and neither is a line over {!line_max_bytes}. The line is
    read by Yojson, which also takes comments and field names without
    quotes. *)
