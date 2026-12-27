(* This is what the records of the authorization log add
   up to. A record that this module accepts and should not is a fact that the
   whole system treats as true. *)

(** The state that the records of [authz.jsonl] add up to (plan B3).

    One field per layer that reads records. {!apply} matches every
    {!Authz_record.Kind.t} and hands a record to the module of its layer, so a
    layer that reads a new kind adds one field and one branch, and the compiler
    stops at {!apply} when a kind is added. A kind that no layer reads yet is
    refused: masc writes no record of that kind, so a log that holds one was not
    written by masc.

    {!apply} is the function that the log is replayed with
    ({!Authz_zone.Replay.step}): the replay keeps the state and counts the
    changes for the high-water mark. A record that it refuses stops every later
    start, so a writer runs {!apply} on the record before the append. It
    decides what a record means, not whether someone may write it: who may write which kind is
    {!Authz_record.admits}, which the record already passed. A policy that may
    change belongs to the decision that reads this state, not here: making
    {!apply} stricter refuses logs that were written before.

    {!apply} also says what the external store records before the record is
    appended (design 8.2): a mode event is an intent, and so will be every event
    that raises a scoped epoch or replaces a credential. The writer zone
    ({!Authz_zone}) writes that intent, the record and its answer, in this
    order. A record that changes no epoch, the issue of an invitation for one,
    has no intent, and the zone appends it alone.

    The first record of every log is a [Fresh_bootstrap] mode event (design
    8.4), so any other record before it is refused. {!apply} matches every kind
    but a mode event together with the mode, so each kind names what it means
    before the bootstrap, and the workspace of the bootstrap reaches a layer
    only from a branch that has one. *)

(** A reduction that the external store gave up (design 8.3). Its subject
    stays blocked until a record names [aborted] in its [closes], or an
    eligible Admin cancels it ({!Authz_record.Kind.Revocation_cancel}); the zone
    holds one per given-up intent, so two reductions of one subject are closed
    apart. *)
type held = private
  { aborted : Authz_record.Hash.t
        (** The [intended_next_record_digest] of the intent given up. *)
  ; event : Authz_external_store.Change.authz_event
  ; subject : Authz_records.Subject.t
        (** The change of the intent given up is [Authz { event; subject }]. *)
  }

(** The block of an intent, if its change
    {!Authz_external_store.Change.is_reduction}. A block is made only here, so
    every block is of a reduction, which a retry of it can close. *)
val held_of_intent : Authz_external_store.intent -> held option

type t = private
  { mode : Authz_mode_state.t
  ; invites : Authz_invite_state.t  (** Plan B3c-1. *)
  ; principals : Authz_principal_state.t  (** Plan B3c-2. *)
  ; registrations : Authz_registration_state.t  (** Plan C2d. *)
  ; sessions : Authz_session_state.t  (** Plan C3. *)
  ; pats : Authz_pat_state.t  (** Plan C4. *)
  ; service_credentials : Authz_service_credential_state.t  (** Plan C4. *)
  ; player_credentials : Authz_player_credential_state.t  (** D2. *)
  ; provider_accounts : Authz_provider_account_state.t  (** Plan D1-1. *)
  ; runtimes : Authz_runtime_state.t  (** Plan D1. *)
  ; runtime_grants : Authz_runtime_grant_state.t
        (** Delegated Runtime grants (RFC a-person-is-narrowed-inside-their-role 3.1). *)
  ; keepers : Authz_keeper_state.t  (** Plan D1-5. *)
  ; purges : Authz_purge_state.t  (** Plan S1b-3c. *)
  ; permission_sets : Authz_permission_set_state.t
        (** RFC a-person-is-narrowed-inside-their-role, L2. *)
  ; slack_links : Authz_slack_link_state.t
        (** Slack accounts linked to people (user decision 2026-12-14). *)
  ; slack_guests : Authz_slack_guest_state.t
        (** Slack people and channels that may talk to a Keeper without a
            masc account (user decision 2026-12-14). *)
  ; revocation_pending : held list
        (** The reductions whose intent the external store gave up (design
            8.3). No record adds one: the writer zone does, from the store
            ({!hold_revocations}). A record removes those it closes, and a
            cancel the one it names. *)
  ; latest_at_ms : int option
        (** The latest [at_ms] of the records read. [None] before the first. *)
  }

val empty : t

(** Blocks the subjects of reductions that the store gave up: an
    [Aborted_intent] whose change {!Authz_external_store.Change.is_reduction}.
    Design 8.3 blocks such a subject at the gate, without a record, until a
    record that names the aborted intent closes it: a record that makes the
    same change again, with the digests of {!closable} in its [closes], or the
    cancel of an Admin that is eligible for it (design 4.1). The cancel lifts
    the block and leaves the reduction undone. A
    revoked invitation that is blocked cannot be spent, which is what its
    revocation was for. A reduction already held is held once. *)
