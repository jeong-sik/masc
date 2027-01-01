module Item = Settings_item
module Bundle = Settings_bundle
module Subscription = Lane_addon_subscription
module Names = Set.Make (String)
module Timing = Server_workflow_timing
open Result.Syntax

type delivery =
  | Queue of Schedule_supported_kinds.keeper_wake_urgency option
  | Patchbay

type schedule =
  { id : string
  ; keeper : string
  ; delivery : delivery
  ; recurrence : Schedule_domain.recurrence option
  }

type action =
  { schedule_id : string
  ; installation_id : string
  ; rule : Schedule_domain.recurrence
  }

type t =
  { documents : Bundle.t
  ; schedules : schedule list
  ; actions : action list
  ; outputs : Server_workflow_model_rules.t list
  }

let delivery_name = function Queue _ -> "queue" | Patchbay -> "patchbay"
let urgency_name = function
  | Queue urgency -> Option.map Schedule_supported_kinds.keeper_wake_urgency_to_string urgency
  | Patchbay -> None
;;

let named = [ Item.Groups; Item.Keepers; Item.Patches; Item.Lane_addons ]
let document_items = named @ [ Item.Lane_subscriptions ]
let suffix = Config_dir_resolver.keeper_toml_suffix

let table ~where = function
  | Otoml.TomlTable fields | Otoml.TomlInlineTable fields -> Ok fields
  | Otoml.TomlString _ | Otoml.TomlInteger _ | Otoml.TomlFloat _
  | Otoml.TomlBoolean _ | Otoml.TomlOffsetDateTime _ | Otoml.TomlLocalDateTime _
  | Otoml.TomlLocalDate _ | Otoml.TomlLocalTime _ | Otoml.TomlArray _
  | Otoml.TomlTableArray _ -> Error (where ^ " must be a table")
;;

let array ~where = function
  | Otoml.TomlTableArray rows | Otoml.TomlArray rows -> Ok rows
  | Otoml.TomlString _ | Otoml.TomlInteger _ | Otoml.TomlFloat _
  | Otoml.TomlBoolean _ | Otoml.TomlOffsetDateTime _ | Otoml.TomlLocalDateTime _
  | Otoml.TomlLocalDate _ | Otoml.TomlLocalTime _ | Otoml.TomlTable _
  | Otoml.TomlInlineTable _ -> Error (where ^ " must be an array of tables")
;;

let scalar ~where (key, value) =
  match value with
  | Otoml.TomlString text -> Ok (key, `String text)
  | Otoml.TomlBoolean value -> Ok (key, `Bool value)
  | Otoml.TomlInteger _ | Otoml.TomlFloat _ | Otoml.TomlOffsetDateTime _
  | Otoml.TomlLocalDateTime _ | Otoml.TomlLocalDate _ | Otoml.TomlLocalTime _
  | Otoml.TomlArray _ | Otoml.TomlTable _ | Otoml.TomlInlineTable _
  | Otoml.TomlTableArray _ -> Error (where ^ "." ^ key ^ " must be text or a boolean")
;;

let rows fields name decode =
  match List.assoc_opt name fields with
  | None -> Ok []
  | Some value ->
    let* values = array ~where:name value in
    List.mapi (fun index v -> index + 1, v) values
    |> Masc_result_list.map (fun (index, value) ->
      let where = Printf.sprintf "%s[%d]" name index in
      let* entries = table ~where value in
      decode ~where entries |> Result.map_error (fun reason -> where ^ ": " ^ reason))
;;

let object_row ~where entries =
  let+ pairs = Masc_result_list.map (scalar ~where) entries in
  `Assoc pairs
;;

let timed_row ~where ~required ~optional entries =
  let* recurrence =
    match List.assoc_opt "recurrence" entries with
    | None -> Ok None
    | Some rule -> Timing.read rule |> Result.map Option.some
  in
  let* row = object_row ~where (List.remove_assoc "recurrence" entries) in
  let+ fields = Json_decode_fields.object_fields ~context:where ~required ~optional row in
  let field key =
    match List.assoc_opt key fields with
    | Some (`String s) when not (String.equal (String.trim s) "") -> Ok s
    | Some _ | None -> Error (key ^ " must be non-empty text")
  in
  field, fields, recurrence
