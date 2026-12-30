(** Exact Board visibility and post-kind wire conversions. *)

include module type of struct
  include Board_types
end

val visibility_to_string : visibility -> string
val visibility_of_string : string -> visibility option
val is_listed_visibility : visibility -> bool
(** Public and Internal posts can appear in a shared feed. A caller's
    right to open a Direct or Unlisted post does not extend this set. *)

val post_kind_to_string : post_kind -> string
val post_kind_of_string : string -> post_kind option

val classify_post_kind : post -> post_kind

val post_classification_reason : post -> string option

val post_matches_filters :
  exclude_system:bool -> exclude_automation:bool -> post -> bool