val hold_revocations : t -> held list -> t

(** The [aborted] digests of the held reductions whose change is this one:
    what a record that makes the change closes (design 8.3, a retry). Empty for
    a change that reduces nothing. *)
val closable : t -> Authz_external_store.Change.t -> Authz_record.Hash.t list

(** [Pending] while a reduction of [subject] is held (design 8.3,
    [revocation_pending(subject)]). *)
val revocation : t -> Authz_records.Subject.t -> Authz_records.Revocation_state.t

(** [revocation t subject] is [Pending]. *)
val is_held : t -> Authz_records.Subject.t -> bool

(** Whether a person may act now. A held person uses neither their session nor
    their PAT, and nothing runs in their name. Every caller that lets a person
    act asks this: {!Authz_principal_state.is_active} alone does not see a
    revocation the store gave up. *)
type standing =
  | Acting
  | Inactive  (** Disabled, deleted, or never admitted. *)
  | Held  (** Active in the log, with a revocation that never reached it. *)

val standing : t -> Authz_types.User_id.t -> standing

(** [standing] is [Acting]. *)
val acts : t -> Authz_types.User_id.t -> bool

(** [acts], with an Admin assignment in force. *)
val acts_as_admin : t -> Authz_types.User_id.t -> bool

(** Whether who issued the invitation still stands behind it: an Admin that
    acts, or the local operator, who is no principal and does not leave. An
    invitation opens for whoever holds its token, and no list says who that is,
    so an Admin who is demoted, disabled or deleted must not keep a way back in
    through one. It stays closed when that person is an Admin again
    ({!Authz_invite_state.Cut_off}). {!Authz_login} asks this before it writes an admission. {!apply}
    does not, so a log whose invitations were spent before reads as it did. *)
val issuer_acts : t -> Authz_invite_state.invitation -> bool

(** Whether a Self grant of a Runtime or a delegated grant has this id. *)
val grant_id_used : t -> Authz_types.Grant_id.t -> bool

(** What the records say of the removal of an account. *)
type account_removal =
  | Removal_not_begun
  | Removal_begun  (** Its purge is pending or went through: the account is on its way out, or gone. *)
  | Removal_stayed of Authz_purge_event.account_failed_stage
      (** The removal ended with this stage still there. *)
  | Removal_start_given_up
      (** The start of a removal wrote its intent and no record (design 8.3):
          a [Purge] of the credential is held, and no purge is recorded. *)

(** The removal of [provider_account_id] of [owner]. A list of the accounts
    of a person and a replacement of a key read the same value, so what one
    shows as stopped the other refuses. *)
val account_removal
  :  t
  -> owner:Authz_types.User_id.t
  -> Authz_types.Provider_account_id.t
  -> account_removal

(** Whether the start of a replacement of the key of the account wrote its
    intent and no record (design 8.3): a [Credential_replace] of the
    credential is held. The account is blocked until its owner asks for the
    replacement again, or removes the account. *)
val key_replacement_given_up : t -> Authz_types.Provider_account_id.t -> bool

(** Whether the attachment of a permission set to the person wrote its intent
    and no record (design 8.3): a [Policy_revoke] on the person is held. They
    act no more until an Admin attaches a set to them, the one they hold in
    this log or another, or cancels the block. *)
val attachment_given_up : t -> Authz_types.User_id.t -> bool

(** The invitations and the allowlist entries that name a permission set and can
    still let somebody in at [at_ms] ({!Authz_invite_state.open_under} and
    {!Authz_registration_state.open_under}). While there is one, the set is not
    deleted ({!Authz_permission_set_state.Still_named}), so an admission through
    it finds the set. *)
val ways_in
  :  t
  -> at_ms:int
  -> Authz_types.Permission_set_id.t
  -> Authz_permission_set_state.ways_in

(** The generation of the key of [provider_account_id] that [user_id] may
    replace now, as a record that replaces it is read
    ({!Authz_provider_account_state.key_to_replace}). It asks about the
    account and whether the person is active. The record is refused for
    more than that: while a reduction of its author that was given up is
    held, and while the accounts are off. *)
val key_to_replace
  :  t
  -> user_id:Authz_types.User_id.t
  -> Authz_types.Provider_account_id.t
  -> (Authz_types.Key_generation.t, Authz_provider_account_state.refusal) result