;;

let action ~where entries =
  let* field, _, repeat =
    timed_row ~where ~required:[ "id"; "installation_id" ] ~optional:[] entries
  in
  let* schedule_id = field "id" in
  let* installation_id = field "installation_id" in
  let+ rule = Option.to_result ~none:"an Add-on schedule needs its recurrence" repeat in
  { schedule_id; installation_id; rule }
;;

let schedule ~where entries =
  let* field, fields, recurrence =
    timed_row ~where ~required:[ "id"; "keeper"; "delivery" ] ~optional:[ "urgency" ] entries
  in
  let* id = field "id" in
  let* keeper = field "keeper" in
  let* raw = field "delivery" in
  let* delivery =
    match raw, List.assoc_opt "urgency" fields with
    | "patchbay", None -> Ok Patchbay
    | "patchbay", Some _ -> Error "패치베이에서는 선이 전달 시점을 정합니다. urgency를 지우세요."
    | "queue", None -> Ok (Queue None)
    | "queue", Some (`String value) ->
      let+ urgency = Schedule_supported_kinds.keeper_wake_urgency_of_string value in
      Queue (Some urgency)
    | "queue", Some _ -> Error "urgency must be text"
    | _ -> Error "delivery must be patchbay or queue"
  in
  Ok { id; keeper; delivery; recurrence }
;;

let subscription ~where entries =
  let* row = object_row ~where entries in
  let+ sub = Subscription.decode row in
  Subscription.key sub, Server_settings_capture.subscription_text sub
;;

let unique_schedules schedules actions =
  let rec check seen = function
    | [] -> Ok ()
    | id :: rest ->
      if Names.mem id seen then Error ("repeated schedule: " ^ id)
      else check (Names.add id seen) rest
  in
  check Names.empty
    (List.map (fun s -> s.id) schedules @ List.map (fun a -> a.schedule_id) actions)
;;

let named_section fields item =
  let where = Item.to_string item in
  match List.assoc_opt where fields with
  | None -> Ok (item, [])
  | Some value ->
    let* entries = table ~where value in
    let+ documents =
      Masc_result_list.map (fun (id, value) ->
        let* () =
          if String.equal id "" || String.contains id '/' then Error (where ^ ": expected a document id")
          else Ok ()
        in
        let* (_, text) = scalar ~where (id, value) in
        match text with
        | `String content -> Ok (id ^ suffix, content)
        | `Bool _ -> Error (where ^ "." ^ id ^ " must be TOML text")) entries
    in
    item, documents
;;

let make sections schedules actions outputs =
  let* () = unique_schedules schedules actions in
  if sections = [] && schedules = [] && actions = [] && outputs = [] then Error "the workflow contains no settings"
  else
    let origin = { Bundle.masc_version = (Build_identity.current ()).Build_identity.release_version
                 ; base_path = ""; config_root = "" } in
    let+ documents = Bundle.make ~origin ~left_out:[] sections |> Result.map_error Bundle.error_to_string in
    { documents; schedules; actions; outputs }
;;

let parse source =
  let* normalized = Otoml_strings.normalize_editor_source source in
  let* doc = Otoml.Parser.from_string_result normalized in
  let* () =
    match Toml_table_redefinition.violations source with
    | Ok [] -> Ok ()
    | Ok (first :: _) -> Error (Toml_table_redefinition.to_string first)
    | Error err -> Error (Toml_table_redefinition.unreadable_to_string err)
  in
  let* fields = table ~where:"workflow" doc in
  let allowed = [ "version"; "subscriptions"; "schedules"; "addon_schedules"; "runtime"; "patchbay_outputs" ] @ List.map Item.to_string named in
  let* () =
    match List.find_opt (fun (k, _) -> not (List.mem k allowed)) fields with
    | Some (key, _) -> Error ("unknown workflow field: " ^ key)
    | None -> if List.assoc_opt "version" fields = Some (Otoml.TomlInteger 1)
      then Ok () else Error "expected version = 1"
  in
  let* schedules = rows fields "schedules" schedule in
  let* actions = rows fields "addon_schedules" action in
  let* subscriptions = rows fields "subscriptions" subscription in
  let* sections = Masc_result_list.map (named_section fields) named in
  let sections = List.filter (fun (_, docs) -> docs <> []) ((Item.Lane_subscriptions, subscriptions) :: sections) in
  let* outputs = Server_workflow_model_rules.of_fields fields in
  make sections schedules actions outputs
;;

let read_patch (doc : Bundle.document) =
  let name = Bundle.Document_name.to_string doc.name in
  let* id = Filename.chop_suffix_opt ~suffix name |> Option.to_result ~none:"expected a patch name" in
  Patchbay_toml.parse_stored ~id doc.content |> Result.map_error Patchbay_toml.parse_error_to_string
;;

let quote = Otoml_strings.quote

(* A quoted value instead of a literal block when TOML would reinterpret a
   delimiter or a line ending. The first newline of a literal block is lost. *)
let source_value s =
  let rec has_delimiter i =
    i + 2 < String.length s
    && ((s.[i] = '\'' && s.[i + 1] = '\'' && s.[i + 2] = '\'') || has_delimiter (i + 1))
  in
  if String.ends_with ~suffix:"'" s || String.contains s '\r' || has_delimiter 0
     || String.exists (fun c -> (Char.code c < 32 && c <> '\t' && c <> '\n') || Char.code c = 127) s
  then quote s
  else "'''\n" ^ s ^ "'''"
;;

let render { documents; schedules; actions; outputs } =
  let out = Buffer.create 512 in
  let emit fmt = Printf.bprintf out fmt in
  emit "version = 1\n";
  let* output_text = Server_workflow_model_rules.render outputs in
  if outputs <> [] then emit "\n%s\n" output_text;
  let render_document item (doc : Bundle.document) =
    let name = Bundle.Document_name.to_string doc.name in
    if item = Item.Lane_subscriptions then (
      let* json =
        match Yojson.Safe.from_string doc.content with
        | json -> Ok json
        | exception Yojson.Json_error _ -> Error "unreadable subscription"
      in
      let* sub = Subscription.decode json in
      emit "\n[[subscriptions]]\nkeeper_name = %s\nrun_id = %s\ninstallation_id = %s\noutput_id = %s\nwake = %b\n"
        (quote sub.keeper_name) (quote sub.run_id) (quote sub.installation_id)
        (quote sub.output_id) sub.wake;
      Ok ())
    else
      match Filename.chop_suffix_opt ~suffix name with
      | None -> Error ("expected a TOML document: " ^ name)
      | Some id ->
        emit "%s = %s\n" (quote id) (source_value doc.content);
        Ok ()
  in
  let* () =
    Masc_result_list.iter (fun (section : Bundle.section) ->
      let item = section.item in
      if not (List.mem item document_items) then Error ("unsupported item: " ^ Item.to_string item)
      else (
        if List.mem item named && section.documents <> [] then emit "\n[%s]\n" (Item.to_string item);
        Masc_result_list.iter (render_document item) section.documents))
      documents.sections
  in
  List.iter (fun s ->
    emit "\n[[schedules]]\nid = %s\nkeeper = %s\ndelivery = %s\n"
      (quote s.id) (quote s.keeper) (quote (delivery_name s.delivery));
    Option.iter (fun value -> emit "urgency = %s\n" (quote value)) (urgency_name s.delivery);
    Option.iter (fun r -> Buffer.add_string out (Timing.render r)) s.recurrence)
    schedules;
  List.iter (fun action ->
    emit "\n[[addon_schedules]]\nid = %s\ninstallation_id = %s\n%s"
      (quote action.schedule_id) (quote action.installation_id) (Timing.render action.rule))
    actions;
  Ok (Buffer.contents out)
;;
