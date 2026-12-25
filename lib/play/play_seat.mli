(** Who sits at the shared machine: the names a player can hand the
    controller to, and whether a name still sits there. Seats come from the
    authorization log the server published. *)

val keeper_names : Workspace.config -> (string list, string) result
(** The persisted fleet and the keepers declared in TOML that have not booted
    yet, sorted and deduplicated. A fleet that does not list is an [Error],
    not an empty fleet. *)

(** Whether a holder can use the browser play page: an Admin or a Player can,
    a Member or a service cannot. *)
type account_participation = Browser_seat | No_browser_seat

type account_presence =
  | Not_multi_account  (** No multi-account access is published. *)
  | Account_zone_uncertain of string  (** The authorization log cannot be read. *)
  | Account_holder_present of account_participation
      (** An active person under its User_id, an invited player with an active
          Player credential under its player name, or a service with an open
          Service credential under its service id. A service is no seat, so
          {!participants} leaves it out. *)
  | Account_holder_expired
      (** An invited player whose open Player credentials have all expired. *)
  | Account_holder_absent
      (** Neither a person nor an invited player nor a service. *)

val account_presence : string -> account_presence
(** What the authorization log says about a seat name. Revoked people and
    credentials are absent. *)

val next_seat_expiry : unit -> (float option, string) result
(** The earliest time, in seconds, at which an active Player credential
    expires; [None] when none will. [Ok None] when no multi-account access is
    published; [Error] when the authorization log cannot be read. *)

val participants :
  base_path:string -> keepers:string list -> (string list, string) result
(** [keepers] plus every active person (by User_id) and the player of every
    active Player credential, sorted and deduplicated. A seat whose browser
    session explicitly departed is left out, as is a Keeper of the same name.
    An unreadable authorization log or participation record is an [Error]. *)

val hand_to : Workspace.config -> (string list, string) result
(** The names a pass may hand the controller to: {!participants} over
    {!keeper_names}. [Error] when the fleet or the seats do not list, since
    then nobody can say who sits at the machine. The play page lists these
    names and [masc_dos_pass] accepts only them. *)

val hand_to_under_lock :
  lock:Play_participation.lock -> Workspace.config ->
  (string list, string) result
(** The same participant projection as {!hand_to}, under a lock the caller
    already holds for [config]'s workspace. The caller keeps it through the
    actual controller handoff. *)
