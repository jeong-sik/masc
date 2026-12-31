(** One run of a walk a patch names. The walk runs on its host Keeper's
    runtime as a sessionless {!Keeper_turn_driver.run_patch_walk}, on a base
    of its own under [<masc_dir>/patchbay/walk-runs], with the lookup tools of
    {!Keeper_patch_walk_tools} and nothing else. A walk that names a reviewer
    and answers is followed by that reviewer's run, on a base of its own
    too. Each base is removed when its run ends, however it ends.
    {!Patchbay_walk_host} calls this. *)

type answer = string
(** The walk's visible answer, never blank. *)

type outcome = private (answer, float) Patch_walk_laws.outcome
(** How a run ended. Only this module makes one, and only from
    {!Patch_walk_laws.after_walk}, {!Patch_walk_laws.after_review} and
    {!Patch_walk_laws.connector_answer_outcome}: an [Answered_reviewed] read from
    a {!finished} is an answer its review passed. Read it with
    [(outcome :> (answer, float) Patch_walk_laws.outcome)]. The time is the one
    a provider stated, in Unix seconds. *)

type reviewer =
  { walk : Patchbay_walks.walk
      (** The walk that reviews, as its patch declares it. *)
  ; memory : Keeper_patch_walk_memory.t option
      (** The memory the reviewer is given, read when the walk was taken. *)
  }

type pool
(** The runs that may go at once in this server. A run past the bound waits
    for a running one to end; it does not fail. The walks that open pages
    ({!Patch_walk_laws.opens_sites}) are counted on their own: they can go on
    for long, and the review of a guest's answer waits for one of the others. *)

val pool : unit -> pool
(** Bounded by [runtime.toml] [[patch_walks]] [max_concurrent] and
    [browser_max_concurrent] ({!Env_config_keeper.KeeperPatchWalks}). *)

val system_prompt :
  instructions:string ->
  persona:string ->
  memory:Keeper_patch_walk_memory.t option ->
  string
(** The walk's [instructions], then [<persona>] around its host Keeper's
    instructions, then [<keeper_memory>] around [memory], joined by a blank
    line. A blank part, and the memory of a walk without one, are left
    out. The event is never part of it: it goes in the user message. *)

type finished =
  { outcome : outcome
  ; cleanup : (unit, Keeper_isolated_walk.cleanup_failure) result
      (** Whether every base of the run and its client folders were removed:
          the walk's, then the review's. The first one left is reported. A
          failure leaves them to the startup {!sweep}; the outcome stands. *)
  }

val run :
  pool:pool ->
  config:Workspace.config ->
  patch_id:string ->
  run_id:string ->
  Patchbay_walks.walk ->
  memory:Keeper_patch_walk_memory.t option ->
  reviewer:reviewer option ->
  event:string ->
  record_tool_call:(Keeper_patch_walk_tools.call -> unit) ->
  finished
(** Runs [walk] once on the text of [event], with [memory] when the walk
    keeps one: the memory read when the walk was taken, never read again
    here. A walk that opens pages does so in a browser task space of its own
    ({!Keeper_patch_walk_look.session}), named after [run_id] and closed when
    the walk ends. [run_id] is the same when a new server starts a run again
    that the stopped one left. The walk runs on the order of models its
    [runtime] names, or on its host's. The walk's [keeper] must be a
    registered operator Keeper with a runtime; its persona and [always_allow]
    are read the way its own turns read them, once the run has its slot of
    [pool], so a run that waited starts on what they are then. The run's
    ending maps to
    {!Patch_walk_laws.walk_end}:
    - a complete, non-blank visible answer: [Walk_answer];
    - a run its settings do not allow: [Walk_refused], which
      {!Patch_walk_laws.after_walk} decides as [Failed Runtime_refused]. The
      host is not an operator Keeper, has no runtime, has no meta this binary
      reads or a profile that is missing or wrong; the walk names a [runtime]
      that is not set up; the walk's tools could not be made; or every
      candidate of the lane refused the walk
      ({!Keeper_patch_walk_ending.of_failure}). An operator has to mend it;
    - an input too large for the model: [Walk_too_large], decided as
      [Failed (Input_too_large _)];
    - a lane that can take the walk only after a time a provider stated:
      [Walk_held], decided as [Failed (Provider_held until)];
    - a stop the provider stated as final for this input: [Walk_stopped],
      decided as [Failed (Model_stopped _)];
    - every other ending: [Walk_crashed], decided as [Failed Walk_error]. The
      same walk may end otherwise if it is run again. A host whose meta or
      profile file could not be read ends here.

    A walk that names no reviewer ends there. One that names a reviewer and
    answered is reviewed in the same slot of [pool], and nothing of the draft
    is in the outcome unless the review passed it:
    - [reviewer] must be the walk [walk]'s [review] names. The reviewer runs
      once, on its own [keeper], read as the walk's host was. Its system
      prompt is {!system_prompt} over its own instructions, its host's
      persona and its own memory. Its user message is the event and the
      draft, in the wording of [keeper.patch_walk_review.message].
    - Its tools are those {!Patch_walk_laws.stage_tools} offers the review
      stage: {!Keeper_patch_walk_verdict} first, then the reviewer's own
      lookups. A lookup is recorded with [record_tool_call] as the walk's
      are.
    - The run's ending maps to {!Patch_walk_laws.review_end}, which
      {!Patch_walk_laws.after_review} decides. A run that ended its turn
      ({!Keeper_patch_walk_ending.review_turn}): [Review_verdicts] of every
      verdict the tool recorded, so exactly one [Pass] is
      [Answered_reviewed], one [Block] is [Blocked], none is
      [Failed Review_no_verdict] and more than one is
      [Failed Review_many_verdicts]. They are all the verdicts of the
      candidate that ended the turn: a lane candidate that recorded one and
      then failed ends the lane, so that review failed, as below. A direct
      API candidate is followed by another only while no candidate has
      collected an assistant turn, and a verdict call comes after one. An
      official client is followed by another only while it has entered no
      tool whose effect is possible, and the verdict tool is one.
    - A reviewer that recorded a verdict and then closed its turn with no
      content ended its turn too
      ({!Keeper_patch_walk_ending.ended_saying_nothing}), though the run
      reports that empty turn as a failure: [Review_verdicts] of what it
      recorded.
    - A review its settings do not allow is [Review_refused], decided as
      [Failed Review_runtime_refused]: a reviewer host as for the walk; no
      [reviewer], or one [walk] does not name; tools or a message that could
      not be made; a lane whose every candidate refused.
    - An input too large for the reviewer and a stated wait are
      [Review_too_large] and [Review_held], decided as for the walk.
    - Every other ending is [Review_crashed], decided as
      [Failed Review_error]: a run cut before its turn ended, whatever it
      had recorded, a model's stop included, since the next review reads
      another draft; and a lane that failed otherwise.
    Must run in an Eio fiber. *)

val review_connector_answer :
  pool:pool ->
  config:Workspace.config ->
  patch_id:string ->
  reviewer:reviewer ->
  event:string ->
  draft:answer ->
  record_tool_call:(Keeper_patch_walk_tools.call -> unit) ->
  finished
(** Reviews [draft], the reply to a connector user. [reviewer] is the
    walk the Keeper's connector answer cable names in the patch [patch_id], and
    [event] is the request it answers. The reviewer runs once, as {!run} runs
    the reviewer of a walk's answer, on a slot of [pool] of its own.
    {!Patch_walk_laws.connector_answer_outcome} decides on its end: only
    [Answered_reviewed] lets [draft] go. Must run in an Eio fiber. *)

val sweep : base_path:string -> (unit, string) result
(** Removes the run bases a previous server left under [base_path], with
    their client folders. For startup, before any walk runs. *)

module For_testing : sig
  type host

  val host :
    name:string -> runtime_id:string -> persona:string -> keeper_always_allow:bool -> host

  val pool : max_concurrent:int -> pool
  (** [max_concurrent] for either kind of walk. *)

  val space_name : walk:Patchbay_walks.walk -> run_id:string -> string

  val run :
    ?drive:
      (workspace:Keeper_isolated_walk.resolved_walk_base ->
       system_prompt:string ->
       goal:string ->
       tools:Agent_core.Tool.t list ->
       (Keeper_patch_walk_ending.walk_turn, Keeper_turn_driver.patch_walk_failure) result) ->
    ?review_drive:
      (workspace:Keeper_isolated_walk.resolved_walk_base ->
       system_prompt:string ->
       goal:string ->
       tools:Agent_core.Tool.t list ->
       (Keeper_patch_walk_ending.review_turn, Keeper_turn_driver.patch_walk_failure) result) ->
    ?session:Keeper_patch_walk_look.session ->
    ?memory:Keeper_patch_walk_memory.t ->
    ?reviewer:reviewer ->
    ?reviewer_host:(unit -> host) ->
    pool:pool ->
    base_path:string ->
    config_dir:string option ->
    patch_id:string ->
    host:(unit -> host) ->
    Patchbay_walks.walk ->
    event:string ->
    record_tool_call:(Keeper_patch_walk_tools.call -> unit) ->
    finished
  (** {!run} with [host] in place of reading the walk's Keeper, called once
      the run has its slot, and [drive], when given, in place of the model
      run. [drive] answers what {!Keeper_patch_walk_ending.answer} reads from a
      run that succeeded. [review_drive] stands in
      for the reviewer's model run the same way, and [reviewer_host] for
      reading the reviewer's Keeper; without it the reviewer runs on
      [host]. *)

  val review_connector_answer :
    review_drive:
      (workspace:Keeper_isolated_walk.resolved_walk_base ->
       system_prompt:string ->
       goal:string ->
       tools:Agent_core.Tool.t list ->
       (Keeper_patch_walk_ending.review_turn, Keeper_turn_driver.patch_walk_failure) result) ->
    reviewer:reviewer ->
    reviewer_host:(unit -> host) ->
    pool:pool ->
    base_path:string ->
    config_dir:string option ->
    patch_id:string ->
    event:string ->
    draft:answer ->
    record_tool_call:(Keeper_patch_walk_tools.call -> unit) ->
    finished
  (** {!review_connector_answer} with [review_drive] in place of the reviewer's
      model run and [reviewer_host] for reading its Keeper. *)
end
