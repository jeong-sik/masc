(** Operator writes to [keeper-forks.toml], one Keeper's entry at a time.
    A save compares the file with the version the operator read, then
    replaces it under the configuration patch lock. The file is rewritten
    from typed values, so its comments do not survive a change; the
    previous file stays in the config root's [snapshots] directory. *)

type current =
  { sha256 : string
        (** Of the file's bytes. A missing file reads as empty, as in
            {!Keeper_fork_policy.load}. *)
  ; policy : Keeper_fork_policy.t
  }

type read_error =
  | Unreadable of { sha256 : string; detail : string }
  | Read_failed of string

val read : base_path:string -> (current, read_error) result

type saved =
  { after_sha256 : string
  ; changed : bool
  ; snapshot : string option  (** File name of the previous file's copy. *)
  ; policy : Keeper_fork_policy.t  (** The file's policy after the save. *)
  }

type save_error =
  | Stale of { sha256 : string }
      (** The file is no longer the version the caller read. *)
  | Unreadable_file of string
      (** The file on disk does not parse. A typed rewrite would drop the
          entries it cannot read, so nothing is written. *)
  | Rejected of string
      (** The new entry breaks a rule of {!Keeper_fork_policy.parse}. *)
  | Store_failed of string

val save :
  base_path:string -> now:float -> keeper:Keeper_id.Keeper_name.t ->
  expected_sha256:string -> Keeper_fork_policy.entry option ->
  (saved, save_error) result
(** [None] removes the Keeper's entry. Every other entry keeps its place and
    values. A save that changes nothing writes nothing. *)
