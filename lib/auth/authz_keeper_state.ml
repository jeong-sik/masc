(* See the interface. *)

open Authz_types
open Authz_records
module E = Authz_keeper_event
(* A Keeper is named by its owner and its id: two persons may each have a
   Keeper of one id, and they are two Keepers. Its engine name is unique
   across the whole installation. *)
module Keeper_map = Map.Make (struct
    type t = User_id.t * Keeper_id.t

    let compare (owner, keeper_id) (other_owner, other_keeper_id) =
      match User_id.compare owner other_owner with
      | 0 -> Keeper_id.compare keeper_id other_keeper_id
      | order -> order
    ;;
  end)

module Engine_name_map = Map.Make (Engine_name)

type keeper =
  { owner : User_id.t
  ; engine_name : Engine_name.t
  ; policy_id : Policy_id.t
  ; turn_scope : Authorization_scope.t
  ; runtime : Runtime_id.t option
  ; readers : E.readers
  }

type engine_owner =
  | Operator
  | Person of User_id.t * Keeper_id.t

type t =
  { keepers : keeper Keeper_map.t
  ; by_engine_name : engine_owner Engine_name_map.t
  }

let empty = { keepers = Keeper_map.empty; by_engine_name = Engine_name_map.empty }
let is_empty t = Engine_name_map.is_empty t.by_engine_name
let find t ~owner keeper_id = Keeper_map.find_opt (owner, keeper_id) t.keepers

let engine_owner t raw_name =
  match Engine_name.of_string raw_name with
  | Error _ -> None
  | Ok name -> Engine_name_map.find_opt name t.by_engine_name
;;

let find_by_engine_name t raw_name =
  match engine_owner t raw_name with
  | Some (Person (owner, keeper_id)) ->
    Option.map (fun keeper -> owner, keeper_id, keeper) (find t ~owner keeper_id)
  | Some Operator | None -> None
;;

let owned_by t user_id =
  Keeper_map.bindings t.keepers
  |> List.filter_map (fun ((owner, keeper_id), keeper) ->
    if User_id.equal owner user_id then Some (keeper_id, keeper) else None)
;;

let all t =
  Keeper_map.bindings t.keepers
  |> List.map (fun ((owner, keeper_id), keeper) -> owner, keeper_id, keeper)
;;

let operator_engine_names t =
  Engine_name_map.bindings t.by_engine_name
  |> List.filter_map (fun (name, owner) ->
    match owner with
    | Operator -> Some name
    | Person _ -> None)
;;

type refusal =
  | Already_made of Keeper_id.t
  | Engine_name_already_used of Engine_name.t
  | Policy_named_before of Policy_id.t
  | Not_made of Keeper_id.t
  | Made_for_another of
      { author : User_id.t
      ; user_id : User_id.t
      }
  | Runtime_not_made of Runtime_id.t
  | Not_the_owners_runtime of
      { keeper_id : Keeper_id.t
      ; runtime_id : Runtime_id.t
      ; runtime_owner : User_id.t
      }
  | User_not_active of User_id.t
  | Not_a_human of Principal.t
  | Not_a_keeper_author of Author.t

let refusal_to_string = function
  | Already_made id ->
    Printf.sprintf "its owner made the Keeper %s before" (Keeper_id.to_string id)
  | Engine_name_already_used name ->
    Printf.sprintf
      "the engine name %s was named by another Keeper before"
      (Engine_name.to_string name)
  | Policy_named_before id ->
    Printf.sprintf "the policy %s was named by another Keeper before" (Policy_id.to_string id)
  | Not_made id ->
    Printf.sprintf
      "the author never made a Keeper %s, and changes no Keeper of that id"
      (Keeper_id.to_string id)
  | Made_for_another { author; user_id } ->
    Printf.sprintf
      "%s makes a Keeper for %s, and a principal makes a Keeper only for themselves"
      (User_id.to_string author)
      (User_id.to_string user_id)
  | Runtime_not_made id ->
    Printf.sprintf "the Runtime %s was never made and has no owner" (Runtime_id.to_string id)
  | Not_the_owners_runtime { keeper_id; runtime_id; runtime_owner } ->
    Printf.sprintf
      "the Runtime %s is of %s, and the Keeper %s is given only a Runtime of its owner"
      (Runtime_id.to_string runtime_id)
      (User_id.to_string runtime_owner)
      (Keeper_id.to_string keeper_id)
  | User_not_active id ->
    Printf.sprintf "the principal %s is not active and writes no Keeper record" (User_id.to_string id)
  | Not_a_human principal ->
    Printf.sprintf
      "the principal %s is a service and writes no Keeper record"
      (Principal.to_string principal)
  | Not_a_keeper_author author -> Author.label author ^ " writes no Keeper record"
;;

let names_policy t policy_id =
  Keeper_map.exists (fun _ keeper -> Policy_id.equal keeper.policy_id policy_id) t.keepers
