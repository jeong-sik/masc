(** The domain request and response of one HITL judgment. Exact-output candidate
    admission, execution and approval durability belong to [Hitl_summary_worker]. *)

val drop_thinking_blocks
  : ?keep_newest:int
  -> Yojson.Safe.t
  -> Yojson.Safe.t * int
(** The turn a request came from as whoever judges it is shown it: without the
    Keeper's own reasoning, but for the [keep_newest] blocks it wrote last (none
    by default), and how many blocks that left out. *)

val shown_to_judge
  :  reads_results:bool
  -> keep_newest:int
  -> Yojson.Safe.t
  -> Yojson.Safe.t * int
(** {!drop_thinking_blocks} for the question to a judge. Unless it [reads_results],
    what {!Keeper_gate_causal_context.for_judge} added to the turn is left out too:
    additional calls and their inputs, what the finished calls gave back, and
    the description of the called tool. *)

val instructions_key : string
(** The field of the bundle that holds what the Keeper is there to do: [keeper]
    and [group], as {!Keeper_declared_instructions.read} gives them. Absent when the
    judge may not read them, and when that gives none: then the log says why. *)

val instructions_told : Yojson.Safe.t -> Yojson.Safe.t option
(** What a bundle says there. *)

val request_context_told : Yojson.Safe.t -> Yojson.Safe.t option
(** The turn shown to the judge, after selecting and redacting its evidence. *)

val results_told : reads_results:bool -> Yojson.Safe.t -> bool
(** Whether a judge of this turn, as it was saved, is told where to read what the finished
    calls gave back: the judge may read it, and each call that {!shown_to_judge} leaves holds
    it. With no call there, whether the turn was saved with everything such a judge may read
    and none was left out. *)

val capture_context_bundle
  :  reads_results:bool
  -> entry:Keeper_approval_queue_rules_types.pending_approval
  -> Yojson.Safe.t * bool
(** The masked bundle and what {!results_told} says of its turn.

    Acquire the host-observed task/repository/execution facts and the Keeper's
    instructions, then the configured thinking retention when request context is
    present, and project the judgment bundle without further effects. Missing
    outer-turn context stays explicit as [partial_context]; the exact request
    input and any observed refusal survive.

    [reads_results]: what {!File_setting.judge_reads_instructions_and_results} says.
    Without it the bundle holds neither the instructions nor what {!shown_to_judge}
    leaves out.

    The worker captures this once before admitting a flow and retains the result
    for both HTTP candidates and CLI fallback. This function does not mutate the
    approval or authorize its effect. *)

val shared_first : Yojson.Safe.t -> Yojson.Safe.t
(** The same bundle in another order. What the questions of one turn share comes first:
    the Keeper, its instructions, the start of the turn, the calls that ended earlier. *)

val parse_summary
  : generated_at:float
  -> model_run_id:string
  -> Yojson.Safe.t
  -> (Keeper_approval_queue_rules_types.hitl_context_summary, string) result
(** Pure domain decoding with the current summary version and caller-owned
    generation time and exact run identity. Invalid judgment data remains an
    explicit error; it is never coerced into a default judgment. *)