(** The status of a provider account that a record linked, and [None] for one
    that none linked. An account is [Purged] from the start of its purge on,
    whatever became of the purge since: a target is out of reads while its
    purge is pending, once it went through, and after it failed (design 8.5-2
    and 8.5-4). Every other account is [Active]: the log has no record that
    disables, blocks or quarantines one. *)
val provider_account_status
  :  t
  -> Authz_types.Provider_account_id.t
  -> Authz_records.Resource_status.t option

(** Only the existing manager of a Keeper can register its own Slack app.
    An inactive or held manager cannot claim or exercise ownership. *)
val slack_manager : t -> Authz_types.User_id.t -> Authz_types.Engine_name.t -> bool

(** The active registration, including the exact live link. *)
val slack_owner
  :  t
  -> Authz_types.Engine_name.t
  -> (Authz_slack_link_state.binding * Authz_slack_link_state.link) option

(** The live Slack links of a person, in the order of their ids, whether or
    not a reduction holds them: what the person's own account page shows. No
    gate reads it. The person a Slack account acts as is
    {!Authz_slack_link.owner}, which reads a snapshot the zone could be
    trusted for and checks the reductions. *)
val slack_links_of
  :  t
  -> Authz_types.User_id.t
  -> (Authz_types.Slack_link_id.t * Authz_slack_link_state.link) list

(** The live Slack guest grants of the Keeper of this engine name, in the
    order of their ids, whether or not a reduction holds them: what the page
    of the Keeper's guests shows, and what {!Authz_slack_guest.admits}
    chooses from. *)
val slack_guests_of
  :  t
  -> Authz_types.Engine_name.t
  -> (Authz_types.Slack_guest_grant_id.t * Authz_slack_guest_state.grant) list

(** The Keepers {!slack_guests_of} gives a grant for, each once, in the order
    of their names. *)
val keepers_with_slack_guests : t -> Authz_types.Engine_name.t list

