(* This module reads the access changes of the authorization log as entries a
   person can read: who changed whose access, and when. It is a read model:
   the log stays the only authority. *)

(** The access changes that an Admin reads (RFC
    access-changes-are-read-from-the-log).

    {b What an entry holds.} An entry is a closed sum with one case for each
    change that the RFC shows. A case holds the ids and the labels that a
    person reads, never a digest, a token or a secret: the invitation and the
    session digests of the log have no place in {!change}, so no reader of an
    entry can show one.

    {b Which records.} {!of_record} names every kind of {!Authz_record.Kind.t}.
    A kind that the RFC does not show answers [Ok None], by name, so a new kind
    stops the compiler here until someone decides to show it. Of the sessions
    and the PATs it shows one thing: that somebody else ended one (RFC
    a-person-sees-and-ends-where-they-are-signed-in, 2.2).

    {b The ring.} {!t} keeps the newest [capacity] entries and counts what it
    let go. It is derived: a restart folds the log again, and nothing in it is
    written to disk. *)

(** The change a person made, as the RFC lists them. *)
type change =
  | Mode_changed of Authz_mode_event.event
  | Invite_issued of
      { invite_id : Authz_types.Invite_id.t
      ; role : Authz_invite_event.role
      ; expires_at_ms : int
      ; permission_set_id : Authz_types.Permission_set_id.t option
            (** The set that the person holds from their admission on, for the
                invitation of a Member that names one. *)
      }
  | Invite_revoked of { invite_id : Authz_types.Invite_id.t }
  | Person_joined of
      { user_id : Authz_types.User_id.t
      ; identity : Authz_external_identity.t
      ; through : Authz_admission_event.through
      }
  | Admin_granted of { user_id : Authz_types.User_id.t }
  | Admin_revoked of
      { user_id : Authz_types.User_id.t
      ; cause : Authz_admin_event.cause
      }
  | Person_disabled of { user_id : Authz_types.User_id.t }
  | Person_enabled of { user_id : Authz_types.User_id.t }
  | Person_deleted of
      { user_id : Authz_types.User_id.t
      ; identity : Authz_external_identity.t
      }
  | Allowlist_registered of
      { registration_id : Authz_types.Registration_id.t
      ; identity : Authz_external_identity.t
      ; permission_set_id : Authz_types.Permission_set_id.t option
            (** As in [Invite_issued]. *)
      }
  | Allowlist_removed of { registration_id : Authz_types.Registration_id.t }
  | Permission_set_created of { permission_set_id : Authz_types.Permission_set_id.t }
  | Permission_set_revised of { permission_set_id : Authz_types.Permission_set_id.t }
  | Permission_set_deleted of { permission_set_id : Authz_types.Permission_set_id.t }
  | Permission_set_attached of
      { user_id : Authz_types.User_id.t
      ; permission_set_id : Authz_types.Permission_set_id.t
      }
  | Permission_set_detached of { user_id : Authz_types.User_id.t }
  | Permission_revoked of { subject : Authz_records.Subject.t }
  | Block_cancelled of { subject : Authz_records.Subject.t }
  | Session_ended of
      { session_id : Authz_types.Session_id.t
      ; user_id : Authz_types.User_id.t
      }
  | Pat_revoked of
      { pat_id : Authz_types.Pat_id.t
      ; user_id : Authz_types.User_id.t
      }
  | Recovery_recorded

type entry =
  { seq : int
  ; at_ms : int
  ; author : Authz_records.Author.t
  ; change : change
  }

(** Why a record that should show could not be read as one. A log that
    {!Authz_state.apply} accepted decodes here too, so this is a defect to
    report, not a case to skip. [what] is the error text of the body decoder. *)
type error =
  { kind : Authz_record.Kind.t
  ; record_seq : int  (** The [seq] of the record. *)
  ; what : string
  }

(** The entry of a record: [Ok (Some entry)] for one that the RFC shows,
    [Ok None] for one that it does not, [Error] for a kind that it reads whose
    body does not read. [state] is the state that the record led to: a record
    that ends a session or a PAT does not say whose it was. *)
val of_record : state:Authz_state.t -> Authz_record.t -> (entry option, error) result

(** The newest entries of a log, up to a capacity. *)
type t

(** A ring that keeps at most [capacity] entries. [Error] when [capacity] is
    not positive: a ring that keeps nothing would answer every page empty and
    hide that it dropped the log. *)
val create : capacity:int -> (t, [ `Capacity_not_positive ]) result

val capacity : t -> int
val length : t -> int

(** The ring with this entry as its newest. When the ring is full, its oldest
    entry goes and {!page} says so. The caller adds entries in the order of
    [seq]. *)
val add : t -> entry -> t

(** One page, newest first. *)
type page =
  { entries : entry list  (** At most [limit], with [seq] below [before]. *)
  ; more_in_ring : bool  (** The ring holds older entries than the last one of [entries]. *)
  ; older_in_file : bool
        (** The ring let an entry go since it was created, so older changes
            exist only in the log file. *)
  }

(** [page t ~before ~limit] is the newest [limit] entries whose [seq] is below
    [before], or the newest of all when [before] is [None]. [limit] must be
    positive; a [limit] below one answers no entries. *)
val page : t -> before:int option -> limit:int -> page
