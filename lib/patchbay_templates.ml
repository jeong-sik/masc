type refusal =
  | Invalid_file_name of { file : string; detail : string }
  | Unreadable of { template_id : Patchbay_first_class.slug }
  | Unparsable of {
      template_id : Patchbay_first_class.slug;
      error : Patchbay_toml.parse_error;
    }

type scan_result = {
  templates : Patchbay_toml.patch_doc list;
  refused : refusal list;
}

let toml_suffix = ".toml"

(* Where [scan] found the template, relative to the embedded [config/] tree. *)
let template_path template_id =
  Printf.sprintf "%s/%s%s" Common.patch_templates_dirname
    (Patchbay_first_class.slug_to_string template_id)
    toml_suffix

(* The rest of the path of a file under [patch-templates/]. It may still hold
   a slash; the patch id check refuses such a name rather than skipping it. *)
let template_file_name rel =
  match String.index_opt rel '/' with
  | Some slash
    when String.equal (String.sub rel 0 slash) Common.patch_templates_dirname ->
      Some (String.sub rel (slash + 1) (String.length rel - slash - 1))
  | Some _ | None -> None

let read_template ~read (rel, name) : (Patchbay_toml.patch_doc, refusal) result
    =
  let refuse_name detail = Error (Invalid_file_name { file = rel; detail }) in
  if not (Filename.check_suffix name toml_suffix) then
    refuse_name "a patch template is a .toml file"
  else
    match
      Patchbay_toml.validate_patch_slug (Filename.chop_suffix name toml_suffix)
    with
    | Error detail -> refuse_name detail
    | Ok template_id -> (
        match read rel with
        | None -> Error (Unreadable { template_id })
        | Some content -> (
            match
              Patchbay_toml.parse_toml
                ~id:(Patchbay_first_class.slug_to_string template_id)
                content
            with
            | Ok doc -> Ok doc
            | Error error -> Error (Unparsable { template_id; error })))

let scan ~files ~read =
  let templates, refused =
    files
    |> List.filter_map (fun rel ->
           Option.map (fun name -> (rel, name)) (template_file_name rel))
    |> List.sort (fun (a, _) (b, _) -> String.compare a b)
    |> List.partition_map (fun file ->
           match read_template ~read file with
           | Ok doc -> Either.Left doc
           | Error refusal -> Either.Right refusal)
  in
  {
    templates =
      List.sort
        (fun (a : Patchbay_toml.patch_doc) (b : Patchbay_toml.patch_doc) ->
          String.compare a.id b.id)
        templates;
    refused;
  }

let shipped () =
  scan ~files:Embedded_config.file_list ~read:Embedded_config.read

let to_refused_patch : refusal -> Patchbay_toml.refused_patch = function
  | Invalid_file_name { file; detail } ->
      {
        Patchbay_toml.id_or_file = file;
        reason = Patchbay_toml.Refused_invalid_filename;
        detail;
      }
  | Unreadable { template_id } ->
      {
        Patchbay_toml.id_or_file = Patchbay_first_class.slug_to_string template_id;
        reason = Patchbay_toml.Refused_io_error;
        detail =
          Printf.sprintf "config/%s is not in this build"
            (template_path template_id);
      }
  | Unparsable { template_id; error } ->
      {
        Patchbay_toml.id_or_file = Patchbay_first_class.slug_to_string template_id;
        reason = Patchbay_toml.refused_reason_of_parse_error error;
        detail = Patchbay_toml.parse_error_to_string error;
      }

module FC = Patchbay_first_class
module FS = Fusion_seat_graph
module S = Patchbay_signal

let fusion_template_id name =
  let id = "fusion-" ^ name in
  match FC.validate_slug id with
  | Ok _ -> id
  | Error _ -> Agent_core_sha256.(digest_string ("fusion-template:" ^ name) |> to_hex)

