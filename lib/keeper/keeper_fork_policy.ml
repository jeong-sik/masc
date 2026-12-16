type enrollment =
  { uid : Keeper_id.Uid.t
  ; slots : int
  ; panels : (string * string list) list
  ; slack : (string * string list) list
  ; discord : (string * string list) list
  }

type t = (string * enrollment) list

let ( let* ) = Result.bind
let ( let+ ) result f = Result.map f result

let one_destination channels =
  let module C = Keeper_continuation_channel in
  match channels with
  | [] -> true
  | None :: rest -> List.for_all Option.is_none rest
  | Some first :: rest ->
    C.is_routable first && List.for_all (Option.exists (C.same_route first)) rest
;;

let exact_keys allowed fields =
  match List.find_opt (fun (key, _) -> not (List.mem key allowed)) fields with
  | None -> Ok ()
  | Some (key, _) -> Error ("unknown keeper-forks key " ^ key)
;;

let rec map_entries read = function
  | [] -> Ok []
  | (key, value) :: rest ->
    let* item = read key value |> Result.map_error (fun why -> key ^ ": " ^ why) in
    let+ tail = map_entries read rest in
    (key, item) :: tail
;;

let targets scope node =
  let* outputs = Otoml.find_result node (Otoml.get_array Otoml.get_string) [] in
  let valid name = String.trim name <> "" && String.trim name = name in
  if not (valid scope && List.for_all valid outputs)
  then Error "a scope and each target must be nonblank and exact"
  else if List.length (List.sort_uniq String.compare outputs) <> List.length outputs
  then Error "duplicate target"
  else Ok outputs
;;

let parse_enrollment keeper node =
  let* _ = Keeper_id.Keeper_name.of_string keeper in
  let* fields = Otoml.find_result node Otoml.get_table [] in
  let* () = exact_keys ["keeper_id"; "slots"; "panels"; "slack"; "discord"] fields in
  let* id = Otoml.find_result node Otoml.get_string ["keeper_id"] in
  let* uid = Keeper_id.Uid.of_string id |> Result.map_error (fun _ -> "invalid keeper_id") in
  let* slots = Otoml.find_result node Otoml.get_integer ["slots"] in
  if slots < 0 then Error "slots must be nonnegative"
  else
    let section name =
      match List.assoc_opt name fields with
      | None -> Ok []
      | Some bindings ->
        let* rows = Otoml.find_result bindings Otoml.get_table [] in
        map_entries targets rows
    in
    let* panels = section "panels" in
    let* slack = section "slack" in
    let+ discord = section "discord" in
    { uid; slots; panels; slack; discord }
;;

let parse text =
  let* root = Otoml.Parser.from_string_result text in
  let* fields = Otoml.find_result root Otoml.get_table [] in
  let* () = exact_keys ["keepers"] fields in
  match fields with
  | [] -> Ok []
  | _ :: _ ->
    let* keepers = Otoml.find_result root Otoml.get_table ["keepers"] in
    map_entries parse_enrollment keepers
;;

let load ~base_path =
  let path =
    Filename.concat (Config_dir_resolver.config_root_path_for_base_path ~base_path)
      "keeper-forks.toml" in
  match Fs_compat.load_file_opt path with
  | None -> Ok []
  | Some text -> parse text
  | exception Sys_error detail -> Error detail
  | exception Unix.Unix_error (error, operation, _) ->
    Error (operation ^ ": " ^ Unix.error_message error)
;;

let is_empty = List.is_empty

let binding policy ~keeper ~uid =
  match List.assoc_opt keeper policy with
  | None -> Keeper_fork_report.Unconfigured
  | Some row ->
    if Keeper_fork_laws.eligible Keeper_id.Uid.equal Private false row.uid uid
    then Keeper_fork_report.Configured row.slots
    else Keeper_fork_report.Unbound row.slots
;;

let observe ~base_path ~keeper ~uid =
  match load ~base_path with
  | Error _ -> Keeper_fork_report.Unreadable
  | Ok p -> binding p ~keeper ~uid
;;

let slots policy ~keeper ~uid =
  match binding policy ~keeper ~uid with
  | Configured n -> n
  | Unconfigured | Unbound _ | Unreadable -> 0
;;

let allows_panel policy ~keeper ~uid ~reactive ~installation ~output =
  match List.assoc_opt keeper policy with
  | None -> false
  | Some row ->
    row.slots > 0
    && Keeper_fork_laws.eligible Keeper_id.Uid.equal Scoped reactive row.uid uid
    && Option.exists (List.mem output) (List.assoc_opt installation row.panels)
;;

let allows_dialogue policy ~keeper ~uid ~reactive (address:Keeper_fork_dialogue.address) =
  match List.assoc_opt keeper policy with
  | None -> false
  | Some row ->
    let targets = match address.route with Slack _ -> row.slack | Discord _ -> row.discord in
    let configured = Option.exists (List.mem address.channel)
        (List.assoc_opt address.workspace targets) in
    Keeper_fork_laws.dialogue_grant (row.slots > 0)
      (Option.exists (Keeper_id.Uid.equal row.uid) uid) reactive configured
;;