(** Why a [Runtime_grant] record is refused. *)
type runtime_grant_refusal =
  | Not_the_runtime_owner of
      { runtime_id : Authz_types.Runtime_id.t
      ; author : Authz_types.User_id.t
      }
      (** The Runtime was never made, or belongs to another person. Checked
          first so a non-owner (including an Admin) learns nothing of another
          person's Runtime (RFC a-person-is-narrowed-inside-their-role 3.1). *)
  | Cannot_grant_to_self of Authz_types.User_id.t
  | Grantee_not_active of Authz_types.User_id.t
  | Grantee_is_player of Authz_types.User_id.t
  | Empty_grant_effects
  | Effects_exceed_runtime of { runtime_id : Authz_types.Runtime_id.t }
      (** The delegated grant names an effect that the Runtime's own
          [self_effects] lacks. *)
  | Active_grant_exists of
      { grant_id : Authz_types.Grant_id.t
      ; runtime_id : Authz_types.Runtime_id.t
      ; grantee : Authz_types.User_id.t
      }
      (** Design 4.2-1: one live delegated grant per [(grantee, Runtime)] pair.
          Revoke the existing grant first. *)
  | Grant_already_named of Authz_types.Grant_id.t
      (** The grant id was already used by a Self or Delegated grant. *)
  | Grant_author_not_active of Authz_types.User_id.t
  | Grant_not_a_human of Authz_types.Principal.t
  | Not_a_grant_author of Authz_records.Author.t

val runtime_grant_refusal_to_string : runtime_grant_refusal -> string

(** Why a [Permission_revocation] record is refused. *)
type permission_revocation_refusal =
  | Not_the_grant_owner of
      { grant_id : Authz_types.Grant_id.t
      ; author : Authz_types.User_id.t
      }
      (** No delegated grant has this id, or its Runtime belongs to another
          person. Checked before [Grant_already_revoked] so a non-owner learns
          nothing of another person's grants. *)
  | Grant_already_revoked of Authz_types.Grant_id.t
  | Unsupported_revocation_subject of Authz_records.Subject.t
  | Revocation_author_not_active of Authz_types.User_id.t
  | Revocation_not_a_human of Authz_types.Principal.t
  | Not_a_revocation_author of Authz_records.Author.t

val permission_revocation_refusal_to_string : permission_revocation_refusal -> string

type refusal =
  | Before_bootstrap of Authz_record.Kind.t
      (** A record of this kind comes before the [Fresh_bootstrap]. *)
  | Mode_event_unreadable of Authz_mode_event.error
  | Mode of Authz_mode_state.refusal
  | Invite_unreadable of Authz_invite_event.error
  | Invite of Authz_invite_state.refusal
  | Admission_unreadable of Authz_admission_event.error
  | Admission of Authz_principal_state.refusal
  | Revocation_pending of Authz_records.Subject.t
      (** The record spends what a revocation that the store gave up was about,
          or its author is a principal whose revocation the store gave up
          (design 8.3). *)
  | Admin_assignment_unreadable of Authz_admin_event.error
  | Admin_assignment of Authz_principal_state.revocation_refusal
  | Admin_grant of Authz_principal_state.grant_refusal
      (** A grant of an Admin assignment that {!Authz_principal_state.grant_admin}
          refuses. *)
  | Principal_unreadable of Authz_principal_event.error
  | Principal_event of Authz_principal_state.principal_refusal
  | Author_inactive of Authz_types.User_id.t
      (** The author is a disabled or deleted principal (design 4.1). *)
  | Accounts_off of Authz_record.Kind.t
      (** The mode is [Off], and a record of this kind is not written while the
          accounts are off (design 10.5). *)
  | Kind_not_read of Authz_record.Kind.t
      (** No layer reads records of this kind yet. *)
  | Admission_behind_log of
      { at_ms : int
      ; latest_at_ms : int
      }
      (** The admission is at [at_ms], before a record already read: the clock
          that wrote it went back. An admission is judged against the expiry
          of its invitation with its own time, so this time cannot go back.
          Every other kind is judged with no time, and is read whatever its
          time is: a clock that ran ahead and came back holds no revocation,
          disable, or [off] until it catches up. It holds every admission until
          then, and nothing lifts that early. *)
  | Closes_without_reduction
      (** The record has [closes], and the change it makes reduces nothing. *)
  | Closes_not_held of Authz_record.Hash.t
      (** The record closes this digest, and no held reduction of the change it
          makes has it. *)
  | Cancel_unreadable of Authz_cancel_event.error
  | Canceller_is_not_an_admin of Authz_records.Author.t
      (** The author of a cancel is not a human principal with an Admin
          assignment in force that is active. A held author is refused before
          this as {!Revocation_pending}. *)
  | Cancel_not_held of Authz_record.Hash.t
      (** No held reduction has this digest: none was given up with it, or a
          record closed or cancelled it before. *)
  | Cancel_subject_differs of
      { aborted : Authz_record.Hash.t
      ; named : Authz_records.Subject.t  (** The subject the cancel names. *)
      ; held : Authz_records.Subject.t  (** The subject of the held reduction. *)
      }
  | Canceller_owns_the_subject of Authz_records.Subject.t
      (** The canceller issued the invitation or wrote the registration that is
          the subject, which makes them its owner, or issued the invitation the
          principal that is the subject joined through, which makes them its
          original approver (design 4.1), or granted that principal its Admin
          assignment ({!Authz_principal_state.admin_granter}). *)
  | Cancel_owner_unknown of Authz_records.Subject.t
      (** No invitation or registration stands behind the subject, so this
          layer cannot tell its owner or its approver, and no Admin is known to
          be eligible. A block of a grant, a credential, a runtime, or a service
          stays until the layer that reads them. A block of a browser
          session is never cancelled: its owner closes it by signing out
          again, or a new sign-in of the browser by ending the session (plan
          C3). Nor is the block of a Keeper conversation whose purge was given
          up: its owner closes it by asking for the purge again (plan
          S1b-3c). Nor the block of a Slack link whose unlink was given up:
          its owner closes it by unlinking again. Nor the block of a Slack
          guest grant whose revocation was given up: whoever may change its
          Keeper closes it by revoking again. Nor the block of a permission
          set whose revision was given up: an Admin closes it by revising the
          set again. *)
  | Registration_unreadable of Authz_registration_event.error
  | Registration of Authz_registration_state.refusal
  | Session_unreadable of Authz_session_event.error
  | Session of Authz_session_state.refusal
  | Pat_unreadable of Authz_pat_event.error
  | Pat of Authz_pat_state.refusal
  | Service_credential_unreadable of Authz_service_credential_event.error
  | Service_credential of Authz_service_credential_state.refusal
  | Player_credential_unreadable of Authz_player_credential_event.error
  | Player_credential of Authz_player_credential_state.refusal
  | Provider_account_unreadable of Authz_provider_account_event.error
  | Provider_account of Authz_provider_account_state.refusal
  | Runtime_unreadable of Authz_runtime_event.error
  | Runtime of Authz_runtime_state.refusal
  | Runtime_grant_unreadable of Authz_runtime_grant_event.error
  | Runtime_grant of runtime_grant_refusal
  | Permission_revocation_unreadable of Authz_revocation_event.error
  | Permission_revocation of permission_revocation_refusal
  | Keeper_unreadable of Authz_keeper_event.error
  | Keeper of Authz_keeper_state.refusal
  | Purge_unreadable of Authz_purge_event.error
  | Purge of Authz_purge_state.refusal
  | Permission_set_unreadable of Authz_permission_set_event.error
  | Permission_set_attachment_unreadable of Authz_permission_set_attachment_event.error
  | Permission_set of Authz_permission_set_state.refusal
      (** Of a permission set or an attachment record. An invitation, an
          allowlist entry, and an admission through one are refused with
          {!Authz_permission_set_state.Unknown_permission_set} when they name a
          set that does not exist. *)
  | Slack_link_unreadable of Authz_slack_link_event.error
  | Slack_link of Authz_slack_link_state.refusal
  | Slack_guest_unreadable of Authz_slack_guest_event.error
  | Slack_guest of Authz_slack_guest_state.refusal

val refusal_to_string : refusal -> string

(** What one record does to the state. [high_water] is the change that the
    external store takes as [Intent_pending] before the record is appended. A
    mode event has one. The issue of an invitation has none, because it raises
    no scoped epoch (design 8.1 and 8.2): the zone appends it with no intent and
    no answer in the store. Its revocation has one, a [Revoke] of the invitation,
    so a log restored from before the revocation does not open the invitation
    again (design 5.1-4). An admission has one, a [Grant] on the principal it
    makes: it spends a token that opens once (design 5.1-3), and an Admin
    invitation also raises the role epoch of that principal. The permission set
    that the invitation or the registration names is on the person in the state
    of the admission, and no record of its own says so. The grant of an
    Admin assignment is a [Grant] on its principal for the same epoch, and
    the revocation of an Admin assignment is a [Revoke] on its principal, a disable a
    [Disable], and a deletion a [Delete]. An enable has none: a log restored
    from before it leaves the principal disabled. A cancel has none either: a
    log restored from before it brings the block back. A registration has
    none, as a log restored from before it keeps the identity out, and its
    removal is a [Revoke] of the registration, so the entry does not come back
    open (plan C2d). A sign-out is a [Revoke] on its session, and so is a
    sign-in that ends the session its browser held, on that session; a sign-in
    that ends nothing has none (plan C3). The link of a provider account has
    none: a log restored from before it leaves the account with no owner, and
    no Runtime may spend it (plan D1-1). The replacement of the key of a key
    account is a [Credential_replace] on the account, so a log restored from
    before it does not make the key before it the key of the account again
    (RFC a-persons-api-key-is-their-own-provider-account 3.7). A Runtime has none either: a log
    restored from before it has no such Runtime and no Self grant on it (plan
    D1). Nor does a Keeper record: a log restored from before it leaves the Keeper
    with no owner, or with the Runtime it was given before (plan D1-5). The
    start of a purge is a [Purge] on its target, so a log restored from before
    it does not make the target read again (design 8.5-1, plan S1b-3c). Its
    end has none: a log restored from before it holds the purge pending, and
    the maintenance deletes once more. The link of a Slack account has none:
    a log restored from before it has no such link, and the Slack account
    acts as nobody. Its unlink is a [Revoke] on the link, as a sign-out is on
    its session, so a log restored from before it does not bring the link
    back. A Slack guest grant has none either, and its revocation is a
    [Revoke] on the grant, for the same reasons. The attachment of a
    permission set is a [Policy_revoke] on the person it narrows, and the
    revision of a set one on the set, so a log restored from before either
    does not give the people who hold the set more than an Admin left them
    (RFC a-person-is-narrowed-inside-their-role 2.2). An attachment to a person
    who holds another set replaces it, so no state in between has the person
    without one. A set that is made,
    deleted or detached has none: a log restored from before it lets nobody do
    more. The deletion of a set drops the blocks of its given-up revisions,
    which nobody could close any more. The deletion of a person
    also ends the Slack guest grants of the Keepers they own, with no record
    of each, and drops the blocks of their given-up revocations, which
    nobody could close any more. A disable, a deletion, and the revocation of
    an Admin assignment for a security incident also end the open sessions and
    PATs of their person, with no record of each. An enable does not bring
    them back: the person signs in again and issues new PATs. *)
type applied =
  { state : t
  ; high_water : Authz_external_store.Change.t option
  }

val apply : t -> Authz_record.t -> (applied, refusal) result

(** The given-up reductions that a record names: its [closes], and the one a
    cancel lifts. The replay holds each one it has not reached before it reads
    the record ({!Authz_zone.Replay.step}), as the writer of the record held
    them all. A record cannot name an intent that begins after it, because the
    digest of the intent covers the head it began at. *)
val closed_by : Authz_record.t -> Authz_record.Hash.t list
