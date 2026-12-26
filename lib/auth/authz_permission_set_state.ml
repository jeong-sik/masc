(* See the interface. *)

open Authz_types
module E = Authz_permission_set_event
module A = Authz_permission_set_attachment_event
module Set_map = Map.Make (Permission_set_id)
module User_map = Map.Make (User_id)

type permission_set =
  { definition : E.definition
  ; created_at_ms : int
  ; revised_at_ms : int
  }

type t =
  { sets : permission_set Set_map.t
  ; deleted : Permission_set_id.Set.t
  ; held : Permission_set_id.t User_map.t
  }

let empty = { sets = Set_map.empty; deleted = Permission_set_id.Set.empty; held = User_map.empty }
let find t permission_set_id = Set_map.find_opt permission_set_id t.sets
let bindings t = Set_map.bindings t.sets
let held_by t user_id = User_map.find_opt user_id t.held

let holders t permission_set_id =
  User_map.fold
    (fun user_id held users ->
      if Permission_set_id.equal held permission_set_id then user_id :: users else users)
    t.held
    []
  |> List.rev
;;

type candidate =
  | Absent
  | Admin
  | Player
  | Member

type ways_in =
  { invitations : Invite_id.t list
  ; registrations : Registration_id.t list
  }

type refusal =
  | Not_an_admin of Authz_records.Author.t
  | Already_created of Permission_set_id.t
  | Name_taken of
      { name : E.Name.t
      ; holder : Permission_set_id.t
      }
  | Unknown_permission_set of Permission_set_id.t
  | Still_held of
      { permission_set_id : Permission_set_id.t
      ; holders : User_id.t list
      }
  | Still_named of
      { permission_set_id : Permission_set_id.t
      ; ways_in : ways_in
      }
  | Not_a_principal of User_id.t
  | Holder_is_an_admin of User_id.t
  | Holder_is_a_player of User_id.t
  | Already_attached of
      { user_id : User_id.t
      ; permission_set_id : Permission_set_id.t
      }
  | Not_attached of User_id.t

let set_label permission_set_id =
  Printf.sprintf "the permission set %s" (Permission_set_id.to_string permission_set_id)
;;

let user_label user_id = Printf.sprintf "the principal %s" (User_id.to_string user_id)

let ways_in_label { invitations; registrations } =
  let listed kind to_string = function
    | [] -> []
    | ids -> [ Printf.sprintf "%s %s" kind (String.concat ", " (List.map to_string ids)) ]
  in
  String.concat
    " and "
    (listed "the open invitations" Invite_id.to_string invitations
     @ listed "the open allowlist entries" Registration_id.to_string registrations)
;;

let refusal_to_string = function
  | Not_an_admin author ->
    Authz_records.Author.label author ^ " is not an Admin and writes no permission set"
  | Already_created permission_set_id -> set_label permission_set_id ^ " was created already"
  | Name_taken { name; holder } ->
    Printf.sprintf "%s is named %S already" (set_label holder) (E.Name.to_string name)
  | Unknown_permission_set permission_set_id -> set_label permission_set_id ^ " does not exist"
  | Still_held { permission_set_id; holders } ->
    Printf.sprintf
      "%s is held by %s; detach it first"
      (set_label permission_set_id)
      (String.concat ", " (List.map User_id.to_string holders))
  | Still_named { permission_set_id; ways_in } ->
    Printf.sprintf
      "%s is named by %s; revoke or remove them first"
      (set_label permission_set_id)
      (ways_in_label ways_in)
  | Not_a_principal user_id -> user_label user_id ^ " is not there"
  | Holder_is_an_admin user_id -> user_label user_id ^ " is an Admin and holds no permission set"
  | Holder_is_a_player user_id -> user_label user_id ^ " is a Player and holds no permission set"
  | Already_attached { user_id; permission_set_id } ->
    Printf.sprintf "%s holds %s already" (user_label user_id) (set_label permission_set_id)
  | Not_attached user_id -> user_label user_id ^ " holds no permission set"
;;