let fusion_template id validated =
  let ( let* ) = Result.bind in
  let preset = Fusion_policy.Validated_preset.preset validated in
  let* slug = Patchbay_fusion_wiring.profile_address preset.name in
  let graph = FS.default validated in
  let* _ = Result.map_error FS.error_to_string (FS.validate_preset validated graph) in
  let seat_ids = Hashtbl.create (List.length graph) in
  let next_panel = ref 0 and next_judge = ref 0 in
  let numbered prefix next = incr next; Printf.sprintf "%s-%d" prefix !next in
  let rec add_seats = function
    | [] -> Ok []
    | node :: rest ->
        let* seat = S.fusion_seat ~preset:slug node in
        let name = match seat.role with
          | Fusion_input -> "input"
          | Fusion_panel _ -> numbered "panel" next_panel
          | Fusion_first_judge _ -> numbered "judge" next_judge
          | Fusion_final_judge -> "final-judge"
          | Fusion_output -> "output" in
        let* local = FC.validate_slug name in
        if Hashtbl.mem seat_ids node then Error ("duplicate Fusion seat: " ^ FS.node_to_string node)
        else (
          Hashtbl.add seat_ids node local;
          let* tail = add_seats rest in
          Ok ((local, seat) :: tail)) in
  let* seats = add_seats (FS.nodes validated) in
  let cable id from_jack to_jack : S.cable =
    {id; from_jack; to_jack; wake=FC.Wake_now; filter=S.Filter_any; gate=None; exclude_actor=false} in
  let ingress = cable "task-submitted"
      {FC.owner=FC.Mod_tasks; port=FC.Out_task_submitted}
      {FC.target=FC.Mod_fusion slug; port=FC.In_fusion_deliberate} in
  let rec inner seq = function
    | [] -> Ok []
    | (edge : FS.cable) :: rest ->
        (match Hashtbl.find_opt seat_ids edge.source, Hashtbl.find_opt seat_ids edge.target with
         | Some a, Some b ->
             let* tail = inner (seq + 1) rest in
             Ok (cable (Printf.sprintf "wire-%d" seq)
               {FC.owner=FC.Mod_utility a;port=FC.Out_utility_fire}
               {FC.target=FC.Mod_utility b;port=FC.In_utility_trigger} :: tail)
         | _ -> Error "Fusion topology references an undeclared seat") in
  let* edges = inner 1 graph in
  let doc : Patchbay_toml.patch_doc =
    {id; name="Fusion · " ^ preset.name; description="";
     enabled=false;operator_authority=true;archetype=Some Patchbay_toml.Archetype_pipeline;
     cover=None;mounted=[FC.Mod_fusion slug];bays=[];
     utilities=List.map (fun (key, seat) -> key, `Fusion_seat seat) seats;
     cables=ingress :: edges; inserts=[]} in
  Result.map_error Patchbay_toml.parse_error_to_string
    (Patchbay_toml.parse_toml ~id (Patchbay_toml.to_toml_string doc))

let fusion ~reserved policy =
  let refusal id reason detail : Patchbay_toml.refused_patch = {id_or_file=id; reason; detail} in
  match policy with
  | Error detail -> [], [refusal "fusion" Refused_invalid_schema detail]
  | Ok (policy : Fusion_policy.t) when not policy.enabled -> [], []
  | Ok policy ->
      let candidates = List.map (fun p ->
        let name = (Fusion_policy.Validated_preset.preset p).name in fusion_template_id name, name, p) policy.presets in
      let ids = Hashtbl.create (List.length candidates) in
      List.iter (fun id -> Hashtbl.add ids id ()) reserved;
      List.iter (fun (id,_,_) -> Hashtbl.add ids id ()) candidates;
      List.partition_map (fun (id,name,p) ->
        if List.length (Hashtbl.find_all ids id) <> 1 then
          Either.Right (refusal name Refused_duplicate_id ("duplicate template id " ^ id))
        else match fusion_template id p with
          | Ok doc -> Either.Left doc
          | Error error -> Either.Right (refusal name Refused_invalid_schema error)) candidates
