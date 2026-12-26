(* See the interface. *)

open Authz_types
open Authz_records
module E = Authz_slack_link_event
module Link_map = Map.Make (Slack_link_id)

type link =
  { owner : User_id.t
  ; team_id : Slack_team_id.t
  ; slack_user_id : Slack_user_id.t
  }

type status =
  | Live
  | Unlinked

type entry =
  { link : link
  ; status : status
  }

(* Every link that was ever made, by its id. An unlinked one stays, so its id
   is not taken again. The links of an installation are few, one or two per
   person, so the questions about a Slack account or a person read them all
   instead of keeping an index beside them. *)
module Keepers = Map.Make (Engine_name)

type binding =
  { link_id : Slack_link_id.t
  ; app_id : Slack_app_id.t
  ; owner_link : Authz_record.Hash.t
  }

module References = Set.Make (String)

(* A schedule keeps only a registration reference. Fold the issued owner
   references from the same log as the current binding. A registration
   always reserves the same person and Slack account for this Keeper. *)
type reservation = { current : binding; issued : References.t }
type t = { links : entry Link_map.t; owners : reservation Keepers.t }

let registration t keeper =
  Option.bind (Keepers.find_opt keeper t.owners) (fun { current = binding; _ } ->
    Option.map (fun entry -> binding, entry.link) (Link_map.find_opt binding.link_id t.links))
;;

let owner_at_registration t keeper ~reference =
  match Keepers.find_opt keeper t.owners with
  | Some { current; issued } when References.mem reference issued ->
    Option.map (fun entry -> entry.link) (Link_map.find_opt current.link_id t.links)
  | None | Some _ -> None
;;

let matches_installation (binding, account) ~app_id ~team_id =
  Connector_laws.same_installation
    (String.equal (Slack_app_id.to_string binding.app_id) app_id)
    (String.equal (Slack_team_id.to_string account.team_id) team_id)
;;

let empty = { links = Link_map.empty; owners = Keepers.empty }
let mem t link_id = Link_map.mem link_id t.links

let find t link_id =
  match Link_map.find_opt link_id t.links with
  | Some { link; status = Live } -> Some link
  | Some { link = _; status = Unlinked } | None -> None
;;

let live_links t =
  Seq.filter_map
    (fun (link_id, entry) ->
      match entry with
      | { link; status = Live } -> Some (link_id, link)
      | { link = _; status = Unlinked } -> None)
    (Link_map.to_seq t.links)
;;

let link_of_account t ~team_id ~slack_user_id =
  Seq.find_map
    (fun (link_id, link) ->
      if Slack_team_id.equal link.team_id team_id
         && Slack_user_id.equal link.slack_user_id slack_user_id
      then Some (link_id, link.owner)
      else None)
    (live_links t)
;;

let links_of t user_id =
  List.of_seq (Seq.filter (fun (_, link) -> User_id.equal link.owner user_id) (live_links t))
;;

let forget_owner t user_id =
  { t with links = Link_map.map
    (fun entry ->
      match entry with
      | { link; status = Live } when User_id.equal link.owner user_id ->
        { entry with status = Unlinked }
      | { link = _; status = Live | Unlinked } -> entry)
    t.links }
;;

type refusal =
  | Owner_registration_refused
  | Link_id_used of Slack_link_id.t
  | Account_already_linked of Slack_link_id.t
  | Linked_for_another of
      { author : User_id.t
      ; user_id : User_id.t
      }
  | User_not_active of User_id.t
  | Not_a_human of Principal.t
  | Not_a_link_author of Author.t
  | Not_linked of Slack_link_id.t
  | Not_the_owner of Slack_link_id.t

let refusal_to_string = function
  | Owner_registration_refused -> "the Keeper does not accept this Slack owner registration"
  | Link_id_used id -> Printf.sprintf "the Slack link %s was made before" (Slack_link_id.to_string id)
  | Account_already_linked id ->
    Printf.sprintf "the Slack account is linked already, by the link %s" (Slack_link_id.to_string id)
  | Linked_for_another { author; user_id } ->
    Printf.sprintf
      "%s links a Slack account to %s, and a person links a Slack account only to themselves"
      (User_id.to_string author)
      (User_id.to_string user_id)
  | User_not_active id ->
    Printf.sprintf "the principal %s is not active and links no Slack account" (User_id.to_string id)
  | Not_a_human principal ->
    Printf.sprintf
      "the principal %s is a service and links no Slack account"
      (Principal.to_string principal)
  | Not_a_link_author author -> Author.label author ^ " writes no Slack link"
  | Not_linked id -> Printf.sprintf "no live Slack link %s" (Slack_link_id.to_string id)
  | Not_the_owner id ->
    Printf.sprintf "the Slack link %s is another person's" (Slack_link_id.to_string id)
