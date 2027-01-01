module Schema = Runtime_schema
module Edit = Runtime_models_edit
module S = Set.Make (String)
open Result.Syntax

type route = Model of Otoml.t | Patchbay of { run_id : string }
type t = { lane : Schema.addon_lane; route : route }

let entries label = function
  | Otoml.TomlInlineTable fields | Otoml.TomlTable fields -> Ok fields
  | Otoml.TomlString _ | Otoml.TomlBoolean _ | Otoml.TomlInteger _
  | Otoml.TomlFloat _ | Otoml.TomlLocalTime _ | Otoml.TomlLocalDate _
  | Otoml.TomlLocalDateTime _ | Otoml.TomlOffsetDateTime _
  | Otoml.TomlArray _ | Otoml.TomlTableArray _ -> Error (label ^ " must be a table")
;;

let tables value =
  let* declarations = entries "runtime.addon_exact_lanes" value in
  let+ all = Masc_result_list.map (fun (declaration_id, table) ->
    let* outputs = entries declaration_id table in
    Masc_result_list.map (fun (output, settings) ->
      let* lane = Schema.addon_lane ~declaration_id ~output in
      let+ fields = entries output settings in
      { lane; route = Model (Otoml.TomlTable fields) }) outputs) declarations
  in
  List.concat all
;;

let of_source source =
  match Otoml.find_opt source Fun.id ["runtime"; "addon_exact_lanes"] with
  | None -> Ok []
  | Some raw -> tables raw
;;

let walk value =
  let* fields = entries "patchbay_outputs" value in
  let names = [ "installation_id"; "output"; "run_id" ] in
  let* () =
    if List.sort String.compare (List.map fst fields) = List.sort String.compare names then Ok ()
    else Error "patchbay_outputs needs only installation_id, output and run_id"
  in
  let name key =
    match List.assoc_opt key fields with
    | Some (Otoml.TomlString text) when not (String.equal (String.trim text) "") -> Ok text
    | None | Some (Otoml.TomlString _ | Otoml.TomlBoolean _ | Otoml.TomlInteger _
                  | Otoml.TomlFloat _ | Otoml.TomlLocalTime _ | Otoml.TomlLocalDate _
                  | Otoml.TomlLocalDateTime _ | Otoml.TomlOffsetDateTime _
                  | Otoml.TomlArray _ | Otoml.TomlTableArray _
                  | Otoml.TomlInlineTable _ | Otoml.TomlTable _) ->
      Error (key ^ " must be nonempty text")
  in
  let* declaration_id = name "installation_id" in
  let* output = name "output" in
  let* run_id = name "run_id" in
  let+ lane = Schema.addon_lane ~declaration_id ~output in
  { lane; route = Patchbay { run_id } }
;;

let of_fields fields =
  let* jobs =
    match List.assoc_opt "runtime" fields with
    | None -> Ok []
    | Some root ->
      let* nested = entries "runtime" root in
      (match nested with
       | [ "addon_exact_lanes", settings ] -> tables settings
       | _ -> Error "워크플로에서는 runtime.addon_exact_lanes만 편집할 수 있습니다.")
  in
  let* walks =
    match List.assoc_opt "patchbay_outputs" fields with
    | None -> Ok []
    | Some (Otoml.TomlTableArray rows | Otoml.TomlArray rows) -> Masc_result_list.map walk rows
    | Some (Otoml.TomlString _ | Otoml.TomlBoolean _ | Otoml.TomlInteger _
           | Otoml.TomlFloat _ | Otoml.TomlLocalTime _ | Otoml.TomlLocalDate _
           | Otoml.TomlLocalDateTime _ | Otoml.TomlOffsetDateTime _
           | Otoml.TomlInlineTable _ | Otoml.TomlTable _) ->
      Error "patchbay_outputs must be an array of tables"
  in
  let rules = jobs @ walks in
  let rec unique names = function
    | [] -> Ok rules
    | row :: rest ->
      let name = Schema.exact_lane_key (Schema.Addon row.lane) in
      if S.mem name names then Error ("output named twice: " ^ name)
      else unique (S.add name names) rest
  in
  unique S.empty rules
;;

(* Preserve sibling tables and the rest of the runtime document for the
   parser. Only the typed job changes leave this module. *)
let rec put doc path value =
  match path with
  | [] -> Ok value
  | key :: rest ->
    let* fields = entries key doc in
    let old = Option.value ~default:(Otoml.TomlTable []) (List.assoc_opt key fields) in
    let+ updated = put old rest value in
    Otoml.TomlTable ((key, updated) :: List.remove_assoc key fields)
;;

let rec overlay doc = function
  | [] -> Ok doc
  | { route = Patchbay _; _ } :: rest -> overlay doc rest
  | { lane; route = Model value } :: rest ->
    let* doc = put doc (Schema.exact_lane_table_path (Schema.Addon lane)) value in
    overlay doc rest
;;

let render rules =
  let+ doc = overlay (Otoml.TomlTable []) rules in
  let models = if doc = Otoml.TomlTable [] then [] else [Otoml.Printer.to_string doc] in
  let quote = Otoml_strings.quote in
  let walks = List.filter_map (fun { lane; route } ->
    match route with
    | Model _ -> None
    | Patchbay { run_id } ->
      Some (Printf.sprintf "[[patchbay_outputs]]\ninstallation_id = %s\noutput = %s\nrun_id = %s\n"
              (quote lane.declaration_id) (quote lane.output) (quote run_id))) rules
  in
  String.concat "\n" (models @ walks)
;;

let changes ~source rules =
  let* desired = overlay source rules in
  let* config = Runtime_toml.parse_toml desired
    |> Result.map_error Runtime_config_file.runtime_parse_errors_to_string in
  let jobs = Edit.stated_jobs config in
  Masc_result_list.map (fun rule ->
    let owner = Schema.Addon rule.lane in
    match rule.route with
    | Patchbay _ -> Ok (Edit.Forget_job owner)
    | Model _ ->
      List.find_opt (fun (j : Edit.job) -> Schema.equal_exact_lane_owner j.owner owner) jobs
      |> Option.map Edit.stating
      |> Option.to_result ~none:("모델 배정을 읽을 수 없습니다. " ^ Schema.exact_lane_key owner))
    rules
;;
