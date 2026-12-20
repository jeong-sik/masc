open Result.Syntax
module Schema = Gql_field_error.Schema
module Arg = Schema.Arg
module Declarations = Keeper_oauth_declarations
module Provider = Keeper_oauth_provider

type state =
  | On
  | Off
  | Unreadable of string

type connection =
  { provider_id : string
  ; provider_label : string
  ; state : state
  }

type keeper_connections =
  { keeper : string
  ; connections : connection list
  }

(* The catalogs decide "attached" before the switch is asked, as in
   [Server_keeper_oauth.attached_tools_json]: a catalog that does not read is
   a problem row there, not an attached one. Any account's catalog attaches
   the service, since a turn offers every account's tools. [Ok None] is a
   file removed between the directory read and this one, so it is not an
   attachment. *)
let state_of_declared ~base_path ~keeper ~switched_off (provider : Provider.t) =
  let provider_id = provider.Provider.id in
  let read account =
    match Keeper_identity_tools.load ~base_path ~keeper_name:keeper ~provider_id ~account with
    | Ok held -> Ok (Option.is_some held)
    | Error problem when Keeper_oauth_account.is_default account -> Error ("catalog: " ^ problem)
    | Error problem ->
      Error
        (Printf.sprintf "catalog of %s: %s" (Keeper_oauth_account.to_string account) problem)
  in
  let held =
    match Keeper_identity_tools.attached_accounts ~base_path ~keeper_name:keeper ~provider_id with
    | Error problem -> Error ("catalogs: " ^ problem)
    | Ok accounts ->
      List.fold_left
        (fun held account ->
          let* held = held in
          Result.map (fun present -> held || present) (read account))
        (Ok false) accounts
  in
  match held with
  | Error problem -> Some (Unreadable problem)
  | Ok false -> None
  | Ok true ->
    (match switched_off with
     | Error problem -> Some (Unreadable ("switch list: " ^ problem))
     | Ok rows ->
       Some
         (if
            Keeper_identity_switch.is_off rows ~keeper_name:keeper
              ~provider_id:provider.Provider.id
          then Off
          else On))

let connections_of ~base_path ~declarations ~switched_off ~keeper =
  match Keeper_identity_tools.attached_provider_ids ~base_path ~keeper_name:keeper with
  | Error _ as unlisted -> unlisted
  | Ok [] -> Ok []
  | Ok attached ->
    Ok
      (List.filter_map
         (fun declaration ->
           let provider_id = Declarations.id_of declaration in
           if not (List.mem provider_id attached) then None
           else
             match declaration with
             | Declarations.Unreadable { problem; _ } ->
               Some
                 { provider_id
                 ; provider_label = provider_id
                 ; state = Unreadable ("declaration: " ^ problem)
                 }
             | Declarations.Declared provider ->
               Option.map
                 (fun state ->
                   { provider_id; provider_label = provider.Provider.label; state })
                 (state_of_declared ~base_path ~keeper ~switched_off provider))
         declarations)

let read ~base_path ~keepers =
  let declarations = Declarations.all () in
  (* Read once, so every row of one answer is judged by the same switch list. *)
  let switched_off = Keeper_identity_switch.disabled_rows ~base_path in
  let rec rows acc = function
    | [] -> Ok (List.rev acc)
    | keeper :: rest
      when List.exists (fun (row : keeper_connections) -> String.equal row.keeper keeper) acc ->
      rows acc rest
    | keeper :: rest ->
      (match connections_of ~base_path ~declarations ~switched_off ~keeper with
       | Error problem ->
         Error (Printf.sprintf "identity catalogs of %s cannot be listed: %s" keeper problem)
       | Ok connections -> rows ({ keeper; connections } :: acc) rest)
  in
  rows [] keepers

(* graphql-ocaml finds an enum value's name by physical equality, so the enum
   is declared over constant constructors, which are equal to themselves. The
   text of an unreadable state is the [detail] field. *)
type state_kind =
  | Kind_on
  | Kind_off
  | Kind_unreadable

let all_state_kinds = [ Kind_on; Kind_off; Kind_unreadable ]

let state_kind = function
  | On -> Kind_on
  | Off -> Kind_off
  | Unreadable _ -> Kind_unreadable

let state_kind_name = function
  | Kind_on -> "ON"
  | Kind_off -> "OFF"
  | Kind_unreadable -> "UNREADABLE"

let state_detail = function
  | On | Off -> None
  | Unreadable detail -> Some detail

let make_field ~read =
  let state_typ =
    Schema.enum "KeeperIdentityConnectionState"
      ~values:
        (List.map
           (fun kind -> Schema.enum_value (state_kind_name kind) ~value:kind)
           all_state_kinds)
  in
  let connection_typ =
    Schema.obj "KeeperIdentityAttachment"
      ~fields:
        [ Schema.field "providerId"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (c : connection) -> c.provider_id)
        ; Schema.field "providerLabel"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (c : connection) -> c.provider_label)
        ; Schema.field "state"
            ~typ:(Schema.non_null state_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (c : connection) -> state_kind c.state)
        ; Schema.field "detail"
            ~doc:"What does not read and why. Set exactly when state is UNREADABLE."
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (c : connection) -> state_detail c.state)
        ]
  in
  let keeper_typ =
    Schema.obj "KeeperIdentityConnections"
      ~fields:
        [ Schema.field "keeper"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (k : keeper_connections) -> k.keeper)
        ; Schema.field "connections"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null connection_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (k : keeper_connections) -> k.connections)
        ]
  in
  Schema.io_field "keeperIdentityConnections"
    ~doc:
      "The outside services each asked Keeper is attached to, and whether its \
       turns are handed their tools. A name the caller may not read has no \
       row. Nothing is stored."
    ~typ:(Schema.non_null (Schema.list (Schema.non_null keeper_typ)))
    ~args:Arg.[ arg "keepers" ~typ:(non_null (list (non_null string))) ]
    ~resolve:(fun info () keepers -> read info.Schema.ctx ~keepers)
