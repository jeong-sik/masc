(** Lane cover images: the prompt, the generator, and what a run of it answered. *)

type lane_cover_generator = {
  is_available : unit -> bool;
  generate :
    base_path:string -> prompt:string -> (Agent_core_sha256.t * string, string) result;
      (** The stored image and the id of the runtime that made it. *)
}

val with_lane_cover_generator_for_test :
  lane_cover_generator -> (unit -> 'a) -> 'a
(** Temporarily override the process-level lane cover image generator while
    executing a callback, restoring the previous override via [Fun.protect]. *)

type generate_cover_success_view = {
  cover_url : string;
  runtime_id : string;
}

type generate_cover_outcome =
  | Generate_cover_ok of generate_cover_success_view
  | Generate_cover_unavailable of string
  | Generate_cover_validation_failure of string

val active_lane_cover_generator : unit -> lane_cover_generator

val generate_lane_cover : config:Workspace_utils.config -> title:string -> archetype:Graphql_patch_view.lane_archetype option -> generate_cover_outcome
