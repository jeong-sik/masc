(** Prompt presets (#32777): a named snapshot of prompt overrides, keeper
    instructions, and runtime.toml routing (keeper assignments and the
    exact-output lanes), saved under [<base>/.masc/presets/<name>/] and
    restored from there.

    Prompt overrides are the surface a preset carries, not the managed
    prompt files: boot re-syncs those from the binary. *)

type 'a saved_setting =
  | Unrecorded
      (** The snapshot did not record this setting. Restore keeps the current
          declaration, including its absence, and does not invent a value. *)
  | Recorded of 'a option
      (** [Recorded None] explicitly removes the declaration; [Recorded (Some v)]
          restores [v]. Newly captured snapshots always record both settings. *)

type lane_owner =
  | Current_lane of Runtime_schema.exact_lane_owner
  | Unavailable_lane of string
      (** Preserved for inspection and re-saving, never written to runtime.toml. *)

val lane_key : lane_owner -> string

type lane =
  { owner : lane_owner
  ; enabled : bool
  ; slots : string list
  ; max_output_tokens : int saved_setting
  ; thinking : bool saved_setting
  }

type snapshot =
  { name : string
  ; description : string
  ; created_at : string
  ; prompt_overrides : Prompt_override_persistence.entry list
  ; instructions : (string * string) list
      (** keeper TOML file name, instructions. {!capture} takes the operator's
          Keepers only; a preset saved earlier or by hand may name others. *)
  ; assignments : (string * string) list  (** keeper name, runtime id *)
  ; lanes : lane list
      (** A job that lists steps is not here, and a restore does not change
          it: a preset keeps runtime ids. *)
  ; default_revisions : (string * string) list option
      (** Default body SHA-256 by prompt key. [None] means no recorded baseline. *)
  }

type manifest =
  { preset_name : string
  ; preset_description : string
  ; preset_created_at : string
  ; override_count : int
  ; override_keys : string list  (** Which prompts the preset overrides. *)
  ; keepers : string list
  ; assignment_count : int
  ; lane_count : int
  }

type listing =
  { presets : manifest list
  ; unreadable : (string * string) list
        (** Directory name, and why {!load} could not read that preset. *)
  }

type part_result =
  { applied : string list
  ; skipped : (string * string) list  (** key, reason *)
  }

type runtime_result =
  | Runtime_unchanged  (** No accepted routing change; the file was not touched.
                          Exclusions may still make this a partial restore. *)
  | Runtime_committed of Runtime.config_commit_receipt
      (** The replacement is visible. Retains durability, lock warnings and
          exact-output registry application; it is not a request to retry. *)
  | Runtime_failed of string

type default_comparison =
  | Defaults_unknown
  | Defaults_match
  | Defaults_differ of (string * string option * string option) list
      (** Prompt key, saved revision, current revision; absent means no default body. *)

val compare_defaults : snapshot -> default_comparison
val default_comparison_to_json : default_comparison -> Yojson.Safe.t

type restore_report =
  { restored : string
  ; autosave : string  (** the preset holding the state from before the restore *)
  ; prompt_overrides_result : part_result  (** takes effect at once *)
  ; instructions_result : part_result  (** takes effect at each keeper's next up *)
  ; runtime_result : runtime_result
  ; default_comparison : default_comparison
  ; preserved_lane_settings : (string * string) list
      (** Lane id and setting not recorded in the target, kept as currently declared. *)
  ; skipped_lanes : (string * string) list
      (** Lanes unavailable or refused by the runtime writer. Their current
          declarations and saved contents remain intact. *)
  ; skipped_assignments : (string * string) list
      (** Keeper assignments unavailable under the current capability catalog
          or refused by the runtime writer. The current
          assignment, including its absence, is preserved. *)
  }

val autosave_name : string
(** The one preset a restore writes the live state into before applying.
    Each restore replaces it, so it holds the state from before the latest
    restore and nothing older. *)

val is_valid_name : string -> bool
(** [[A-Za-z0-9._-]+], and neither "." nor "..". *)

val capture :
  base_path:string -> name:string -> description:string -> (snapshot, string) result
(** The live state as a snapshot. Fails when the name is invalid, the
    runtime.toml under [base_path] does not parse, or the authorization
    records cannot say whose Keepers these are. A keeper TOML that does not
    load, or declares no instructions, contributes no entry. Neither does one
    of a Keeper the log does not name the operator's: everyone who reads the
    workspace state reads a preset, and a person's instructions are private
    to them ({!Keeper_access.check}). *)

val instructed_keepers : string list -> string list
(** The Keepers whose instructions a preset folder of these files holds, by the
    names of the files. *)

val holds_anothers_words : string list -> (bool, string) result
(** Whether a preset folder of these files, by path below it, has instructions
    of a Keeper {!capture} would leave out as not the operator's. A file the
    manifest does not name counts, and so does one among the instructions that
    is no Keeper's. [Error]: the authorization records cannot say. *)

val save : base_path:string -> snapshot -> (unit, string) result
(** Writes the preset directory, replacing a preset of the same name. *)

val replace :
  base_path:string -> still:(unit -> bool) -> snapshot -> (bool, string) result
(** Replaces the preset of the same name when [still ()] says the one on disk
    is the one to replace. [Ok false]: it is not, and nothing was replaced.
    [still] runs under the lock every save and delete of a preset takes, so it
    may read the preset and must not save or delete one. *)

type create_error =
  | Invalid_name of string
  | Already_exists of string
  | Failed of { name : string; reason : string }

val create : base_path:string -> snapshot -> (unit, create_error) result
(** Publishes a new complete preset atomically only when its name is absent.
    An existing path, including an empty directory or dangling symlink, is
    preserved and reported as [Already_exists]. Does not replace a preset
    that appeared after a caller listed names or captured its snapshot. *)

val create_error_to_string : create_error -> string

type load_detail =
  | Preset_loaded of snapshot
  | Preset_invalid_name of string
  | Preset_not_found of string
  | Preset_unavailable of { name : string; reason : string }

val load : base_path:string -> string -> (snapshot, string) result

val snapshot_of_files : name:string -> (string * string) list -> (snapshot, string) result
(** The snapshot a preset folder of these files holds, by path below the
    folder. Reads nothing. *)

val load_detail : base_path:string -> string -> load_detail
(** Stat-validated cached load for detail surfaces (GraphQL [Query.preset]).
    Separates an invalid name, an absent preset directory ([Preset_not_found]),
    and a present but unreadable preset directory ([Preset_unavailable]).
    Reuses the list-cache generation so any save/create/delete/restore
    invalidates cached entries. *)
val list : base_path:string -> listing

val restore : base_path:string -> string -> (restore_report, string) result
(** Loads the named preset, saves the current state as {!autosave_name}
    over the previous one, then applies the loaded preset surface by surface.
    Restores of the same workspace are serialized across fibers, threads and
    processes from target loading through the last surface. The autosave of a
    later restore therefore cannot capture another restore's intermediate state.
    Restoring {!autosave_name} undoes the latest restore for the prompt
    overrides and the runtime assignments, which a restore sets exactly.
    Keeper instructions and exact-output lanes are written only for the
    keepers and lanes a preset holds, so a keeper that had no instructions
    keeps what the latest restore gave it, and a lane that restore added
    stays. The autosave then holds the state the undo replaced. An entry for a
    Keeper {!capture} leaves out is skipped with the reason. So is one whose
    definition does not load, or whose instructions changed after the autosave
    was taken: a restore writes over no instructions the autosave lacks.
    Lock admission, loading and the autosave can fail the whole call; each surface
    reports what it applied and what it skipped. An override that no
    longer renders under the prompt's current contract is skipped with that
    reason, as the boot-time restore would refuse it. One written against an
    older default body is applied. Runtime assignments and lane declarations
    that the current runtime writer refuses, and assignments unavailable under
    the current capability catalog, are reported separately and keep
    their current values. Accepted declarations still restore; no replacement
    runtime is inferred. A completed report survives a lock-release warning,
    which is logged; that warning must not cause the restore to be replayed. *)

module For_testing : sig
  val restore_lock_path : base_path:string -> string
  (** The production restore's stable workspace lock. Tests use its actual
      holder/waiter observation to coordinate overlapping calls. *)
  val commit_runtime_restore :
    observation:Runtime.config_observation -> string ->
    (Runtime.config_commit_receipt, string) result
  (** The production conditional writer used by preset restore. *)

  val restore_with_config_commit :
    commit:(observation:Runtime.config_observation -> string ->
      (Runtime.config_commit_receipt, string) result) ->
    base_path:string -> string -> (restore_report, string) result
  (** The production restore path with an injected runtime writer. Tests use
      the real writer with an injected parent-directory sync failure. *)
end

type delete_error =
  | Delete_invalid_name of string
  | Delete_not_found of string  (** no preset directory by that name *)
  | Delete_failed of { name : string; reason : string }
      (** the directory is there and removing it failed *)

val delete : base_path:string -> string -> (unit, delete_error) result
(** Removes the named preset directory without loading it first, so a preset
    listed as unreadable is removed the same way as one that loads.
    {!autosave_name} is a preset like any other here. *)

val delete_error_to_string : delete_error -> string

val runtime_text_with :
  current_assignments:(string * string) list ->
  current_lanes:lane list ->
  assignments:(string * string) list ->
  lanes:lane list ->
  string ->
  (string, string) result
(** The runtime.toml text with [\[runtime.assignments\]] set to
    [assignments] (rows for keepers in [current_assignments] but not in
    [assignments] are removed) and the [enabled] / [slots] /
    [max_output_tokens] / [thinking] of every lane whose values differ from
    [current_lanes] rewritten. A request setting the preset declares none of is
    removed from the lane table; an [Unrecorded] setting is kept unchanged.
    Unavailable lanes are skipped. A setting that already holds is not rewritten. Every other line is
    kept, including comment lines inside the arrays of lanes left alone.
    An edit that cannot be applied returns [Error]. Exposed for tests. *)

val runtime_of_text : string -> ((string * string) list * lane list, string) result
(** [\[runtime.assignments\]] and the exact-output lanes of a runtime.toml
    text, or the parse errors joined. Exposed for tests. *)

val manifest_of_snapshot : snapshot -> manifest
val manifest_to_json : manifest -> Yojson.Safe.t

val preserved_lane_settings : lane list -> (string * string) list
val skipped_lanes : lane list -> (string * string) list

val snapshot_to_json : snapshot -> Yojson.Safe.t
(** Everything a preset would change, named rather than counted.

    A manifest says "one override, ten keepers". That is not enough to decide
    whether to apply it: which override, and which ten. Restoring is the only
    way to find out, and restoring is the thing being decided. *)
val report_to_json : restore_report -> Yojson.Safe.t

val same_settings : snapshot -> snapshot -> bool
(** [same_settings saved current] compares the saved restore intent on the left
    with the current captured declarations on the right. An [Unrecorded]
    setting in [saved] accepts the current declaration; all other settings,
    including the complete set of currently supported lanes, must match.
    Unavailable lanes are excluded from comparison and reported as skipped.
    This is directional when
    the saved snapshot contains unrecorded settings. Snapshot metadata is ignored. *)
val source_directory : base_path:string -> snapshot -> string
val matches_saved_settings : base_path:string -> snapshot -> (bool, string) result
(** Compare fresh durable override, Keeper TOML and runtime files, over the
    Keepers {!capture} takes. An unreadable
    input makes the comparison unavailable. Does not change the live registry. *)

val presets_dirname : string
(** The preset directory below [<base>/.masc]. *)

val staging_dirname : string
(** The preset staging directory below [<base>/.masc]. *)
