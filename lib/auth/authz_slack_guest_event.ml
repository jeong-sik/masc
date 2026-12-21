(* See the interface. *)

open Authz_types

let ( let* ) = Result.bind

type subject =
  | By_code of
      { owner_link : Slack_link_id.t
      ; team_id : Slack_team_id.t
      ; slack_user_id : Slack_user_id.t
      }
  | Person of
      { team_id : Slack_team_id.t
      ; slack_user_id : Slack_user_id.t
      }
  | Channel of
      { team_id : Slack_team_id.t
      ; channel_id : Slack_channel_id.t
      }

type t =
  | Granted of
      { grant_id : Slack_guest_grant_id.t
      ; engine_name : Engine_name.t
      ; subject : subject
      }
  | Revoked of { grant_id : Slack_guest_grant_id.t }

let equal_subject a b =
  match a, b with
  | By_code a, By_code b ->
    Slack_link_id.equal a.owner_link b.owner_link && Slack_team_id.equal a.team_id b.team_id
    && Slack_user_id.equal a.slack_user_id b.slack_user_id
  | By_code _, (Person _ | Channel _) | (Person _ | Channel _), By_code _ -> false
  | Person a, Person b ->
    Slack_team_id.equal a.team_id b.team_id && Slack_user_id.equal a.slack_user_id b.slack_user_id
  | Channel a, Channel b ->
    Slack_team_id.equal a.team_id b.team_id && Slack_channel_id.equal a.channel_id b.channel_id
  | Person _, Channel _ | Channel _, Person _ -> false
;;

let invited_label = "invited"
let granted_label = "granted"
let granted_channel_label = "granted_channel"
let revoked_label = "revoked"

(* The members that a grant to a person and a grant to a channel share, then
   the one that names the subject. *)
let granted_body ?(scope = []) ~label ~grant_id ~engine_name ~team_id (subject_member, subject_value) =
  let* event = Authz_body.string label in
  let* grant_id = Authz_body.string (Slack_guest_grant_id.to_string grant_id) in
  let* engine_name = Authz_body.string (Engine_name.to_string engine_name) in
  let* team_id = Authz_body.string (Slack_team_id.to_string team_id) in
  let* subject_value = Authz_body.string subject_value in
  Authz_body.object_
    ([ "event", event
    ; "grant_id", grant_id
    ; "engine_name", engine_name
    ; "team_id", team_id
    ; subject_member, subject_value
    ] @ scope)
;;

let to_body = function
  | Granted { grant_id; engine_name; subject = By_code { team_id; slack_user_id; owner_link } } ->
    let* owner = Authz_body.string (Slack_link_id.to_string owner_link) in
    granted_body ~scope:[ "owner_link", owner ] ~label:invited_label ~grant_id ~engine_name ~team_id
      ("slack_user_id", Slack_user_id.to_string slack_user_id)
  | Granted { grant_id; engine_name; subject = Person { team_id; slack_user_id } } ->
    granted_body
      ~label:granted_label
      ~grant_id
      ~engine_name
      ~team_id
      ("slack_user_id", Slack_user_id.to_string slack_user_id)
  | Granted { grant_id; engine_name; subject = Channel { team_id; channel_id } } ->
    granted_body
      ~label:granted_channel_label
      ~grant_id
      ~engine_name
      ~team_id
      ("channel_id", Slack_channel_id.to_string channel_id)
  | Revoked { grant_id } ->
    let* event = Authz_body.string revoked_label in
    let* grant_id = Authz_body.string (Slack_guest_grant_id.to_string grant_id) in
    Authz_body.object_ [ "event", event; "grant_id", grant_id ]
;;

type error =
  | Not_an_object
  | Unknown_event of string
  | Wrong_members
  | Invalid_owner_link of Authz_id.error
  | Invalid_grant_id of Authz_id.error
  | Invalid_engine_name of Authz_id.error
  | Invalid_team_id of Authz_id.error
  | Invalid_slack_user_id of Authz_id.error
  | Invalid_channel_id of Authz_id.error

