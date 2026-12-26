(** The claims on a work volume as scripts and argv: where the claims marker
    lives in the volume, which claimant names are valid, the add, release and
    read scripts that edit the marker, and the argv of the helper guest that
    runs them.

    [Keeper_sandbox_microvm] includes this module. *)

val volume_claims_marker_name : string

val claim_root_entries : string list
(** Names at the volume root used for claims, their replacement file and
    departures. They belong to this volume and stay behind on a copy. *)

val claims_guest_root : string

val volume_claimant_env_var : string

val volume_claim_helper_name : keeper_name:string -> string

val valid_volume_claimant : string -> bool

val volume_claim_add_script_with : marker:string -> string

val volume_claim_release_script_with : marker:string -> string

val volume_claims_read_script_with : marker:string -> string

val volume_left_name : claimant:string -> string
(** The file, beside the marker, that says a workspace no longer uses the
    volume. *)

val volume_leave_script_with : marker:string -> string

val volume_withdraw_gone_script_with : marker:string -> string
(** Removes a matching missing-workspace entry, preserving newer decisions. *)

val volume_workspaces_read_script_with : marker:string -> string
(** Prints what {!Keeper_sandbox_microvm_volume_claims.volume_workspaces_of_output}
    reads. *)

val apple_volume_claims_read_argv :
  keeper_name:string -> volume_name:string -> image:string -> string list

val apple_volume_claim_add_argv :
  keeper_name:string -> volume_name:string -> image:string -> claimant:string -> string list

val apple_volume_claim_release_argv :
  keeper_name:string ->
  volume_name:string ->
  image:string ->
  claimant:string ->
  at:string ->
  string list

val apple_volume_leave_argv :
  keeper_name:string ->
  volume_name:string ->
  image:string ->
  claimant:string ->
  reason:string ->
  at:string ->
  string list

val apple_volume_workspaces_read_argv :
  keeper_name:string -> volume_name:string -> image:string -> string list

val apple_volume_withdraw_gone_argv :
  keeper_name:string ->
  volume_name:string ->
  image:string ->
  claimant:string ->
  at:string ->
  string list
