module Author = Authz_records.Author
module R = Authz_record
module K = Authz_record.Kind
module Principal = Authz_types.Principal

type change =
  | Mode_changed of Authz_mode_event.event
  | Invite_issued of
      { invite_id : Authz_types.Invite_id.t
      ; role : Authz_invite_event.role
      ; expires_at_ms : int
      ; permission_set_id : Authz_types.Permission_set_id.t option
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

type error =
  { kind : Authz_record.Kind.t
  ; record_seq : int
  ; what : string
  }

(* The record's own envelope, with the change read from its body. *)
let shown (record : R.t) change =
  Ok
    (Some
       { seq = record.R.seq
       ; at_ms = record.R.at_ms
       ; author = record.R.author
       ; change
       })
;;

let unreadable (record : R.t) what =
  Error { kind = record.R.kind; record_seq = record.R.seq; what }
;;

(* Reads the body with the decoder of its kind, then turns the event into the
   change. A body that the decoder refuses is the caller's defect to report. *)
let read (record : R.t) ~of_body ~error_to_string ~change =
  match of_body record.R.body with
  | Error error -> unreadable record (error_to_string error)
  | Ok event -> shown record (change event)
;;

(* A record that the RFC does not show. Its kind is named at its call site
   below, so a new kind stops the compiler instead of being hidden by
   default. *)
let hidden = Ok None

let wrote user_id (record : R.t) =
  match record.R.author with
  | Author.Authenticated (Principal.Human author) -> Authz_types.User_id.equal author user_id
  | Author.Authenticated (Principal.Service (_ : Authz_types.Service_id.t))
  | Author.Local_operator
  | Author.System_cron
  | Author.System_maintenance -> false
;;

(* A session or a PAT that ended changes somebody's access only when another
   person ended it. The record says which one it was, and [owner], from the
   state, whose. *)
let ended (record : R.t) ~owner ~change =
  match owner with
  | None -> unreadable record "the state does not hold what the record ended"
  | Some user_id -> if wrote user_id record then hidden else shown record (change user_id)
;;

let of_record ~(state : Authz_state.t) (record : R.t) =
  match record.R.kind with
  | K.Mode_event ->
    read
      record
      ~of_body:Authz_mode_event.of_body
      ~error_to_string:Authz_mode_event.error_to_string
      ~change:(fun (event : Authz_mode_event.t) -> Mode_changed event.Authz_mode_event.event)
  | K.Invite ->
    read
      record
      ~of_body:Authz_invite_event.of_body
      ~error_to_string:Authz_invite_event.error_to_string
      ~change:(function
        | Authz_invite_event.Issued { invite_id; role; expires_at_ms; token_digest = _ } ->
          Invite_issued { invite_id; role; expires_at_ms; permission_set_id = None }
        | Authz_invite_event.Issued_narrowed
            { invite_id; permission_set_id; expires_at_ms; token_digest = _ } ->
          Invite_issued
            { invite_id
            ; role = Authz_invite_event.Member
            ; expires_at_ms
            ; permission_set_id = Some permission_set_id
            }
        | Authz_invite_event.Revoked { invite_id } -> Invite_revoked { invite_id })
  | K.Admission ->
    read
      record
      ~of_body:Authz_admission_event.of_body
      ~error_to_string:Authz_admission_event.error_to_string
      ~change:(fun (event : Authz_admission_event.t) ->
        Person_joined
          { user_id = event.Authz_admission_event.user_id
          ; identity = event.Authz_admission_event.identity
          ; through = event.Authz_admission_event.through
          })
  | K.Admin_assignment ->
    read
      record
      ~of_body:Authz_admin_event.of_body
      ~error_to_string:Authz_admin_event.error_to_string
      ~change:(function
        | Authz_admin_event.Granted { user_id } -> Admin_granted { user_id }
        | Authz_admin_event.Revoked { user_id; cause } -> Admin_revoked { user_id; cause })
  | K.Principal ->
    read
      record
      ~of_body:Authz_principal_event.of_body
      ~error_to_string:Authz_principal_event.error_to_string
      ~change:(function
        | Authz_principal_event.Disabled { user_id } -> Person_disabled { user_id }
        | Authz_principal_event.Enabled { user_id } -> Person_enabled { user_id }
        | Authz_principal_event.Deleted { user_id; identity } ->
          Person_deleted { user_id; identity })
  | K.Registration ->
    read
      record
      ~of_body:Authz_registration_event.of_body
      ~error_to_string:Authz_registration_event.error_to_string
      ~change:(function
        | Authz_registration_event.Registered { registration_id; identity } ->
          Allowlist_registered { registration_id; identity; permission_set_id = None }
        | Authz_registration_event.Registered_narrowed
            { registration_id; identity; permission_set_id } ->
          Allowlist_registered
            { registration_id; identity; permission_set_id = Some permission_set_id }
        | Authz_registration_event.Removed { registration_id } ->
          Allowlist_removed { registration_id })
  | K.Permission_set ->
    read
      record
      ~of_body:Authz_permission_set_event.of_body
      ~error_to_string:Authz_permission_set_event.error_to_string
      ~change:(function
        | Authz_permission_set_event.Created { permission_set_id; definition = _ } ->
          Permission_set_created { permission_set_id }
        | Authz_permission_set_event.Revised { permission_set_id; definition = _ } ->
          Permission_set_revised { permission_set_id }
        | Authz_permission_set_event.Deleted { permission_set_id } ->
          Permission_set_deleted { permission_set_id })
  | K.Permission_set_attachment ->
    read
      record
      ~of_body:Authz_permission_set_attachment_event.of_body
      ~error_to_string:Authz_permission_set_attachment_event.error_to_string
      ~change:(function
        | Authz_permission_set_attachment_event.Attached { user_id; permission_set_id } ->
          Permission_set_attached { user_id; permission_set_id }
        | Authz_permission_set_attachment_event.Detached { user_id } ->
          Permission_set_detached { user_id })
  | K.Permission_revocation ->
    read
      record
      ~of_body:Authz_revocation_event.of_body
      ~error_to_string:Authz_revocation_event.error_to_string
      ~change:(fun (event : Authz_revocation_event.t) ->
        Permission_revoked { subject = event.Authz_revocation_event.subject })
  | K.Revocation_cancel ->
    read
      record
      ~of_body:Authz_cancel_event.of_body
      ~error_to_string:Authz_cancel_event.error_to_string
      ~change:(fun (event : Authz_cancel_event.t) ->
        Block_cancelled { subject = event.Authz_cancel_event.subject })
  | K.Local_recovery -> shown record Recovery_recorded
  | K.Session ->
    (match Authz_session_event.of_body record.R.body with
     | Error error -> unreadable record (Authz_session_event.error_to_string error)
     | Ok (Authz_session_event.Issued _) -> hidden
     | Ok (Authz_session_event.Revoked { session_id }) ->
       ended
         record
         ~owner:
           (Option.map
              (fun (session : Authz_session_state.session) -> session.user_id)
              (Authz_session_state.find state.sessions session_id))
         ~change:(fun user_id -> Session_ended { session_id; user_id }))
  | K.Pat ->
    (match Authz_pat_event.of_body record.R.body with
     | Error error -> unreadable record (Authz_pat_event.error_to_string error)
     | Ok (Authz_pat_event.Issued _) -> hidden
     | Ok (Authz_pat_event.Revoked { pat_id }) ->
       ended
         record
         ~owner:
           (Option.map
              (fun (pat : Authz_pat_state.pat) -> pat.user_id)
              (Authz_pat_state.find state.pats pat_id))
         ~change:(fun user_id -> Pat_revoked { pat_id; user_id }))
  (* Kinds that the RFC leaves out (3.2): a person acting on what is their own,
     or a record of a machine, or too many to read. *)
  | K.Runtime_grant -> hidden
  | K.Delegate_policy -> hidden
  | K.Internal_service_credential -> hidden
  | K.Player_credential -> hidden
  | K.Trigger_evidence -> hidden
  | K.Lease_terminal_evidence -> hidden
  | K.Preauthorized_expiry -> hidden
  | K.Provider_account -> hidden
  | K.Runtime -> hidden
  | K.Keeper -> hidden
  | K.Operator_keeper -> hidden
  | K.Purge -> hidden
  | K.Slack_link -> hidden
  | K.Slack_guest -> hidden
;;

(* Newest first, so adding is a cons and a page is a prefix. [evicted] counts
   the entries the ring let go. *)
type t =
  { capacity : int
  ; recent : entry list
  ; length : int
  ; evicted : int
  }

let create ~capacity =
  if capacity < 1
  then Error `Capacity_not_positive
  else Ok { capacity; recent = []; length = 0; evicted = 0 }
;;

let capacity t = t.capacity
let length t = t.length

;;

let add t entry =
  let recent = entry :: t.recent in
  if t.length < t.capacity
  then { t with recent; length = t.length + 1 }
  else { t with recent = List.take t.capacity recent; evicted = t.evicted + 1 }
;;

type page =
  { entries : entry list
  ; more_in_ring : bool
  ; older_in_file : bool
  }

let page (t : t) ~before ~limit =
  let older =
    match before with
    | None -> t.recent
    | Some before -> List.filter (fun (entry : entry) -> entry.seq < before) t.recent
  in
  let entries = List.take limit older in
  { entries
  ; more_in_ring = List.compare_lengths entries older < 0
  ; older_in_file = t.evicted > 0
  }
;;
