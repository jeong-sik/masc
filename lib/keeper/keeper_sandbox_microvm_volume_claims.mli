(** The claims on a work volume as the keeper side reads and changes them:
    the marker read back from the volume, the report of the helper guest, the
    containers that reference a keeper, and the add and release of a claim on
    Apple's container.

    [Keeper_sandbox_microvm] includes this module. *)

(* Strict decode of marker content. Empty output means no marker (the read
   helper prints nothing for an absent file); anything else must be a JSON
   array of valid claimants, or it is invalid -- never a default. *)
type volume_claims_read =
  | Marker_absent
  | Claims_read of string list
  | Claims_invalid of string

val volume_claims_of_output : string -> volume_claims_read

type missing_workspace = private
  { workspace : string
  ; at : string
  }

type volume_workspaces =
  { claimed : string list  (** The workspaces the marker names. *)
  ; left : string list  (** Those that wrote that they no longer use the volume. *)
  ; gone : missing_workspace list
      (** All missing-folder decisions on disk. Use [departures] to tell
          which still apply to a current claim. *)
  }

val volume_workspaces_of_output : string -> (volume_workspaces, string) result
(** Anything but the whole answer of the read script is an [Error]. *)

val departures :
  base_path:string ->
  volume_workspaces ->
  (string list * missing_workspace list, string) result
(** The workspaces still away, and the decisions to withdraw because a
    claim ended or a folder returned. An unreadable path with a current
    claim leaves this undecided. *)

(* The release helper's stdout protocol: one outcome word, and for [kept]
   the marker content that remains. Pure, so the mapping is testable
   without a container runtime. *)
type apple_volume_claim_helper_report =
  | Claims_marker_absent
  | Claimant_not_present
  | Released_last_claim
  | Kept_with_claimants of string list
  | Report_unrecognized of string

val volume_claim_helper_report_of_output : string -> apple_volume_claim_helper_report

val apple_keeper_owner_containers :
  run:(timeout_sec:float -> string list -> Unix.process_status * string * string)
  -> timeout_sec:float
  -> keeper_name:string
  -> (string list, string) result

val apple_keeper_workspace_owner_containers :
  ?helpers:string list
  -> run:(timeout_sec:float -> string list -> Unix.process_status * string * string)
  -> timeout_sec:float
  -> workspace_hash:string
  -> keeper_name:string
  -> unit
  -> (string list, string) result
(** Observed containers referencing [(workspace_hash, keeper_name)] (matching
    scoping labels whose [base_path_hash] starts with [workspace_hash] and
    [keeper = keeper_name]), plus any volume helper container for
    [keeper_name] and any container named in [helpers]. *)

val apple_work_volume_users :
  run:(timeout_sec:float -> string list -> Unix.process_status * string * string)
  -> timeout_sec:float
  -> base_path:string
  -> keeper_name:string
  -> volume_name:string
  -> (string list, string) result
(** Observed containers that may have [keeper_name]'s work volume [volume_name]
    mounted: the Keeper's guests in the workspace the volume's name carries, or
    in every workspace for the older name, and the volume helpers. A listing
    does not say which volumes a container mounts. *)

val add_apple_work_volume_claim :
  run:(timeout_sec:float -> string list -> Unix.process_status * string * string)
  -> timeout_sec:float
  -> keeper_name:string
  -> volume_name:string
  -> image:string
  -> claimant:string
  -> (unit, string) result

val read_apple_volume_workspaces :
  run:(timeout_sec:float -> string list -> Unix.process_status * string * string)
  -> timeout_sec:float
  -> keeper_name:string
  -> volume_name:string
  -> image:string
  -> (volume_workspaces, string) result

val withdraw_gone_workspace :
  run:(timeout_sec:float -> string list -> Unix.process_status * string * string)
  -> timeout_sec:float
  -> keeper_name:string
  -> volume_name:string
  -> image:string
  -> missing_workspace
  -> (unit, string) result
(** Withdraw the exact missing-folder decision without rewriting any claims. *)

val leave_apple_volume :
  run:(timeout_sec:float -> string list -> Unix.process_status * string * string)
  -> timeout_sec:float
  -> keeper_name:string
  -> volume_name:string
  -> image:string
  -> claimant:string
  -> reason:string
  -> at:string
  -> (unit, string) result
(** Writes on the volume that [claimant] no longer uses it, why and since when.
    The marker keeps the claim. Writing it again changes nothing, and
    {!add_apple_work_volume_claim} takes it back. *)

type apple_volume_claim_release =
  | Kept_for_claimants of string list
  | Kept_for_containers of string list
  | Kept_unclaimed
  | Skipped_unverified of string

val release_apple_work_volume_claim :
  run:(timeout_sec:float -> string list -> Unix.process_status * string * string)
  -> timeout_sec:float
  -> keeper_name:string
  -> volume_name:string
  -> image:string
  -> claimant:string
  -> at:string
  -> apple_volume_claim_release
