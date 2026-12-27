(** Media admission for one runtime candidate and projection for each selected
    request. The caller retains the original input for other candidates. *)

type attempt_input = private
  { attempt_goal_blocks : Agent_core.Types.content_block list option
  ; attempt_initial_messages : Agent_core.Types.message list
  ; attempt_agent_core_checkpoint : Agent_core.Checkpoint.t option
  ; attempt_replay_prefix_projection : Keeper_replay_prefix.projection
  }
(** One candidate's dispatch view of the turn input. Media degrade
    projects the goal, the pre-turn history and the resumed checkpoint against
    the input capabilities of the runtime being dispatched; the caller's
    canonical history is never rewritten, and
    [attempt_replay_prefix_projection] restores a checkpoint taken on the
    projected prefix back onto it. Decided per attempt inside the lane walk,
    so two candidates with different capabilities receive different views of
    the same turn. *)

val canonical :
  goal_blocks:Agent_core.Types.content_block list option ->
  initial_messages:Agent_core.Types.message list ->
  agent_core_checkpoint:Agent_core.Checkpoint.t option ->
  attempt_input
(** Retains the original history and uses the identity replay projection. *)

type degradation = Dropped of (string * int) list | Projected of (string * int) list

val degradation_decision : runtime_id:string -> degradation -> Yojson.Safe.t
(** Operator evidence for the media omitted or converted to attachment readings. *)

val admit :
  input_source:Keeper_request_source.t ->
  ?project_media:
    (needs_projection:(Keeper_media_reading.kind -> bool) ->
     Agent_core.Types.content_block list ->
     Agent_core.Types.content_block list * (string * int) list) ->
  media_store:Agent_core.History.media_store ->
  project_images:
    (mode:Keeper_vision_ingest.mode ->
     Agent_core.Types.content_block list -> Keeper_vision_ingest.image_projection) ->
  keeper_name:string ->
  emit_runtime_manifest:
    (?status:string ->
    ?decision:Yojson.Safe.t ->
    Keeper_runtime_manifest.event_kind ->
    unit) ->
  goal_blocks:Agent_core.Types.content_block list option ->
  goal_metadata:Agent_core.Types.metadata ->
  initial_messages:Agent_core.Types.message list ->
  agent_core_checkpoint:Agent_core.Checkpoint.t option ->
  runtime_id:string ->
  Runtime_instance.t ->
  attempt_input
(** Agent Core Keeper history stays canonical until the request selects its
    range. Official clients and sessionless inputs project the input at admission.
    The original history retains its Stored sources. *)

val prepare_request :
  eager_images:Agent_core.Types.content_block list ->
  on_prepared:
    (required:Runtime_agent.required_modality list -> projected:(string * int) list -> unit) ->
  prepare_media:
    (needs_projection:(Keeper_media_reading.kind -> bool) ->
     Agent_core.Types.content_block list list -> Keeper_media_reading.prepared) ->
  project_images:
    (mode:Keeper_vision_ingest.mode ->
     Agent_core.Types.content_block list -> Keeper_vision_ingest.image_projection) ->
  Runtime_instance.t ->
  Keeper_history_projection.preparation
(** Prepare the selected request history against the admitted runtime. The
    whole selected bundle is checked on every request, including newly
    appended tool results. Read selected audio/documents once on the owning
    fiber, then reuse their captured outcomes for argument-prefix comparison.
    A later comparison cannot read a source outside that preparation.
    Native-capable requests prepare no readings. Selected image references
    are captured through the lane walk's projector and reused without another
    operation. Only images in [eager_images], the fresh current goal, keep
    the existing [Eager] mode. Selected duplicates of that same MIME/source
    share its captured reading, including older history occurrences; other
    history and new tool images use [Store_only]. This may change historical
    prefix bytes, which signed-reasoning validation must still inspect.
    [on_prepared] observes this selection once, after its first pure projection.
    [projected] counts audio/document occurrences converted to readings or
    explicit unavailable markers in that selected bundle, not distinct reader
    calls. Repeated prefix projections neither observe again nor perform I/O.
    The observation does not report a successful reading or provider dispatch.
    Only content blocks change; message occurrences
    and canonical history stay intact. *)

val takes_images_directly : Runtime_instance.t -> Agent_core.Types.message list -> bool
(** Whether a request over [messages] to this runtime carries its images as
    pixels: the branch of {!prepare_request} that captures no image reading.
    A request over fewer of these messages, or with fewer images, needs no
    more media kinds, so it takes its images as pixels too. *)

val retained_media_reader :
  ?source_reader:Keeper_media_reading.source_reader ->
  input_source:Keeper_request_source.t ->
  Keeper_media_reading.projector ->
  Keeper_client_tool_outbox.media_reader option
(** The lane's shared raw reader for retained host attachments. A Text
    carrier needs readings independently of native media capabilities.
    A sessionless input returns [None] and never reads its outbox media. *)