(* Only an Admin who acts writes a set or an attachment. *)
let check_admin ~author ~is_admin =
  match (author : Authz_records.Author.t) with
  | Authz_records.Author.Authenticated (Principal.Human user_id) when is_admin user_id -> Ok ()
  | Authz_records.Author.Authenticated (Principal.Human _ | Principal.Service _)
  | Authz_records.Author.Local_operator
  | Authz_records.Author.System_cron
  | Authz_records.Author.System_maintenance -> Error (Not_an_admin author)
;;

(* The set, other than [except], that already has [name]. *)
let named t ~except name =
  Set_map.fold
    (fun permission_set_id set found ->
      match found with
      | Some _ -> found
      | None ->
        if (not (Permission_set_id.equal permission_set_id except))
           && E.Name.equal set.definition.E.name name
        then Some permission_set_id
        else None)
    t.sets
    None
;;

let check_name t ~permission_set_id (definition : E.definition) =
  match named t ~except:permission_set_id definition.E.name with
  | Some holder -> Error (Name_taken { name = definition.E.name; holder })
  | None -> Ok ()
;;

open Result.Syntax

let apply_set t ~author ~at_ms ~is_admin ~ways_in event =
  let* () = check_admin ~author ~is_admin in
  match (event : E.t) with
  | E.Created { permission_set_id; definition } ->
    if Set_map.mem permission_set_id t.sets || Permission_set_id.Set.mem permission_set_id t.deleted
    then Error (Already_created permission_set_id)
    else (
      let* () = check_name t ~permission_set_id definition in
      let set = { definition; created_at_ms = at_ms; revised_at_ms = at_ms } in
      Ok { t with sets = Set_map.add permission_set_id set t.sets })
  | E.Revised { permission_set_id; definition } ->
    (match find t permission_set_id with
     | None -> Error (Unknown_permission_set permission_set_id)
     | Some set ->
       let* () = check_name t ~permission_set_id definition in
       let set = { set with definition; revised_at_ms = at_ms } in
       Ok { t with sets = Set_map.add permission_set_id set t.sets })
  | E.Deleted { permission_set_id } ->
    (match find t permission_set_id, holders t permission_set_id, ways_in permission_set_id with
     | None, (_ : User_id.t list), (_ : ways_in) ->
       Error (Unknown_permission_set permission_set_id)
     | Some (_ : permission_set), (_ :: _ as holders), (_ : ways_in) ->
       Error (Still_held { permission_set_id; holders })
     | Some (_ : permission_set), [], { invitations = []; registrations = [] } ->
       Ok
         { t with
           sets = Set_map.remove permission_set_id t.sets
         ; deleted = Permission_set_id.Set.add permission_set_id t.deleted
         }
     | Some (_ : permission_set), [], ways_in -> Error (Still_named { permission_set_id; ways_in }))
;;

let add_holder t user_id permission_set_id =
  match find t permission_set_id with
  | None -> Error (Unknown_permission_set permission_set_id)
  | Some (_ : permission_set) ->
    Ok { t with held = User_map.add user_id permission_set_id t.held }
;;

let apply_attachment t ~author ~is_admin ~candidate event =
  let* () = check_admin ~author ~is_admin in
  match (event : A.t) with
  | A.Attached { user_id; permission_set_id } ->
    (match find t permission_set_id, candidate user_id with
     | None, (_ : candidate) -> Error (Unknown_permission_set permission_set_id)
     | Some (_ : permission_set), Absent -> Error (Not_a_principal user_id)
     | Some (_ : permission_set), Admin -> Error (Holder_is_an_admin user_id)
     | Some (_ : permission_set), Player -> Error (Holder_is_a_player user_id)
     | Some (_ : permission_set), Member -> add_holder t user_id permission_set_id)
  | A.Detached { user_id } ->
    (match held_by t user_id with
     | None -> Error (Not_attached user_id)
     | Some (_ : Permission_set_id.t) -> Ok { t with held = User_map.remove user_id t.held })
;;

let forget_holder t user_id = { t with held = User_map.remove user_id t.held }
