(* See the interface. *)

module R = Login_routes
module V = Authz_change_view
module T = Authz_types
module Subj = Authz_records.Subject

open Result.Syntax
let path = "/api/v1/auth/changes"
let max_limit = 100
let default_limit = 50
let head_hash_chars = 8
let refused status text = R.json status [ "error", `String text ]

(* ---- the query ---- *)

type query =
  { before : int option
  ; limit : int
  }

type query_refusal =
  | Unknown_key of string
  | Repeated_key of string
  | Not_a_number of
      { key : string
      ; value : string
      }
  | Limit_out_of_range of int

let query_refusal_text = function
  | Unknown_key key -> Printf.sprintf "the query key %s is not one of before, limit" key
  | Repeated_key key -> Printf.sprintf "the query key %s is given more than once" key
  | Not_a_number { key; value } -> Printf.sprintf "%s=%s is not a plain number" key value
  | Limit_out_of_range limit -> Printf.sprintf "limit=%d is not between 1 and %d" limit max_limit
;;

(* Digits only, so a sign, a space, a hex prefix or an underscore is not read as
   part of a number. [int_of_string_opt] refuses what does not fit. *)
let natural key value =
  let digits = (not (String.equal value "")) && String.for_all (function '0' .. '9' -> true | _ -> false) value in
  match digits, int_of_string_opt value with
  | true, Some number -> Ok number
  | true, None | false, (None | Some _) -> Error (Not_a_number { key; value })
;;

let query_of_pairs pairs =
  let* () =
    List.fold_left
      (fun checked (name, (_ : string)) ->
        let* () = checked in
        match name with
        | "before" | "limit" -> Ok ()
        | unknown -> Error (Unknown_key unknown))
      (Ok ())
      pairs
  in
  let one key =
    match List.filter (fun (name, (_ : string)) -> String.equal name key) pairs with
    | [] -> Ok None
    | [ (_ : string), value ] -> Ok (Some value)
    | _ :: _ :: _ -> Error (Repeated_key key)
  in
  let* before =
    let* given = one "before" in
    match given with
    | None -> Ok None
    | Some value -> Result.map Option.some (natural "before" value)
  in
  let* limit =
    let* given = one "limit" in
    match given with
    | None -> Ok default_limit
    | Some value ->
      let* limit = natural "limit" value in
      if limit >= 1 && limit <= max_limit then Ok limit else Error (Limit_out_of_range limit)
  in
  Ok { before; limit }
;;

(* ---- the answer ---- *)

let author_json (author : Authz_records.Author.t) =
  match author with
  | Authz_records.Author.Authenticated (T.Principal.Human user_id) ->
    `Assoc [ "kind", `String "human"; "user_id", `String (T.User_id.to_string user_id) ]
  | Authz_records.Author.Authenticated (T.Principal.Service service_id) ->
    `Assoc [ "kind", `String "service"; "service_id", `String (T.Service_id.to_string service_id) ]
  | Authz_records.Author.Local_operator -> `Assoc [ "kind", `String "local_operator" ]
  | Authz_records.Author.System_cron -> `Assoc [ "kind", `String "system_cron" ]
  | Authz_records.Author.System_maintenance -> `Assoc [ "kind", `String "system_maintenance" ]
;;

let subject_json (subject : Subj.t) =
  let one kind id = `Assoc [ "kind", `String kind; "id", `String id ] in
  match subject with
  | Subj.Grant id -> one "grant" (T.Grant_id.to_string id)
  | Subj.Credential id -> one "credential" (T.Provider_account_id.to_string id)
  | Subj.Principal (T.Principal.Human id) -> one "human" (T.User_id.to_string id)
  | Subj.Principal (T.Principal.Service id) -> one "service" (T.Service_id.to_string id)
  | Subj.Runtime id -> one "runtime" (T.Runtime_id.to_string id)
  | Subj.Session id -> one "session" (T.Session_id.to_string id)
  | Subj.Pat id -> one "pat" (T.Pat_id.to_string id)
  | Subj.Service_credential id -> one "service_credential" (T.Service_credential_id.to_string id)
  | Subj.Player_credential id -> one "player_credential" (T.Player_credential_id.to_string id)
  | Subj.Invite id -> one "invite" (T.Invite_id.to_string id)
  | Subj.Registration id -> one "registration" (T.Registration_id.to_string id)
  | Subj.Policy id -> one "policy" (T.Policy_id.to_string id)
  | Subj.Permission_set id -> one "permission_set" (T.Permission_set_id.to_string id)
  | Subj.Keeper_conversation { owner; conversation_id } ->
    `Assoc
      [ "kind", `String "keeper_conversation"
      ; "owner", `String (T.User_id.to_string owner)
      ; "id", `String (T.Conversation_id.to_string conversation_id)
      ]
  | Subj.Slack_link id -> one "slack_link" (T.Slack_link_id.to_string id)
  | Subj.Slack_guest_grant id -> one "slack_guest_grant" (T.Slack_guest_grant_id.to_string id)
;;

let through_json (through : Authz_admission_event.through) =
  match through with
  | Authz_admission_event.Invite id ->
    `Assoc [ "kind", `String "invite"; "id", `String (T.Invite_id.to_string id) ]
  | Authz_admission_event.Registration id ->
    `Assoc [ "kind", `String "registration"; "id", `String (T.Registration_id.to_string id) ]
;;

(* The identity is shown as the member list shows it, so the dashboard reads it
   with the same decoder. *)
let identity_json identity =
  Result.map Authz_body.to_yojson (Authz_external_identity.to_body identity)
;;

let change_json (change : V.change) =
  let shown name fields = Ok (`Assoc (("kind", `String name) :: fields)) in
  let user_id id = "user_id", `String (T.User_id.to_string id) in
  let invite_id id = "invite_id", `String (T.Invite_id.to_string id) in
  let registration_id id = "registration_id", `String (T.Registration_id.to_string id) in
  let permission_set_id id = "permission_set_id", `String (T.Permission_set_id.to_string id) in
  (* Only a way in that narrows has the member. *)
  let narrowed_to set = List.map permission_set_id (Option.to_list set) in
  match change with
  | V.Mode_changed event -> shown "mode_changed" [ "mode", `String (Authz_mode_event.event_label event) ]
  | V.Invite_issued { invite_id = id; role; expires_at_ms; permission_set_id = set } ->
    shown
      "invite_issued"
      ([ invite_id id
       ; "role", `String (Authz_invite_event.role_label role)
       ; "expires_at_ms", `Int expires_at_ms
       ]
       @ narrowed_to set)
  | V.Invite_revoked { invite_id = id } -> shown "invite_revoked" [ invite_id id ]
  | V.Person_joined { user_id = id; identity; through } ->
    let* identity = identity_json identity in
    shown "person_joined" [ user_id id; "identity", identity; "through", through_json through ]
  | V.Admin_granted { user_id = id } -> shown "admin_granted" [ user_id id ]
  | V.Admin_revoked { user_id = id; cause } ->
    shown "admin_revoked" [ user_id id; "cause", `String (Authz_admin_event.cause_label cause) ]
  | V.Person_disabled { user_id = id } -> shown "person_disabled" [ user_id id ]
  | V.Person_enabled { user_id = id } -> shown "person_enabled" [ user_id id ]
  | V.Person_deleted { user_id = id; identity } ->
    let* identity = identity_json identity in
    shown "person_deleted" [ user_id id; "identity", identity ]
  | V.Allowlist_registered { registration_id = id; identity; permission_set_id = set } ->
    let* identity = identity_json identity in
    shown "allowlist_registered" ([ registration_id id; "identity", identity ] @ narrowed_to set)
  | V.Allowlist_removed { registration_id = id } -> shown "allowlist_removed" [ registration_id id ]
  | V.Permission_set_created { permission_set_id = id } ->
    shown "permission_set_created" [ permission_set_id id ]
  | V.Permission_set_revised { permission_set_id = id } ->
    shown "permission_set_revised" [ permission_set_id id ]
  | V.Permission_set_deleted { permission_set_id = id } ->
    shown "permission_set_deleted" [ permission_set_id id ]
  | V.Permission_set_attached { user_id = user; permission_set_id = set } ->
    shown "permission_set_attached" [ user_id user; permission_set_id set ]
  | V.Permission_set_detached { user_id = id } -> shown "permission_set_detached" [ user_id id ]
  | V.Permission_revoked { subject } -> shown "permission_revoked" [ "subject", subject_json subject ]
  | V.Block_cancelled { subject } -> shown "block_cancelled" [ "subject", subject_json subject ]
  | V.Session_ended { session_id; user_id = id } ->
    shown
      "session_ended"
      [ "session_id", `String (T.Session_id.to_string session_id); user_id id ]
  | V.Pat_revoked { pat_id; user_id = id } ->
    shown "pat_revoked" [ "pat_id", `String (T.Pat_id.to_string pat_id); user_id id ]
  | V.Recovery_recorded -> shown "recovery_recorded" []
;;

let entry_json (entry : V.entry) =
  let* change = change_json entry.V.change in
  Ok
    (`Assoc
        [ "seq", `Int entry.V.seq
        ; "at_ms", `Int entry.V.at_ms
        ; "author", author_json entry.V.author
        ; "change", change
        ])
;;

(* The error names the [seq] of the change that could not be shown, so the
   Admin who reads a 500 can tell which one it was. *)
let rec entries_json acc = function
  | [] -> Ok (List.rev acc)
  | (entry : V.entry) :: rest ->
    (match entry_json entry with
     | Error error -> Error (entry.V.seq, error)
     | Ok json -> entries_json (json :: acc) rest)
;;

(* [next_seq] is the position of the next record, so the last one is below it
   (the first record is 1). *)
let head_json head =
  let hash = Authz_record.Hash.to_hex (Authz_record.head_hash head) in
  `Assoc
    [ "seq", `Int (Authz_record.next_seq head - 1)
    ; "hash", `String (String.sub hash 0 (min head_hash_chars (String.length hash)))
    ]
;;

let list (t : R.t) request ~query =
  match R.admin_reading_snapshot t request with
  | Error answer -> answer
  | Ok snapshot ->
    (match query_of_pairs query with
     | Error refusal -> refused R.Bad_request_400 (query_refusal_text refusal)
     | Ok { before; limit } ->
       (match snapshot.Authz_zone.changes with
        | None -> refused R.Service_unavailable_503 "this process keeps no access changes"
        | Some ring ->
          let page = V.page ring ~before ~limit in
          (match entries_json [] page.V.entries with
           | Error (seq, error) ->
             refused
               R.Internal_error_500
               (Printf.sprintf
                  "the identity of the change at seq %d is not shown: %s"
                  seq
                  (Authz_body.error_to_string error))
           | Ok changes ->
             R.json
               R.Ok_200
               [ "changes", `List changes
               ; "head", head_json snapshot.Authz_zone.head
               ; "more", `Bool page.V.more_in_ring
               ; "older", `Bool page.V.older_in_file
               ])))
;;