let error_to_string = function
  | Not_an_object -> "the body of a Slack guest record is an object"
  | Unknown_event label -> Printf.sprintf "%S is not an event of a Slack guest grant" label
  | Wrong_members -> "unexpected Slack invitation record fields"
  | Invalid_owner_link error -> "invalid Slack owner link: " ^ Authz_id.error_to_string error
  | Invalid_grant_id error -> "the grant id is not valid: " ^ Authz_id.error_to_string error
  | Invalid_engine_name error -> "the engine name is not valid: " ^ Authz_id.error_to_string error
  | Invalid_team_id error -> "the Slack team id is not valid: " ^ Authz_id.error_to_string error
  | Invalid_slack_user_id error ->
    "the Slack user id is not valid: " ^ Authz_id.error_to_string error
  | Invalid_channel_id error ->
    "the Slack channel id is not valid: " ^ Authz_id.error_to_string error
;;

let grant_id_of text =
  Result.map_error (fun error -> Invalid_grant_id error) (Slack_guest_grant_id.of_string text)
;;

(* The grant id, the engine name and the team id are read before the member
   that names the subject, in the order of the members. *)
let granted_of ~grant_id ~engine_name ~team_id ~subject_of =
  let* grant_id = grant_id_of grant_id in
  let* engine_name =
    Result.map_error (fun error -> Invalid_engine_name error) (Engine_name.of_string engine_name)
  in
  let* team_id =
    Result.map_error (fun error -> Invalid_team_id error) (Slack_team_id.of_string team_id)
  in
  let* subject = subject_of team_id in
  Ok (Granted { grant_id; engine_name; subject })
;;

let person_of text team_id =
  Result.map
    (fun slack_user_id -> Person { team_id; slack_user_id })
    (Result.map_error (fun error -> Invalid_slack_user_id error) (Slack_user_id.of_string text))
;;

let channel_of text team_id =
  Result.map
    (fun channel_id -> Channel { team_id; channel_id })
    (Result.map_error (fun error -> Invalid_channel_id error) (Slack_channel_id.of_string text))
;;

(* The members of a grant after [event]: the shared three, then [last], the
   member that names the subject, each a string. *)
let granted_members ~last ~subject_of members =
  match members with
  | [ ("grant_id", grant_id); ("engine_name", engine_name); ("team_id", team_id); (name, subject) ]
    when String.equal name last ->
    (match
       ( Authz_body.string_value grant_id
       , Authz_body.string_value engine_name
       , Authz_body.string_value team_id
       , Authz_body.string_value subject )
     with
     | Some grant_id, Some engine_name, Some team_id, Some subject ->
       granted_of ~grant_id ~engine_name ~team_id ~subject_of:(subject_of subject)
     | (None | Some _), (None | Some _), (None | Some _), (None | Some _) -> Error Wrong_members)
  | _ -> Error Wrong_members
;;

let of_body (body : Authz_body.t) =
  match body with
  | Authz_body.Object (("event", Authz_body.String event) :: members) ->
    if String.equal event invited_label
    then (
      match List.map (fun (k, v) -> k, Authz_body.string_value v) members with
      | [ "grant_id", Some grant_id; "engine_name", Some engine_name
        ; "team_id", Some team_id; "slack_user_id", Some user
        ; "owner_link", Some link ] ->
        let* owner_link =
          Result.map_error (fun e -> Invalid_owner_link e) (Slack_link_id.of_string link)
        in
        granted_of ~grant_id ~engine_name ~team_id ~subject_of:(fun team_id ->
          let* slack_user_id =
            Result.map_error (fun e -> Invalid_slack_user_id e) (Slack_user_id.of_string user)
          in
          Ok (By_code { owner_link; team_id; slack_user_id }))
      | _ -> Error Wrong_members)
    else if String.equal event granted_label
    then granted_members ~last:"slack_user_id" ~subject_of:person_of members
    else if String.equal event granted_channel_label
    then granted_members ~last:"channel_id" ~subject_of:channel_of members
    else if String.equal event revoked_label
    then (
      match members with
      | [ ("grant_id", grant_id) ] ->
        (match Authz_body.string_value grant_id with
         | Some grant_id ->
           let* grant_id = grant_id_of grant_id in
           Ok (Revoked { grant_id })
         | None -> Error Wrong_members)
      | _ -> Error Wrong_members)
    else Error (Unknown_event event)
  | Authz_body.Object _ -> Error Wrong_members
  | Authz_body.Null
  | Authz_body.Bool _
  | Authz_body.Int _
  | Authz_body.String _
  | Authz_body.List _ -> Error Not_an_object
;;
