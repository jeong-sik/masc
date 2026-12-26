(** A patch's judge, asked about one tool call (RFC
    a-patch-chooses-what-sits-in-an-agent-core-hook §2.3).

    The judge is a model with the instructions that its patch gives, and nothing
    else: no tools, no memory, no session. Its answer is one JSON value, read by
    {!verdict_of_json}. The models of its order are asked one after another
    ({!Exact_lane_slots.walk}), and the first that gives a verdict decides. *)

type verdict = (Patch_walk_laws.block_reason, string) Tool_cable_laws.verdict
(** The string is the judge's note to whoever acts on the verdict: the Keeper
    whose call it stops, or the person it leaves the call to. *)

type judgment =
  (Patch_walk_laws.block_reason, string, Patchbay_judges.silence) Tool_cable_laws.judgment

val ask
  :  ?runner:Keeper_lane_cli_oneshot.runner
  -> base_path:string
  -> keeper_name:string
  -> patch_id:string
  -> judge:Patchbay_judges.judge
  -> call_id:string
  -> tells_place:bool
  -> tells_results:bool
  -> turn:string
  -> call:string
  -> unit
  -> judgment
(** Asks the judge about [call], a tool call that Keeper [keeper_name] made in
    [turn] and that has not run. The calling fiber waits until a model gives a
    verdict or none is left to ask, and a cancellation of it ends the question.

    [call_id] names the call in the log, as the cable's passage record does.
    [turn] and [call] are JSON, with their secret values already masked.
    [tells_place]: whether [call] says where it leaves its words.
    [tells_results]: whether [turn] holds what its finished calls gave back.
    [runner] stands in for the official clients, as it does in
    {!Exact_lane_slots.walk}. *)

(** {1 What a judge answers} *)

val verdict_names : string list
(** Every value that [verdict] of the answer may have. The judge's prompt says
    what each one means. *)

val verdict_of_json : Yojson.Safe.t -> (verdict, string) result
(** Reads [{"note": …, "verdict": …}]. A verdict that stops the call or leaves
    it to a person needs a note that says something; the note of one that lets it
    run may be empty. [Error] says what is wrong with the answer and does not
    quote its values. *)