;;

(* Whose Keeper the record makes is judged first: a person who writes for
   another learns nothing of the Keepers of that other. *)
let make t ~author ~is_active ~keeper_id ~user_id ~engine_name ~policy_id ~turn_scope =
  if not (User_id.equal author user_id)
  then Error (Made_for_another { author; user_id })
  else if Keeper_map.mem (user_id, keeper_id) t.keepers
  then Error (Already_made keeper_id)
  else if Engine_name_map.mem engine_name t.by_engine_name
  then Error (Engine_name_already_used engine_name)
  else if names_policy t policy_id
  then Error (Policy_named_before policy_id)
  else if not (is_active user_id)
  then Error (User_not_active user_id)
  else
    Ok
      { keepers =
          Keeper_map.add
            (user_id, keeper_id)
            { owner = user_id
            ; engine_name
            ; policy_id
            ; turn_scope
            ; runtime = None
            ; readers = E.Owner_only
            }
            t.keepers
      ; by_engine_name = Engine_name_map.add engine_name (Person (user_id, keeper_id)) t.by_engine_name
      }
;;

(* An assignment names no person: the Keeper it names is the author's. A
   Keeper of that id that another person made is another Keeper, and the
   author has made none. *)
let assign t ~author ~is_active ~runtime_owner ~has_delegated_grant ~keeper_id ~runtime_id =
  match Keeper_map.find_opt (author, keeper_id) t.keepers with
  | None -> Error (Not_made keeper_id)
  | Some keeper ->
    if not (is_active author)
    then Error (User_not_active author)
    else (
      match runtime_owner runtime_id with
      | None -> Error (Runtime_not_made runtime_id)
      | Some runtime_owner ->
        if
          User_id.equal runtime_owner keeper.owner
          || has_delegated_grant ~grantee:keeper.owner runtime_id
        then
          Ok
            { t with
              keepers =
                Keeper_map.add
                  (author, keeper_id)
                  { keeper with runtime = Some runtime_id }
                  t.keepers
            }
        else Error (Not_the_owners_runtime { keeper_id; runtime_id; runtime_owner }))
;;

(* A readers change names no person either: the Keeper it names is the
   author's, so an Admin changes who reads only their own Keepers. *)
let set_readers t ~author ~is_active ~keeper_id ~readers =
  match Keeper_map.find_opt (author, keeper_id) t.keepers with
  | None -> Error (Not_made keeper_id)
  | Some keeper ->
    if not (is_active author)
    then Error (User_not_active author)
    else Ok { t with keepers = Keeper_map.add (author, keeper_id) { keeper with readers } t.keepers }
;;

(* The author is matched before the event, so a branch says what each author
   may write. Both the local operator and an active human Admin may commit
   [Operator_registered] (D3). *)
let apply
      t
      ~(author : Author.t)
      ~is_active
      ~is_admin
      ~runtime_owner
      ~has_delegated_grant
      (event : E.t)
  =
  match author, event with
  | Author.Local_operator, E.Operator_registered engine_name ->
    if Engine_name_map.mem engine_name t.by_engine_name
    then Error (Engine_name_already_used engine_name)
    else Ok { t with by_engine_name = Engine_name_map.add engine_name Operator t.by_engine_name }
  | Author.Authenticated (Principal.Human id), E.Operator_registered engine_name ->
    if not (is_active id)
    then Error (User_not_active id)
    else if not (is_admin id)
    then Error (Not_a_keeper_author author)
    else if Engine_name_map.mem engine_name t.by_engine_name
    then Error (Engine_name_already_used engine_name)
    else Ok { t with by_engine_name = Engine_name_map.add engine_name Operator t.by_engine_name }
  | ( (Author.Authenticated (Principal.Service _) | Author.System_cron | Author.System_maintenance)
    , E.Operator_registered _ ) -> Error (Not_a_keeper_author author)
  | ( Author.Authenticated (Principal.Human id)
    , E.Made { keeper_id; user_id; engine_name; policy_id; turn_scope } ) ->
    make t ~author:id ~is_active ~keeper_id ~user_id ~engine_name ~policy_id ~turn_scope
  | Author.Authenticated (Principal.Human id), E.Assigned { keeper_id; runtime_id } ->
    assign t ~author:id ~is_active ~runtime_owner ~has_delegated_grant ~keeper_id ~runtime_id
  | Author.Authenticated (Principal.Human id), E.Readers_set { keeper_id; readers } ->
    set_readers t ~author:id ~is_active ~keeper_id ~readers
  | ( Author.Authenticated (Principal.Service _ as principal)
    , (E.Made _ | E.Assigned _ | E.Readers_set _) ) -> Error (Not_a_human principal)
  | ( ( Author.Local_operator
      | Author.System_cron
      | Author.System_maintenance )
    , (E.Made _ | E.Assigned _ | E.Readers_set _) ) -> Error (Not_a_keeper_author author)
;;
