(* See the interface. *)

open Authz_types

let ( let* ) = Result.bind

type t =
  | Linked of
      { link_id : Slack_link_id.t
      ; user_id : User_id.t
      ; team_id : Slack_team_id.t
      ; slack_user_id : Slack_user_id.t
      }
  | Unlinked of { link_id : Slack_link_id.t }

let link_id = function
  | Linked { link_id; _ } | Unlinked { link_id } -> link_id
;;

let equal a b =
  match a, b with
  | Linked a, Linked b ->
    Slack_link_id.equal a.link_id b.link_id
    && User_id.equal a.user_id b.user_id
    && Slack_team_id.equal a.team_id b.team_id
    && Slack_user_id.equal a.slack_user_id b.slack_user_id
  | Unlinked a, Unlinked b -> Slack_link_id.equal a.link_id b.link_id
  | Linked _, Unlinked _ | Unlinked _, Linked _ -> false
;;

let linked_label = "linked"
let unlinked_label = "unlinked"

let to_body = function
  | Linked { link_id; user_id; team_id; slack_user_id } ->
    let* event = Authz_body.string linked_label in
    let* link_id = Authz_body.string (Slack_link_id.to_string link_id) in
    let* user_id = Authz_body.string (User_id.to_string user_id) in
    let* team_id = Authz_body.string (Slack_team_id.to_string team_id) in
    let* slack_user_id = Authz_body.string (Slack_user_id.to_string slack_user_id) in
    Authz_body.object_
      [ "event", event
      ; "link_id", link_id
      ; "user_id", user_id
      ; "team_id", team_id
      ; "slack_user_id", slack_user_id
      ]
  | Unlinked { link_id } ->
    let* event = Authz_body.string unlinked_label in
    let* link_id = Authz_body.string (Slack_link_id.to_string link_id) in
    Authz_body.object_ [ "event", event; "link_id", link_id ]
;;

type error =
  | Not_an_object
  | Unknown_event of string
  | Wrong_members
  | Invalid_link_id of Authz_id.error
  | Invalid_user_id of Authz_id.error
  | Invalid_team_id of Authz_id.error
  | Invalid_slack_user_id of Authz_id.error

let error_to_string = function
  | Not_an_object -> "the body of a Slack link record is an object"
  | Unknown_event label -> Printf.sprintf "%S is not an event of a Slack link" label
  | Wrong_members ->
    "the body of a link has the members event, link_id, user_id, team_id, and slack_user_id, \
     and that of an unlink event and link_id, in this order, each a string"
  | Invalid_link_id error -> "the link id is not valid: " ^ Authz_id.error_to_string error
  | Invalid_user_id error -> "the user id is not valid: " ^ Authz_id.error_to_string error
  | Invalid_team_id error -> "the Slack team id is not valid: " ^ Authz_id.error_to_string error
  | Invalid_slack_user_id error ->
    "the Slack user id is not valid: " ^ Authz_id.error_to_string error
;;

let link_id_of text =
  Result.map_error (fun error -> Invalid_link_id error) (Slack_link_id.of_string text)
;;

let linked_of ~link_id ~user_id ~team_id ~slack_user_id =
  let* link_id = link_id_of link_id in
  let* user_id =
    Result.map_error (fun error -> Invalid_user_id error) (User_id.of_string user_id)
  in
  let* team_id =
    Result.map_error (fun error -> Invalid_team_id error) (Slack_team_id.of_string team_id)
  in
  let* slack_user_id =
    Result.map_error
      (fun error -> Invalid_slack_user_id error)
      (Slack_user_id.of_string slack_user_id)
  in
  Ok (Linked { link_id; user_id; team_id; slack_user_id })
;;

let of_body (body : Authz_body.t) =
  match body with
  | Authz_body.Object (("event", Authz_body.String event) :: members) ->
    if String.equal event linked_label
    then (
      match members with
      | [ ("link_id", link_id)
        ; ("user_id", user_id)
        ; ("team_id", team_id)
        ; ("slack_user_id", slack_user_id)
        ] ->
        (match
           ( Authz_body.string_value link_id
           , Authz_body.string_value user_id
           , Authz_body.string_value team_id
           , Authz_body.string_value slack_user_id )
         with
         | Some link_id, Some user_id, Some team_id, Some slack_user_id ->
           linked_of ~link_id ~user_id ~team_id ~slack_user_id
         | (None | Some _), (None | Some _), (None | Some _), (None | Some _) ->
           Error Wrong_members)
      | _ -> Error Wrong_members)
    else if String.equal event unlinked_label
    then (
      match members with
      | [ ("link_id", link_id) ] ->
        (match Authz_body.string_value link_id with
         | Some link_id ->
           let* link_id = link_id_of link_id in
           Ok (Unlinked { link_id })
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
