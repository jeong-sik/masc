type targets = (string * string list) list

type entry =
  { uid : Keeper_id.Uid.t
  ; slots : int
  ; panels : targets
  ; slack : targets
  ; discord : targets
  }

type t = (string * entry) list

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

let exact name = String.trim name <> "" && String.trim name = name

(* The rules [parse] reads a file by. [render] writes any [targets] that pass
   them as TOML that reads back equal, so an entry is built only here. *)
let rec check_targets seen = function
  | [] -> Ok ()
  | (scope, outputs) :: rest ->
    if List.mem scope seen then Error (scope ^ ": duplicate scope")
    else if not (exact scope && List.for_all exact outputs)
    then Error (scope ^ ": a scope and each target must be nonblank and exact")
    else if List.length (List.sort_uniq String.compare outputs) <> List.length outputs
    then Error (scope ^ ": duplicate target")
    else check_targets (scope :: seen) rest
;;

let make_entry ~uid ~slots ~panels ~slack ~discord =
  if slots < 0 then Error "slots must be nonnegative"
  else
    let* () = check_targets [] panels in
    let* () = check_targets [] slack in
    let+ () = check_targets [] discord in
    { uid; slots; panels; slack; discord }
;;

let targets _scope node = Otoml.find_result node (Otoml.get_array Otoml.get_string) []

let parse_enrollment keeper node =
  let* _ = Keeper_id.Keeper_name.of_string keeper in
  let* fields = Otoml.find_result node Otoml.get_table [] in
  let* () = exact_keys ["keeper_id"; "slots"; "panels"; "slack"; "discord"] fields in
  let* id = Otoml.find_result node Otoml.get_string ["keeper_id"] in
  let* uid = Keeper_id.Uid.of_string id |> Result.map_error (fun _ -> "invalid keeper_id") in
  let* slots = Otoml.find_result node Otoml.get_integer ["slots"] in
  let section name =
    match List.assoc_opt name fields with
    | None -> Ok []
    | Some bindings ->
      let* rows = Otoml.find_result bindings Otoml.get_table [] in
      map_entries targets rows
  in
  let* panels = section "panels" in
  let* slack = section "slack" in
  let* discord = section "discord" in
  make_entry ~uid ~slots ~panels ~slack ~discord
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

let path ~base_path =
  Filename.concat (Config_dir_resolver.config_root_path_for_base_path ~base_path)
    "keeper-forks.toml"
;;

let load ~base_path =
  match Fs_compat.load_file_opt (path ~base_path) with
  | None -> Ok []
  | Some text -> parse text
  | exception Sys_error detail -> Error detail
  | exception Unix.Unix_error (error, operation, _) ->
    Error (operation ^ ": " ^ Unix.error_message error)
;;

let is_empty = List.is_empty

let entry policy ~keeper = List.assoc_opt keeper policy

let set_entry policy ~keeper row =
  let keeper = Keeper_id.Keeper_name.to_string keeper in
  match row with
  | None -> List.remove_assoc keeper policy
  | Some row when List.mem_assoc keeper policy ->
    List.map (fun (name, old) -> name, if String.equal name keeper then row else old) policy
  | Some row -> policy @ [keeper, row]
;;

let equal_targets =
  List.equal (fun (a, xs) (b, ys) -> String.equal a b && List.equal String.equal xs ys)
;;

let equal =
  List.equal (fun (a, x) (b, y) ->
    String.equal a b && Keeper_id.Uid.equal x.uid y.uid && Int.equal x.slots y.slots
    && equal_targets x.panels y.panels && equal_targets x.slack y.slack
    && equal_targets x.discord y.discord)
;;

(* Empty sections are left out: [parse] reads a missing section as empty. *)
let render policy =
  let section name = function
    | [] -> []
    | rows ->
      [ name, Otoml.TomlTable (List.map (fun (scope, outputs) ->
          scope, Otoml.TomlArray (List.map (fun s -> Otoml.TomlString s) outputs)) rows) ] in
  let keeper (name, row) =
    name, Otoml.TomlTable
      ([ "keeper_id", Otoml.TomlString (Keeper_id.Uid.to_string row.uid)
       ; "slots", Otoml.TomlInteger row.slots ]
       @ section "panels" row.panels @ section "slack" row.slack @ section "discord" row.discord) in
  match policy with
  | [] -> ""
  | _ :: _ -> Otoml.Printer.to_string (Otoml.TomlTable ["keepers", Otoml.TomlTable (List.map keeper policy)])
;;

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
