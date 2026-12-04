type t =
  | Shown
  | Withheld

let of_admission engine_name =
  match Runtime_account_access.engine_keeper_admission engine_name with
  | Runtime_account_access.Registered_operator_keeper -> Shown
  (* Only the owner reads a Person Keeper's private fields. An Admin who owns
     one reads them on that Keeper's own routes, not in the view every Admin
     session shares. *)
  | Runtime_account_access.Active_person_keeper _
  | Runtime_account_access.Owner_disabled _ -> Withheld
  (* No registration names a reader. *)
  | Runtime_account_access.Unregistered_keeper -> Withheld
  (* The access state was not read, so the Keeper's kind is not known. *)
  | Runtime_account_access.Authz_uncertain -> Withheld
;;

let of_engine_name audience engine_name =
  match audience with
  (* A Member reads this view, and a Member reads no Keeper's private fields
     but those of its own Person Keeper, on that Keeper's own routes. *)
  | Dashboard_projection_read.Every_reader -> Withheld
  | Admin_sessions -> of_admission engine_name
;;
