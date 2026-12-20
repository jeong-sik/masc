(** Workspace ownership and cleanup for sessionless model requests.
    Each walk creates a new private base. An ACP host must exit before any
    of its folders can be removed. Roots have separate startup sweeps. *)
type root =
  | Slack_guests of { base_path : string; keeper_name : string }
  | Forks of { base_path : string }
  | Patch_walks of { base_path : string }
      (** [<masc_dir>/patchbay/walk-runs/<run id>]: one base per run of a
          patch walk, under the workspace, never under a Keeper's folder. *)

type kind = Guest | Fork | Patch

type walk_base = private string
type resolved_walk_base

val forks_dirname : string
(** ["keeper-fork-walks"], directly under [.masc]. *)

val base : root -> walk_id:string -> (walk_base, string) result
val leftover_walk_bases : root -> (walk_base list, string) result
val throwaway_keeper_name : kind -> walk_base -> string

type removal_error =
  | Config_dir_refused of string
  | Not_an_owned_directory of string
  | Io_failed of
      { path : string
      ; detail : string
      }

type acquisition_error =
  | Not_created of string * string
  | Unresolved of removal_error

type eviction_failure =
  | Close_raised of string
  | Child_not_reaped
  | Host_folders_left of Runtime_acp_client.folder_left * Runtime_acp_client.folder_left list

type cleanup_failure =
  | Walk_base_unresolved of removal_error
  | Eviction_failed of eviction_failure
  | Config_folders_left of removal_error * removal_error list
  | Walk_base_left of
      { path : string
      ; detail : string
      }

val resolve_walk_base : walk_base -> (resolved_walk_base, removal_error) result
val resolved_walk_base : resolved_walk_base -> walk_base
val canonical_walk_base : resolved_walk_base -> string
val removal_error_to_string : removal_error -> string
val cleanup_failure_to_string : cleanup_failure -> string
val remove_config_folders :
  config_dir:string option -> resolved_walk_base ->
  (unit, removal_error * removal_error list) result

val release_review_folders :
  config_dir:string option -> keeper_name:string -> canonical_base:string ->
  (unit, cleanup_failure) result
(** For a completion review's temporary root. Closes every ACP host started
    under [keeper_name], then removes the folder
    {!Keeper_native_cwd.base_folder} names for [canonical_base] under
    [config_dir]: every official-client workspace and HOME made for that
    root, whatever the Keeper. [canonical_base] is the [Unix.realpath] of the
    root. A host that did not close is [Eviction_failed], and nothing is
    removed after it; a folder that stayed is [Config_folders_left]. The root
    itself is the caller's. *)

val remove_walk_files :
  config_dir:string option -> resolved_walk_base -> (unit, cleanup_failure) result
(** For startup recovery under exclusive workspace ownership, after any
    previous server and its workers have exited. *)

val clean_up_with :
  evict:(unit -> Runtime_acp_client.close_outcome) -> config_dir:string option ->
  resolved_walk_base -> (unit, cleanup_failure) result

val with_workspace :
  config_dir:string option -> kind -> walk_base -> (resolved_walk_base -> 'a) ->
  ('a * (unit, cleanup_failure) result, acquisition_error) result
(** Protect creation and resolution together. Cancellation, including one
    during acquisition, cleans the workspace before leaving the caller. *)

module For_testing : sig
  val with_workspace :
    after_create:(unit -> unit) -> config_dir:string option -> kind -> walk_base ->
    (resolved_walk_base -> 'a) ->
    ('a * (unit, cleanup_failure) result, acquisition_error) result
end
