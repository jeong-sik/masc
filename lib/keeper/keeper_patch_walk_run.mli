(** One run of a walk a patch names (RFC a-patch-cable-runs-a-named-keeper-walk
    §3.4, §3.6; §6 layer 1). The walk runs on its host Keeper's runtime as a
    sessionless {!Keeper_turn_driver.run_patch_walk}, on a base of its own
    under [<masc_dir>/patchbay/walk-runs], with the lookup tools of
    {!Keeper_patch_walk_tools} and nothing else. The base is removed when the
    run ends, however it ends. {!Patchbay_walk_host} calls this. *)

type answer = string
(** The walk's visible answer, never blank. *)

type pool
(** The runs that may go at once in this server. A run past the bound waits
    for a running one to end; it does not fail. *)

val pool : unit -> pool
(** Bounded by [runtime.toml] [[patch_walks]] [max_concurrent]
    ({!Env_config_keeper.KeeperPatchWalks.max_concurrent}). *)

val system_prompt :
  instructions:string ->
  persona:string ->
  memory:Keeper_patch_walk_memory.t option ->
  string
(** The walk's [instructions], then [<persona>] around its host Keeper's
    instructions, then [<keeper_memory>] around [memory], joined by a blank
    line (§3.6). A blank part, and the memory of a walk without one, are left
    out. The event is never part of it: it goes in the user message. *)

type finished =
  { outcome : answer Patch_walk_laws.outcome
  ; cleanup : (unit, Keeper_isolated_walk.cleanup_failure) result
      (** Whether the run's base and its client folders were removed. A
          failure leaves them to the startup {!sweep}; the outcome stands. *)
  }

type error =
  | Review_not_run
      (** {!Patch_walk_laws.after_walk} asked for a review: the walk names
          a reviewer and answered. No review runs yet (§6 layer 2), so the
          draft is dropped and the caller ends the walk failed. *)

val run :
  pool:pool ->
  config:Workspace.config ->
  patch_id:string ->
  Patchbay_walks.walk ->
  memory:Keeper_patch_walk_memory.t option ->
  event:string ->
  record_tool_call:(Keeper_patch_walk_tools.call -> unit) ->
  (finished, error) result
(** Runs [walk] once on the text of [event], with [memory] when the walk
    keeps one: the memory read when the walk was taken, never read again
    here. The walk's [keeper] must be a
    registered operator Keeper with a runtime; its persona and [always_allow]
    are read the way its own turns read them, once the run has its slot of
    [pool], so a run that waited starts on what they are then. The run's
    ending maps to
    {!Patch_walk_laws.walk_end}:
    - a complete, non-blank visible answer: [Walk_answer];
    - a host that is not an operator Keeper or has no runtime, and a lane
      whose every candidate refused the walk
      ({!Keeper_patch_walk_ending.of_failure}): [Walk_refused], which
      {!Patch_walk_laws.after_walk} decides as [Failed Runtime_refused];
    - every other ending: [Walk_crashed], decided as [Failed Walk_error].
    Must run in an Eio fiber. *)

val sweep : base_path:string -> (unit, string) result
(** Removes the run bases a previous server left under [base_path], with
    their client folders. For startup, before any walk runs. *)

module For_testing : sig
  type host

  val host :
    name:string -> runtime_id:string -> persona:string -> keeper_always_allow:bool -> host

  val pool : max_concurrent:int -> pool

  val run :
    ?drive:
      (workspace:Keeper_isolated_walk.resolved_walk_base ->
       system_prompt:string ->
       goal:string ->
       tools:Agent_core.Tool.t list ->
       (answer option, Keeper_turn_driver.patch_walk_failure) result) ->
    ?memory:Keeper_patch_walk_memory.t ->
    pool:pool ->
    base_path:string ->
    config_dir:string option ->
    patch_id:string ->
    host:(unit -> host) ->
    Patchbay_walks.walk ->
    event:string ->
    record_tool_call:(Keeper_patch_walk_tools.call -> unit) ->
    (finished, error) result
  (** {!run} with [host] in place of reading the walk's Keeper, called once
      the run has its slot, and [drive], when given, in place of the model
      run. [drive] answers [Ok (Some text)] for a complete visible answer and
      [Ok None] for a run that ended without one. *)
end
