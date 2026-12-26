(** Images for a runtime that cannot take them.

    A stored image becomes a text placeholder whose handle keys the raw bytes
    in the per-keeper {!Multimodal.Vision_artifact_store}, so the Keeper can
    read the pixels later with [keeper_analyze_image]. The placeholder names the
    format of the bytes, not the type that the block declared.

    - {!fallback_projector} reads each distinct eligible [Eager] image for
      the current attempt. A failed reading leaves that image's handle
      available and does not suppress the other readings.
    - {!evict_tool_result_images} does the same for an official-client tool
      result, without a provider call. *)

type mode =
  | Eager  (** run the vision sub-call now, embed the reading *)
  | Store_only  (** store + handle-only placeholder, no provider call *)

val eager_read_eviction_reason_of_outcome
  :  Keeper_vision_tool.vision_outcome
  -> string option
(** Metric reason projection for failed [Eager] vision sub-calls. [Vo_ok] has
    no error reason; every non-ok outcome maps to a finite eviction reason so
    provider failures, timeouts, invalid requests, and invalid structured
    responses do not collapse into one counter bucket. *)

val evict_tool_result_images
  :  ?base_path:string
  -> keeper_name:string
  -> Llm_provider.Types.content_block list
  -> Llm_provider.Types.content_block list
(** Official-client tool result, [Store_only]. A result bound for a
    runtime whose model cannot take images keeps its evidence: every inline
    [Base64] image is stored in the per-Keeper {!Multimodal.Vision_artifact_store}
    and the block is replaced by the same unread placeholder a projected
    request carries, so the model receives a 64-hex [artifact] handle that
    [keeper_analyze_image] reads. Url and file-id carriers pass through
    unchanged — the artifact-only tool cannot fetch them, so the caller's
    capability gate still refuses those fail-closed. Store failures surface
    the store-failed placeholder instead of re-admitting pixels, and both
    outcomes count in the same eviction metrics as request projection. *)

type image_projection =
  { blocks : Agent_core.Types.content_block list
  ; delegated_images : int
  }

val projectors_for_walk
  : ?base_path:string
  -> ?complete:Keeper_vision_tool.complete_fn
  -> media_store:Agent_core.History.media_store
  -> keeper_name:string
  -> unit
  -> exclude_runtime_ids:string list
  -> mode:mode
  -> Agent_core.Types.content_block list
  -> image_projection
(** One factory for the Keeper's answer walk. Each new exclusion list starts
    a separate attempt, including fresh artifact storage and failed reads.
    A successful API reading may be reused after selecting its reader again. *)

val fallback_projector
  : ?base_path:string
  -> ?exclude_runtime_ids:string list
  -> media_store:Agent_core.History.media_store
  -> keeper_name:string
  -> unit
  -> mode:mode
  -> Agent_core.Types.content_block list
  -> image_projection
(** One projector per candidate attempt. Unsupported inline images become durable
    artifact/read placeholders, including images nested in tool results.
    Repeated occurrences of a source in the same mode reuse the result.
    URL and file-id carriers become explicit unread reference text; this does
    not fetch them or claim that the artifact-only analyze_image tool can.
    Project the current goal with [Eager] before historical [Store_only] input.
    The original blocks remain available to later image-capable candidates.

    [exclude_runtime_ids] reaches {!Keeper_vision_tool.reader_for_walk} unchanged.
    The driver excludes the current candidate and the ones already tried.
    A later candidate may still be available for vision. *)

val error_reasons : string list
(** Every reason an image eviction can fail with. Closed by construction —
    the only producers are the store-path validations and the eager-read
    outcome mapping in this module. Health surfaces aggregate per-keeper
    vision errors by walking this list. *)

module For_testing : sig
  val fallback_projector :
    ?base_path:string -> ?exclude_runtime_ids:string list ->
    media_store:Agent_core.History.media_store ->
    read:
      (exclude_runtime_ids:string list ->
       Keeper_vision_tool.readable_image -> (string, string) result option) ->
    keeper_name:string -> unit -> mode:mode ->
    Agent_core.Types.content_block list -> image_projection
  (** Replace only the vision provider boundary; artifact storage and cache
      publication use the production path. Cancellation must propagate and
      leave the unfinished reading eligible for retry. *)
end
