(* This is what the permission set records of the authorization
   log add up to: the sets and who holds which. {!Auth} narrows a person's role
   by the set they hold, and {!Authz_keeper_turn} what their Keepers run on. *)

(** The permission sets and attachments that the records of [authz.jsonl] add
    up to (RFC a-person-is-narrowed-inside-their-role 2.2 and 2.4).
    {!Authz_state} keeps one of these as its field.

    {b Who may write.} An Admin who acts ({!Authz_principal_state.is_admin}).
    {!Authz_record.admits} lets only an authenticated human write either kind;
    whether that human is an Admin is decided here.

    {b One set per person.} A person holds at most one set. Attaching a set to
    a person who holds one replaces it in the one record, so the person is
    narrowed all the time. Attaching the set they hold already changes nothing
    and is taken too: such a record closes the block of an attachment that the
    external store gave up ({!Authz_state.closable}, design 8.3), and a replay
    has to read it. {!Authz_permission_set.attach} does not write one without
    such a block ({!Already_attached}).

    {b Who may hold one.} A principal that is there and is neither an Admin
    nor a Player, by assignment: a disabled Member may hold one. A person who
    becomes an Admin keeps the set they hold (RFC 8, Q5).

    {b Joining with one.} A person who joins through an invitation or an
    allowlist entry that names a set holds it from their admission on
    ({!add_holder}). No attachment record says so: the admission does.

    {b Holders.} Every principal that is not deleted and holds the set,
    disabled or not (RFC 8, Q6). A set is deleted only when nobody holds it and
    nobody can still join with it ({!ways_in}). Deleting a principal drops what
    it holds ({!forget_holder}). *)

type permission_set = private
  { definition : Authz_permission_set_event.definition
  ; created_at_ms : int  (** The time of the record that created it. *)
  ; revised_at_ms : int  (** The time of its last revision, or of its creation. *)
  }

type t

val empty : t
val find : t -> Authz_types.Permission_set_id.t -> permission_set option

(** Every set, in the order of the ids. *)
val bindings : t -> (Authz_types.Permission_set_id.t * permission_set) list

(** The set a person holds. *)
val held_by : t -> Authz_types.User_id.t -> Authz_types.Permission_set_id.t option

(** Who holds the set, in the order of the user ids. *)
val holders : t -> Authz_types.Permission_set_id.t -> Authz_types.User_id.t list

(** What the principal records say of a person who would hold a set. *)
type candidate =
  | Absent  (** No principal has this id, or it was deleted. *)
  | Admin  (** It has an Admin assignment, active or not. *)
  | Player  (** It holds the Player role, active or not. *)
  | Member  (** Any other principal, active or disabled. *)

(** The invitations and the allowlist entries that name a set and can still let
    somebody in ({!Authz_state.ways_in}). Their records are read by other
    layers, so the caller says which they are. *)
type ways_in =
  { invitations : Authz_types.Invite_id.t list
  ; registrations : Authz_types.Registration_id.t list
  }

type refusal =
  | Not_an_admin of Authz_records.Author.t
      (** The author is not an Admin who acts. *)
  | Already_created of Authz_types.Permission_set_id.t
      (** The id names a set, or a deleted one: an id is never given again. *)
  | Name_taken of
      { name : Authz_permission_set_event.Name.t
      ; holder : Authz_types.Permission_set_id.t
      }
      (** Another set has this name. *)
  | Unknown_permission_set of Authz_types.Permission_set_id.t
  | Still_held of
      { permission_set_id : Authz_types.Permission_set_id.t
      ; holders : Authz_types.User_id.t list
      }
  | Still_named of
      { permission_set_id : Authz_types.Permission_set_id.t
      ; ways_in : ways_in
      }
      (** Nobody holds the set, but somebody can still join with it. *)
  | Not_a_principal of Authz_types.User_id.t
  | Holder_is_an_admin of Authz_types.User_id.t
  | Holder_is_a_player of Authz_types.User_id.t
  | Already_attached of
      { user_id : Authz_types.User_id.t
      ; permission_set_id : Authz_types.Permission_set_id.t
      }
      (** The person holds this set already. No function here refuses a record
          with it: {!Authz_permission_set.attach} says it. *)
  | Not_attached of Authz_types.User_id.t

val refusal_to_string : refusal -> string

(** What one permission set record does. [at_ms] is the time of the record, and
    [ways_in] says who could still join with a set at that time. *)
val apply_set
  :  t
  -> author:Authz_records.Author.t
  -> at_ms:int
  -> is_admin:(Authz_types.User_id.t -> bool)
  -> ways_in:(Authz_types.Permission_set_id.t -> ways_in)
  -> Authz_permission_set_event.t
  -> (t, refusal) result

(** What one attachment record does. [candidate] says what the principal
    records hold of the person. The person holds the set of the record
    afterwards, whichever they held before. *)
val apply_attachment
  :  t
  -> author:Authz_records.Author.t
  -> is_admin:(Authz_types.User_id.t -> bool)
  -> candidate:(Authz_types.User_id.t -> candidate)
  -> Authz_permission_set_attachment_event.t
  -> (t, refusal) result

(** Puts a set on the person that an admission makes, whose way in names it.
    Refused with {!Unknown_permission_set} for a set that does not exist: a
    person never joins with more than the invitation or the entry says. *)
val add_holder
  :  t
  -> Authz_types.User_id.t
  -> Authz_types.Permission_set_id.t
  -> (t, refusal) result

(** Drops the set a person holds, when the principal is deleted. No record
    says so: the deletion of the principal does. A person who never held a set
    leaves the state as it was. *)
val forget_holder : t -> Authz_types.User_id.t -> t
