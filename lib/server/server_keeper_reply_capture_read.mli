(** Resolve a persisted assistant reply before reading its exact provider capture.
    The caller supplies an already authorized Keeper in this workspace. *)

module Snapshot = Keeper_provider_input_snapshot

type error = Not_found | Unavailable

type capture =
  | Legacy of Ids.Turn_ref.t option
  | Unobserved of Ids.Turn_ref.t
  | Storage_failed of Ids.Turn_ref.t
  | Capture_unavailable of Ids.Turn_ref.t
  | Captured of { turn_ref : Ids.Turn_ref.t; manifest : Snapshot.manifest }

val resolve :
  config:Workspace.config -> keeper:string -> reply_id:string -> expected_turn:Ids.Turn_ref.t option ->
  (capture, error) result
(** Missing or ineligible rows and rows outside [expected_turn] yield [Not_found].
    An unreadable or ambiguous transcript or capture yields [Unavailable].
    A retained reply whose exact request is unavailable still describes its own
    evidence status. Repeated reads can reuse the verified row identity while
    the transcript file is unchanged. Every read resolves the retained
    provider capture independently. This lookup never selects another
    capture for its turn. *)