;;

let link t ~author ~is_active ~link_id ~user_id ~team_id ~slack_user_id =
  if Link_map.mem link_id t.links
  then Error (Link_id_used link_id)
  else if not (User_id.equal author user_id)
  then Error (Linked_for_another { author; user_id })
  else if not (is_active user_id)
  then Error (User_not_active user_id)
  else (
    match link_of_account t ~team_id ~slack_user_id with
    | Some (linked, (_ : User_id.t)) -> Error (Account_already_linked linked)
    | None ->
      Ok
        { t with links = Link_map.add
           link_id
           { link = { owner = user_id; team_id; slack_user_id }; status = Live }
           t.links })
;;

(* The owner is compared before anything else of a live link, so another
   person learns only that the id names one. *)
let unlink t ~author ~link_id =
  match Link_map.find_opt link_id t.links with
  | None | Some { link = _; status = Unlinked } -> Error (Not_linked link_id)
  | Some ({ link; status = Live } as entry) ->
    if User_id.equal link.owner author
    then Ok { t with links = Link_map.add link_id { entry with status = Unlinked } t.links }
    else Error (Not_the_owner link_id)
;;

(* The author is matched before the event, so a branch says what each author
   may write. *)
let register t ~record_hash ~app_id ~manager ~author ~is_active ~engine_name ~link_id ~user_id ~team_id ~slack_user_id =
  let open Connector_laws in
  let previous =
    match registration t engine_name with
    | None -> Vacant
    | Some (_, account) ->
      if User_id.equal account.owner user_id && Slack_team_id.equal account.team_id team_id
         && Slack_user_id.equal account.slack_user_id slack_user_id
      then Same_account else Different_account
  in
  let allowed = User_id.equal user_id author && is_active author && manager author engine_name in
  match Connector_laws.register allowed previous with
  | Refuse -> Error Owner_registration_refused
  | Bind ->
    let bound =
      match link_of_account t ~team_id ~slack_user_id with
      | Some (id, owner) when Slack_link_id.equal id link_id && User_id.equal owner author -> Ok t
      | Some (id, _) -> Error (Account_already_linked id)
      | None -> link t ~author ~is_active ~link_id ~user_id ~team_id ~slack_user_id
    in
    Result.map
      (fun t ->
        let prior, issued =
          match Keepers.find_opt engine_name t.owners with
          | None -> None, References.empty
          | Some { current; issued } -> Some current, issued
        in
        let owner_link =
          Connector_laws.invitation_scope record_hash
            (Option.map (fun old -> old.owner_link) prior)
            (Option.exists (fun old -> Slack_link_id.equal link_id old.link_id) prior)
            (Option.exists (fun old -> Slack_app_id.equal app_id old.app_id) prior)
        in
        let current = { link_id; app_id; owner_link } in
        let issued = References.add (Authz_record.Hash.to_hex owner_link) issued in
        { t with owners = Keepers.add engine_name { current; issued } t.owners })
      bound
;;

let apply ?(manager = fun _ _ -> false) t ~record_hash ~(author : Author.t) ~is_active (event : E.t) =
  match author, event with
  | ( Author.Authenticated (Principal.Human id)
    , E.Linked { link_id; user_id; team_id; slack_user_id } ) ->
    link t ~author:id ~is_active ~link_id ~user_id ~team_id ~slack_user_id
  | Author.Authenticated (Principal.Human id),
    E.Registered { engine_name; app_id; link_id; user_id; team_id; slack_user_id } ->
    register t ~record_hash ~app_id ~manager ~author:id ~is_active ~engine_name ~link_id ~user_id ~team_id ~slack_user_id
  | Author.Authenticated (Principal.Human id), E.Unlinked { link_id } ->
    unlink t ~author:id ~link_id
  | Author.Authenticated (Principal.Service _ as principal), (E.Linked _ | E.Registered _ | E.Unlinked _) ->
    Error (Not_a_human principal)
  | ( (Author.Local_operator | Author.System_cron | Author.System_maintenance)
    , (E.Linked _ | E.Registered _ | E.Unlinked _) ) -> Error (Not_a_link_author author)
;;
