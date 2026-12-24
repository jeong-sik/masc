(** Prompt presets (#32777): a named snapshot of prompt overrides, keeper
    instructions, and what runtime.toml says of the Keepers' orders and the
    internal jobs, saved under [<base>/.masc/presets/<name>/] and restored
    from there.

    Prompt overrides are the surface a preset carries, not the managed
    prompt files: boot re-syncs those from the binary. *)

type snapshot =
  { name : string
  ; description : string
  ; created_at : string
  ; prompt_overrides : Prompt_override_persistence.entry list
  ; instructions : (string * string) list
      (** keeper TOML file name, instructions. {!capture} takes the operator's
          Keepers only; a preset saved earlier or by hand may name others. *)
  ; assignments : (string * string) list
      (** keeper name, and the order or the runtime it walks *)
  ; lanes : Runtime_models_edit.job list
      (** The internal jobs the file says something of, none of them by
          runtime id. *)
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

type runtime_commit =
  { receipt : Runtime.config_commit_receipt
      (** The replacement is visible. Retains durability, lock warnings and
          exact-output registry application; it is not a request to retry. *)
  ; comments_lost : bool
      (** As {!Runtime.models_edit}: restoring the autosave does not bring them
          back either. *)
  }

type runtime_result =
  | Runtime_unchanged
      (** The file says already what the preset holds, and was not touched. *)
  | Runtime_committed of runtime_commit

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
    runtime.toml under [base_path] does not parse or names the runtimes of a
    job, or the authorization records cannot say whose Keepers these are. A
    keeper TOML that does not load, or declares no instructions, contributes
    no entry. Neither does one of a Keeper the log does not name the
    operator's: everyone who reads the workspace state reads a preset, and a
    person's instructions are private to them ({!Keeper_access.check}). *)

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

type restore_error =
  | Settings_not_saved of Runtime.models_edit_error
      (** runtime.toml does not take what the preset holds of it, or was saved by
          somebody else in between. Nothing was changed: not the file, not a
          prompt, not the instructions of a Keeper, and {!autosave_name} is the
          one of the restore before. *)
  | Restore_failed of string
      (** The preset does not load, the state from before cannot be kept, or the
          last {!autosave_name} could not be put back. The file, the prompts and
          the instructions are as they were. *)
  | Restore_unfinished of string
      (** runtime.toml holds the settings of the preset, and what came after that
          failed. The prompts and the instructions were not restored.
          {!autosave_name} holds the state from before. *)

val restore_error_to_string : restore_error -> string

val restore : base_path:string -> string -> (restore_report, restore_error) result
(** Loads the named preset, keeps the current state as {!autosave_name} over the
    previous one, saves the settings of runtime.toml, and then applies the prompt
    overrides and the instructions one by one. When the settings are not saved,
    the previous {!autosave_name} takes its name back, also when an exception
    ended the save before runtime.toml changed.
    Restores of the same workspace are serialized across fibers, threads and
    processes from target loading through the last surface. The autosave of a
    later restore therefore cannot capture another restore's intermediate state.
    Restoring {!autosave_name} undoes the latest restore for the prompt
    overrides, the runtime assignments and the jobs of MASC, which a restore
    sets exactly ({!jobs_back_to_default}). Keeper instructions and the jobs of
    add-ons are written only for those a preset holds, so a keeper that had no
    instructions keeps what the latest restore gave it. The autosave then holds
    the state the undo replaced.
    An entry for a Keeper {!capture} leaves out is skipped with the reason. So
    is one whose definition does not load, or whose instructions changed after
    the autosave was taken: a restore writes over no instructions the autosave
    lacks.
    Assignments and jobs are one save of the model settings, judged as a save
    from the models screen is: when one of them is refused, so is the restore.
    The prompt overrides and the instructions report what they applied and what
    they skipped. An override that no longer renders under the prompt's current
    contract is skipped with that reason, as the boot-time restore would refuse
    it. One written against an older default body is applied.
    A completed report survives a lock-release warning, which is logged; that
    warning must not cause the restore to be replayed. *)

module For_testing : sig
  val restore_lock_path : base_path:string -> string
  (** The production restore's stable workspace lock. Tests use its actual
      holder/waiter observation to coordinate overlapping calls. *)
  val commit_runtime_restore :
    on_replaced:(unit -> unit) ->
    observation:Runtime.config_observation -> Runtime_models_edit.change list ->
    (runtime_commit, Runtime.models_edit_error) result
  (** The production conditional writer used by preset restore. It calls
      [on_replaced] as soon as runtime.toml holds the new text. *)

  val restore_with_config_commit :
    commit:(on_replaced:(unit -> unit) ->
      observation:Runtime.config_observation -> Runtime_models_edit.change list ->
      (runtime_commit, Runtime.models_edit_error) result) ->
    base_path:string -> string -> (restore_report, restore_error) result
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

val runtime_of_text :
  string -> ((string * string) list * Runtime_models_edit.job list, string) result
(** The assignments of a runtime.toml text and what it says of the internal
    jobs, or why they cannot be kept. Exposed for tests. *)

val manifest_of_snapshot : snapshot -> manifest
val manifest_to_json : manifest -> Yojson.Safe.t

val snapshot_to_json : snapshot -> Yojson.Safe.t
(** Everything a preset would change, named rather than counted.

    A manifest says "one override, ten keepers". That is not enough to decide
    whether to apply it: which override, and which ten. Restoring is the only
    way to find out, and restoring is the thing being decided. *)
val report_to_json : restore_report -> Yojson.Safe.t

val same_settings : snapshot -> snapshot -> bool
(** Whether both hold the same overrides, instructions, assignments and jobs,
    in any order. *)

val source_directory : base_path:string -> snapshot -> string
val matches_saved_settings : base_path:string -> snapshot -> (bool, string) result
(** Compare fresh durable override, Keeper TOML and runtime files, over the
    Keepers {!capture} takes. An unreadable
    input makes the comparison unavailable. Does not change the live registry. *)

type back_to_default =
  { job : Standalone_lane.t
  ; on_now : bool
  ; lacks : Models_view.job_lack option
      (** What it goes without once the file says nothing of it. [None] for a job
          that runs then, one that is off now too. *)
  }

val jobs_back_to_default : base_path:string -> snapshot -> (back_to_default list, string) result
(** The jobs of MASC that runtime.toml says something of and the snapshot does
    not hold. Restoring it takes their tables out of the file, and each is as
    MASC has it by default. *)

val presets_dirname : string
(** The preset directory below [<base>/.masc]. *)

val staging_dirname : string
(** The preset staging directory below [<base>/.masc]. *)
