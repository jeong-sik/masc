open Lane_addon_types
open Result.Syntax

(* Only an operator-owned TOML declaration may hold record grants. *)
let operator_owned ~configuration ~source_access = match configuration, source_access with
  | Some _, Lane_addon_sources.Operator_configuration -> true
  | Some _, (Lane_addon_sources.Keeper _ | Lane_addon_sources.Unauthenticated) | None, _ -> false

let host_process_denied = "host_process execution requires operator configuration"

let authorize_execution ~access (package : Lane_addon_types.package) =
  match package.execution, access with
  | Lane_addon_types.Container _, (Lane_addon_sources.Operator_configuration | Keeper _ | Unauthenticated)
  | Lane_addon_types.Host_process _, Lane_addon_sources.Operator_configuration -> Ok ()
  | Lane_addon_types.Host_process _, (Lane_addon_sources.Keeper _ | Lane_addon_sources.Unauthenticated) ->
      Error host_process_denied

let same_access left right = match left, right with
  | Lane_addon_sources.Operator_configuration, Lane_addon_sources.Operator_configuration
  | Unauthenticated, Unauthenticated -> true
  | Keeper a, Keeper b -> String.equal a b
  | Operator_configuration, (Keeper _ | Unauthenticated)
  | Keeper _, (Operator_configuration | Unauthenticated)
  | Unauthenticated, (Operator_configuration | Keeper _) -> false

let operator_authority_is_operator_only = "only the operator can save operator_authority = true"
let marked_file_is_operator_only =
  "only the operator can change or remove a declaration that carries operator_authority = true"
let operator_sources_need_marker =
  "a binding that reads an operator-only source requires operator_authority = true"
let keeper_visibility_needs_marker =
  "a declaration only one Keeper may read requires operator_authority = true"
let marker_lifts_it = "; only the operator allows it, with operator_authority = true"

type declared_authority = { executes_as : Lane_addon_sources.access; reads_as : Lane_addon_sources.access }

(* RFC lane-declaration-operator-authority 3.2. A
   declaration file carries operator authority only when it says so, and the
   save path refuses that line from anyone else. An unmarked file may have
   been saved by anyone allowed to save its bytes, so its worker gets the least
   of those authorities. A Shared binding reads nothing an unauthenticated
   caller cannot read. A Keeper_only visibility comes from a webhook that
   carries the Keeper's identity or from an upstream Lane, and an upstream's
   can change after the save, so it names no saver. Nobody but the operator may
   save an operator-only binding. A marked Keeper_only declaration still reads
   as its Keeper, since only that Keeper sees its output. *)
let declared_authority (authority : Lane_addon_config.authority) visibility =
  match authority, visibility with
  | Lane_addon_config.Operator_marked, Lane_addon_visibility.Keeper_only keeper ->
      Ok {executes_as=Lane_addon_sources.Operator_configuration; reads_as=Lane_addon_sources.Keeper keeper}
  | Operator_marked, (Lane_addon_visibility.Shared | Lane_addon_visibility.Operator_only) ->
      Ok {executes_as=Lane_addon_sources.Operator_configuration; reads_as=Lane_addon_sources.Operator_configuration}
  | Unmarked, Lane_addon_visibility.Keeper_only _ -> Error keeper_visibility_needs_marker
  | Unmarked, Lane_addon_visibility.Shared ->
      Ok {executes_as=Lane_addon_sources.Unauthenticated; reads_as=Lane_addon_sources.Unauthenticated}
  | Unmarked, Lane_addon_visibility.Operator_only -> Error operator_sources_need_marker

(* The checks [authority] passes before the declaration's worker attaches. *)
let admit_with ~workspace ~configuration (d : Lane_addon_config.declaration) authority =
  let* () = Lane_webhook_grant.authorize_declaration ~base_path:workspace d in
  let* () = authorize_execution ~access:authority.executes_as d.package in
  let* () = Lane_addon_sources.authorize ~workspace ~access:authority.reads_as d.binding in
  Lane_addon_records.grants
    ~operator_owned:(operator_owned ~configuration ~source_access:authority.reads_as) d.binding
  |> Result.map (fun (_ : Lane_addon_records.grant list) -> ())

(* An unmarked refusal names the operator's line only
   when the line would lift it, that is when the same checks pass with the
   authority a marked file of this visibility gets. A marked Keeper_only file
   still reads as its Keeper, so its record grant is refused either way. *)
let admit_declared ~workspace ~configuration (d : Lane_addon_config.declaration) visibility authority =
  match admit_with ~workspace ~configuration d authority with
  | Ok () -> Ok ()
  | Error message ->
      let lifted = match d.authority with
        | Lane_addon_config.Operator_marked -> false
        | Unmarked ->
            (match declared_authority Lane_addon_config.Operator_marked visibility with
             | Ok marked -> Result.is_ok (admit_with ~workspace ~configuration d marked)
             | Error _ -> false) in
      Error (if lifted then message ^ marker_lifts_it else message)

(* What a running worker does that only the operator's line allows. *)
let operator_held (e : Lane_addon_instance.entry) = match e.Lane_addon_instance.package.execution, e.Lane_addon_instance.source_access with
  | Lane_addon_types.Host_process _, (Lane_addon_sources.Operator_configuration | Keeper _ | Unauthenticated)
  | Lane_addon_types.Container _, Lane_addon_sources.Operator_configuration -> true
  | Lane_addon_types.Container _, (Lane_addon_sources.Keeper _ | Unauthenticated) -> false

(* RFC lane-declaration-operator-authority 3.5. A file
   that carries the operator's line is the operator's: no one else may save
   over it or remove it, so no one else can swap what the operator vouched
   for. *)
let change_declaration_file ~access (authority : Lane_addon_config.authority) =
  match access, authority with
  | Lane_addon_sources.Operator_configuration, (Lane_addon_config.Operator_marked | Unmarked)
  | (Lane_addon_sources.Keeper _ | Unauthenticated), Lane_addon_config.Unmarked -> Ok ()
  | (Lane_addon_sources.Keeper _ | Unauthenticated), Lane_addon_config.Operator_marked ->
      Error marked_file_is_operator_only
