(** See server_keeper_login_sharing.mli. *)

module Sharing = Keeper_login_sharing
module Tools = Keeper_identity_tools
module Pending = Keeper_oauth_pending
module Provider = Keeper_oauth_provider
module Oauth = Server_keeper_oauth
open Result.Syntax

let named_provider ~provider_id ~account =
  let* provider = Oauth.provider_of_id provider_id in
  let+ () = Provider.accepts_account provider account in
  provider
;;

let choices ~(config : Workspace.config) ~provider_id ~account =
  let* provider = named_provider ~provider_id ~account in
  let+ names = Keeper_meta_store.keeper_names_result config in
  let row keeper =
    match Oauth.may_use ~config keeper with
    | Error (_ : string) -> None
    | Ok () ->
      let login word = "login", `String word in
      let holds =
        match Sharing.held ~base_path:config.base_path ~provider ~account keeper with
        | Sharing.No_login -> login "none"
        | Sharing.Its_own -> login "its_own"
        | Sharing.The_shared_one -> login "shared"
        | Sharing.Not_known problem -> "problem", `String problem
      in
      Some (`Assoc [ "keeper", `String keeper; holds ])
  in
  `Assoc
    [ "provider", `String provider.id
    ; "account", `String (Keeper_oauth_account.to_string account)
    ; "keepers", `List (List.filter_map row names)
    ]
;;

(* A Keeper that came to the login may still have the list of another account
   that it had under this name. Only the Keepers that had this login before say
   what its tools are; the others get that list, and so does one that an
   earlier request left without. *)
let tools_for ~transports ~config ~source ~(provider : Provider.t) ~account ~now
      (joined : Sharing.joined) =
  let base_path = config.Workspace.base_path in
  let tools_of keepers = Sharing.tools_of ~base_path ~provider ~account keepers in
  let had_it user =
    (not (List.mem user joined.came))
    ||
    match source with
    | Sharing.The_login_of owner -> String.equal user owner
    | Sharing.The_shared_login -> false
  in
  let lacking =
    List.filter (fun user -> (not (had_it user)) || Option.is_none (tools_of [ user ])) joined.users
  in
  let+ catalog, lacking =
    match tools_of (List.filter had_it joined.users), joined.users with
    | Some catalog, _ -> Ok (catalog, lacking)
    | None, [] -> Error "no keeper uses the login"
    | None, asking :: _ ->
      let attachment =
        Pending.capture_attachment (Pending.for_base_path base_path) ~keeper:asking
          ~provider_id:provider.id ~account
      in
      let+ catalog =
        Tools.refresh ~attachment ~transports ~config ~keeper_name:asking ~provider ~now ()
      in
      catalog, List.filter (fun user -> not (String.equal user asking)) lacking
  in
  List.length catalog.Tools.tools, Sharing.give_tools ~base_path ~account ~catalog lacking
;;

let share ?transports ~clock ~(config : Workspace.config) ~source ~provider_id ~account ~keepers
    ~now () =
  let base_path = config.base_path in
  let transports =
    match transports with
    | Some transports -> transports
    | None -> Tools.http_transports ~clock
  in
  let* provider = named_provider ~provider_id ~account in
  let+ (joined : Sharing.joined) =
    Sharing.share ~base_path ~may_use:(Oauth.may_use ~config) ~source ~provider ~account ~keepers
  in
  Oauth.forget_drive_quota ~base_path ~provider ~account joined.came;
  let names = Json_util.json_string_list in
  let tools =
    match tools_for ~transports ~config ~source ~provider ~account ~now joined with
    | Error problem -> [ "tools_problem", `String problem ]
    | Ok (count, without_tools) ->
      [ "tool_count", `Int count
      ; ( "without_tools"
        , `List
            (List.map
               (fun (keeper, reason) ->
                 `Assoc [ "keeper", `String keeper; "reason", `String reason ])
               without_tools) )
      ]
  in
  `Assoc
    ([ "provider", `String provider.id
     ; "account", `String (Keeper_oauth_account.to_string account)
     ; "keepers", names joined.users
     ; "added", names joined.came
     ; "not_added", names (Sharing.not_joined joined keepers)
     ]
     @ Option.fold ~none:[] ~some:(fun reason -> [ "stopped", `String reason ]) joined.stopped
     @ tools)
;;

let revoked ?transports ~clock ~config ~provider ~now = function
  | Sharing.Still_there _ -> Oauth.Revoke_not_sent "the login was not deleted"
  | Sharing.Deleted (Error problem) -> Oauth.Revoke_not_sent problem
  | Sharing.Deleted (Ok None) ->
    Oauth.Revoke_not_sent "there was no login here that nobody else uses"
  | Sharing.Deleted (Ok (Some (login : Keeper_shared_login.t))) ->
    Oauth.revoke_login ?transports ~clock ~config ~provider ~refresh_token:login.refresh_token
      ~client:(Ok (Some login.client.Keeper_oauth_client_store.binding))
      ~client_issuer:login.client.Keeper_oauth_client_store.issuer ~now ()
;;

let delete ?transports ~clock ~(config : Workspace.config) ~provider_id ~account ~revoke ~now () =
  let base_path = config.base_path in
  let* provider = named_provider ~provider_id ~account in
  let+ (deleted : Sharing.deleted) = Sharing.delete ~base_path ~provider ~account in
  Oauth.forget_drive_quota ~base_path ~provider ~account deleted.former_users;
  let revocation =
    if revoke
    then revoked ?transports ~clock ~config ~provider ~now deleted.outcome
    else Oauth.Revoke_not_asked
  in
  let about =
    [ "provider", `String provider.id
    ; "account", `String (Keeper_oauth_account.to_string account)
    ; "provider_label", `String provider.label
    ; "at", `Float now
    ; "revocation", Oauth.revocation_to_json revocation
    ]
  in
  let receipt_problems =
    List.filter_map
      (fun keeper ->
        let receipt =
          `Assoc
            (("keeper", `String keeper)
             :: ("deleted", `Assoc [ "use_of_shared_login", `Bool true ])
             :: about)
        in
        match
          Oauth.write_disconnect_receipt ~base_path ~keeper_name:keeper ~provider_id:provider.id
            ~account receipt
        with
        | Ok () -> None
        | Error problem -> Some (`String (keeper ^ ": " ^ problem)))
      deleted.former_users
  in
  let left =
    match deleted.outcome with
    | Sharing.Deleted _ -> []
    | Sharing.Still_there { why; users } ->
      [ "stopped", `String why; "still_used_by", Json_util.json_string_list users ]
  in
  `Assoc
    (("keepers", Json_util.json_string_list deleted.former_users)
     :: about
     @ left
     @ match receipt_problems with
       | [] -> []
       | _ :: _ -> [ "receipt_problems", `List receipt_problems ])
;;
