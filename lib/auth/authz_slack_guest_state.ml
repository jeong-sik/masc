(* See the interface. *)

open Authz_types
open Authz_records
module E = Authz_slack_guest_event
module Grant_map = Map.Make (Slack_guest_grant_id)

let ( let* ) = Result.bind

type grant =
  { engine_name : Engine_name.t
  ; subject : E.subject
  }

type status =
  | Live
  | Revoked

type entry =
  { grant : grant
  ; status : status
  }

(* Every grant that was ever made, by its id. A revoked one stays, so its id
   is not taken again. The guests of a Keeper are few, a person or a channel
   or two, so the questions about a Keeper or a guest read them all instead
   of keeping an index beside them. *)
type t = entry Grant_map.t

let empty = Grant_map.empty
let mem t grant_id = Grant_map.mem grant_id t

let find t grant_id =
  match Grant_map.find_opt grant_id t with
  | Some { grant; status = Live } -> Some grant
  | Some { grant = _; status = Revoked } | None -> None
;;

let live_grants t =
  Seq.filter_map
    (fun (grant_id, entry) ->
      match entry with
      | { grant; status = Live } -> Some (grant_id, grant)
      | { grant = _; status = Revoked } -> None)
    (Grant_map.to_seq t)
;;

let grants_of_keeper t engine_name =
  List.of_seq
    (Seq.filter (fun (_, grant) -> Engine_name.equal grant.engine_name engine_name) (live_grants t))
;;

let live_grant_of t ~engine_name subject =
  Seq.find_map
    (fun (grant_id, grant) ->
      if Engine_name.equal grant.engine_name engine_name && E.equal_subject grant.subject subject
      then Some grant_id
      else None)
    (live_grants t)
;;

type channel =
  { channel_team_id : Slack_team_id.t
  ; channel_id : Slack_channel_id.t
  }

let admits t ~engine_name ~team_id ~slack_user_id ~channel =
  match live_grant_of t ~engine_name (E.Person { team_id; slack_user_id }) with
  | Some grant_id -> Some grant_id
  | None ->
    Option.bind channel (fun { channel_team_id; channel_id } ->
      live_grant_of t ~engine_name (E.Channel { team_id = channel_team_id; channel_id }))
;;

let forget_keeper t engine_name =
  Grant_map.map
    (fun entry ->
      match entry with
      | { grant; status = Live } when Engine_name.equal grant.engine_name engine_name ->
        { entry with status = Revoked }
      | { grant = _; status = Live | Revoked } -> entry)
    t
;;

type keeper =
  | Person_keeper of User_id.t
  | Operator_keeper

type refusal =
  | Grant_id_used of Slack_guest_grant_id.t
  | Unknown_keeper of Engine_name.t
  | Not_keeper_owner of
      { author : User_id.t
      ; engine_name : Engine_name.t
      }
  | Not_admin of
      { author : User_id.t
      ; engine_name : Engine_name.t
      }
  | User_not_active of User_id.t
  | Not_a_human of Principal.t
  | Not_a_guest_author of Author.t
  | Already_granted of Slack_guest_grant_id.t
  | Not_granted of Slack_guest_grant_id.t

let refusal_to_string = function
  | Grant_id_used id ->
    Printf.sprintf "the Slack guest grant %s was made before" (Slack_guest_grant_id.to_string id)
  | Unknown_keeper engine_name ->
    Printf.sprintf "no Keeper has the engine name %s" (Engine_name.to_string engine_name)
  | Not_keeper_owner { author; engine_name } ->
    Printf.sprintf
      "the Keeper %s is not of %s, and only its owner grants its Slack guests"
      (Engine_name.to_string engine_name)
      (User_id.to_string author)
  | Not_admin { author; engine_name } ->
    Printf.sprintf
      "%s is not an Admin, and only an Admin grants the Slack guests of the Operator Keeper %s"
      (User_id.to_string author)
      (Engine_name.to_string engine_name)
  | User_not_active id ->
    Printf.sprintf
      "the principal %s is not active and grants no Slack guest"
      (User_id.to_string id)
  | Not_a_human principal ->
    Printf.sprintf
      "the principal %s is a service and grants no Slack guest"
      (Principal.to_string principal)
  | Not_a_guest_author author -> Author.label author ^ " writes no Slack guest record"
  | Already_granted id ->
    Printf.sprintf
      "the Keeper has the guest already, by the grant %s"
      (Slack_guest_grant_id.to_string id)
  | Not_granted id -> Printf.sprintf "no live Slack guest grant %s" (Slack_guest_grant_id.to_string id)
;;

(* Whose the Keeper is is judged before whether the author is active, as a
   link judges for whom it is made first. An Admin is the one exception: on
   an Operator Keeper the role is the authority, and a disabled Admin holds
   none. *)
let may_change ~author ~is_active ~is_admin ~keeper_of engine_name =
  match keeper_of engine_name with
  | None -> Error (Unknown_keeper engine_name)
  | Some (Person_keeper owner) ->
    if not (User_id.equal owner author)
    then Error (Not_keeper_owner { author; engine_name })
    else if not (is_active author)
    then Error (User_not_active author)
    else Ok ()
  | Some Operator_keeper ->
    if not (is_active author)
    then Error (User_not_active author)
    else if not (is_admin author)
    then Error (Not_admin { author; engine_name })
    else Ok ()
;;

let grant t ~author ~is_active ~is_admin ~keeper_of ~grant_id ~engine_name ~subject =
  if Grant_map.mem grant_id t
  then Error (Grant_id_used grant_id)
  else
    let* () = may_change ~author ~is_active ~is_admin ~keeper_of engine_name in
    match live_grant_of t ~engine_name subject with
    | Some granted -> Error (Already_granted granted)
    | None -> Ok (Grant_map.add grant_id { grant = { engine_name; subject }; status = Live } t)
;;

let revoke t ~author ~is_active ~is_admin ~keeper_of ~grant_id =
  match Grant_map.find_opt grant_id t with
  | None | Some { grant = _; status = Revoked } -> Error (Not_granted grant_id)
  | Some ({ grant; status = Live } as entry) ->
    let* () = may_change ~author ~is_active ~is_admin ~keeper_of grant.engine_name in
    Ok (Grant_map.add grant_id { entry with status = Revoked } t)
;;

(* The author is matched before the event, so a branch says what each author
   may write. *)
let apply t ~(author : Author.t) ~is_active ~is_admin ~keeper_of (event : E.t) =
  match author, event with
  | Author.Authenticated (Principal.Human id), E.Granted { grant_id; engine_name; subject } ->
    grant t ~author:id ~is_active ~is_admin ~keeper_of ~grant_id ~engine_name ~subject
  | Author.Authenticated (Principal.Human id), E.Revoked { grant_id } ->
    revoke t ~author:id ~is_active ~is_admin ~keeper_of ~grant_id
  | Author.Authenticated (Principal.Service _ as principal), (E.Granted _ | E.Revoked _) ->
    Error (Not_a_human principal)
  | ( (Author.Local_operator | Author.System_cron | Author.System_maintenance)
    , (E.Granted _ | E.Revoked _) ) -> Error (Not_a_guest_author author)
;;
