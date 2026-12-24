(** Typed refusal at the account-access / turn-authorization boundary.

    Replaces the flattened [Agent_core.Error.Config (InvalidConfig { field = "account"; ... })]
    carrier produced by [Keeper_turn_driver.account_refused]. Every arm maps to
    a stable wire tag and a fixed person-safe message containing no server
    filesystem paths or credentials. *)

type key_unusable_reason =
  | Key_missing
  | Path_not_absolute
  | Not_a_regular_file
  | Open_to_others
  | Not_a_key

type t =
  | Access_not_published
  | Operator_turn_refused
  | Authorization_zone_uncertain
  | Channel_not_allowed
  | Caller_not_authorized
  | Pat_expired
  | Pat_scope_not_explicit
  | Scope_or_grant_refused
  | Owner_inactive
  | Provider_account_unavailable
  | Runtime_reassigned
  | Unknown_keeper
  | Authorization_not_bootstrapped
  | Account_home_unresolved
  | Account_home_invalid
  | Account_home_unusable
      (** The [config.toml] of a Codex home could not be read when the server
          loaded its configuration. A fact about this account and not about who
          asks. *)
  | Key_unusable of key_unusable_reason
  | Host_account_refused
  | Client_needs_native_tools
      (** Account isolation prohibits the client's minimum tool surface.
          This Keeper can run without native tools on another binding. *)
  | Native_posture_not_permitted
      (** The declaration asks for native access denied by account isolation. *)

val candidate_local : t -> bool
(** Whether changing the candidate alone can remove this refusal. An
    admission refusal never authorizes another client or grants access. *)

val all : t list
val equal : t -> t -> bool
val to_wire : t -> string
val of_wire : string -> (t, string) result
val to_string : t -> string
val core_error : t -> Agent_core.Error.t
val of_core_error : Agent_core.Error.t -> t option
