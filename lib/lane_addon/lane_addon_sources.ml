open Result.Syntax
type browser_selection = Live of Browser_lane.client_id
type lane_output = {
  installation_id : string;
  instance_id : string;
  run_id : string;
  configuration_revision : string;
  package_revision : string;
  outputs : Lane_addon_types.output_ports;
  observation_seq : int;
  output : Lane_addon_types.output;
  status : Lane_addon_types.coverage;
}
type machine_output = {
  worker_instance : string; worker_seq : int; worker_max_bytes : int;
  worker_output : Lane_addon_types.output;
}
type source =
  | Fusion_run of { id : string; run_id : string }
  | Snapshot_file of { id : string; path : string }
  | Msx_capture of { id : string }
  | Dos_capture of { id : string }
  | Lane_output of { id : string; installation_id : string; output_id : string option }
  | Browser_document of { id : string; installation_id : string; selection : browser_selection;
      tab_id : int; target_id : string; environment : string; request_id : string }
type kind = Snapshot_file_kind | Msx_capture_kind | Dos_capture_kind
  | Lane_output_kind | Browser_document_kind | Fusion_run_kind
[@@deriving enumerate]

let kind_to_string = function
  | Fusion_run_kind -> "fusion_run"
  | Snapshot_file_kind -> "snapshot_file"
  | Msx_capture_kind -> "msx_capture"
  | Dos_capture_kind -> "dos_capture"
  | Lane_output_kind -> "lane_output"
  | Browser_document_kind -> "browser_document"

let kind_of_string s = List.find_opt (fun v -> String.equal (kind_to_string v) s) all_of_kind

(* Which Browser Lane backend can be read as a [browser_document] source, and
   how. [offers] and [parse] both read this one match. *)
type document_observer =
  | Operator_client_observer

let document_observer = function
  | Browser_lane.Lane_name.Live -> Operator_client_observer

let kind_of_machine = function
  | Machine_lane.Msx -> Msx_capture_kind
  | Machine_lane.Dos -> Dos_capture_kind

let offers : Lane_id.builtin -> kind list = function
  | Lane_id.Exact
      ( Standalone_lane.Librarian | Standalone_lane.Hitl_auto_judge
      | Standalone_lane.Board_attention
      | Standalone_lane.Verifier
      | Standalone_lane.Candle_appraiser
      | Standalone_lane.Librarian_memory
      | Standalone_lane.Workspace_memory_curator ) -> []
  | Lane_id.Browser lane ->
    (match document_observer lane with
     | Operator_client_observer -> [ Browser_document_kind ])
  | Lane_id.Machine machine -> [ kind_of_machine machine ]

let observable_browser_lanes =
  List.filter
    (fun lane -> List.mem Browser_document_kind (offers (Lane_id.Browser lane)))
    Browser_lane.Lane_name.all

let text fields key = match List.assoc_opt key fields with
  | Some (`String value) when String.trim value <> "" -> Ok value
  | _ -> Error (key ^ " requires a non-blank string")
let parse_source = function
  | `Assoc fields ->
      let* id = text fields "source_id" in
      let kind = match List.assoc_opt "kind" fields with
        | Some (`String name) -> kind_of_string name
        | Some _ | None -> None in
      (match kind with
       | Some Fusion_run_kind ->
           let names = List.map fst fields in
           let* () = if List.length names <> List.length (List.sort_uniq String.compare names)
             || List.exists (fun name -> not (List.mem name ["source_id"; "kind"; "run_id"])) names
             then Error "fusion_run contains duplicate or unknown fields" else Ok () in
           let* run_id = text fields "run_id" in
           Ok (Fusion_run {id;run_id})
       | Some Snapshot_file_kind -> let* path = text fields "path" in
           if Filename.is_relative path then Error "snapshot_file path must be absolute"
           else Ok (Snapshot_file {id;path})
       | Some Msx_capture_kind -> Ok (Msx_capture {id})
       | Some Dos_capture_kind -> Ok (Dos_capture {id})
       | Some Lane_output_kind ->
           let names = List.map fst fields in
           let* () = if List.length names <> List.length (List.sort_uniq String.compare names)
             || List.exists (fun name -> not (List.mem name
                 ["source_id"; "kind"; "installation_id"; "selection"; "output_id"])) names
             then Error "lane_output contains duplicate or unknown fields" else Ok () in
           let* installation_id = text fields "installation_id" in
           let* output_id = match List.assoc_opt "output_id" fields with
             | None -> Ok None
             | Some _ -> text fields "output_id" |> Result.map Option.some in
           (match List.assoc_opt "selection" fields with
            | Some (`String "latest_completed") -> Ok (Lane_output {id;installation_id;output_id})
            | _ -> Error "lane_output selection must be latest_completed")
       | Some Browser_document_kind ->
           let* installation_id = match List.assoc_opt "installation_id" fields with
             | None -> Error "browser_document requires installation_id, the declaration id of the browser Add-on installation it reads"
             | Some _ -> text fields "installation_id" in
           let* client_id = match List.assoc_opt "client_id" fields with
             | None | Some `Null -> Ok None
             | Some (`String value) ->
                 (match Browser_lane.client_id_of_string value with
                  | Ok id -> Ok (Some id) | Error error -> Error error)
             | _ -> Error "client_id requires a UUID" in
           let lane = match List.assoc_opt "lane" fields with
             | Some (`String raw) -> Browser_lane.Lane_name.of_wire raw
             | Some _ | None -> None in
           let* selection = match lane with
             | None ->
               Error ("browser source requires "
                      ^ String.concat " or " (List.map Browser_lane.Lane_name.to_wire observable_browser_lanes)
                      ^ " lane")
             | Some lane ->
               (match document_observer lane, client_id with
                | Operator_client_observer, Some client -> Ok (Live client)
                | Operator_client_observer, None -> Error "live browser observation requires an explicit client_id") in
           let* tab_id = match List.assoc_opt "tab_id" fields with
             | Some (`Int value) when value >= 0 -> Ok value
             | _ -> Error "tab_id requires a nonnegative integer" in
           let* target_id = text fields "target_id" in
           let* environment = text fields "environment" in
           let* request_id = text fields "request_id" in
           Ok (Browser_document {id;installation_id;selection;tab_id;target_id;environment;request_id})
       | None -> Error "unknown observation source kind")
  | _ -> Error "source requires an object"
let parse = function
  | `Assoc fields ->
      (match List.assoc_opt "sources" fields with
       | Some (`List values) ->
           let rec loop acc = function [] -> Ok (List.rev acc)
             | value :: rest -> let* source = parse_source value in loop (source :: acc) rest in
           loop [] values
       | _ -> Error "binding.sources requires an array of observation sources")
  | _ -> Error "binding requires an object"
let source_id = function Fusion_run {id;_} | Snapshot_file {id;_} | Msx_capture {id} | Dos_capture {id}
  | Lane_output {id;_} | Browser_document {id;_} -> id
let machine_of_kind = function
  | Msx_capture_kind -> Some Machine_lane.Msx
  | Dos_capture_kind -> Some Machine_lane.Dos
  | Snapshot_file_kind | Lane_output_kind | Browser_document_kind | Fusion_run_kind -> None

type activity = Tool_completed | Machine_changed of Machine_lane.t | Browser_changed
  | Fusion_changed of string
type refresh_interest = source list
let refresh_interest = parse
let interested sources activity = List.exists (function
  | Fusion_run {run_id;_} ->
      (match activity with
       | Fusion_changed changed -> String.equal run_id changed
       | Tool_completed | Machine_changed _ | Browser_changed -> false)
  | Snapshot_file _ ->
      (match activity with
       | Fusion_changed _ -> false
       | Tool_completed | Machine_changed _ | Browser_changed -> true)
  | Msx_capture _ -> activity=Machine_changed Machine_lane.Msx
  | Dos_capture _ -> activity=Machine_changed Machine_lane.Dos
  | Browser_document _ -> activity=Browser_changed
  | Lane_output _ -> false) sources
let reads_browser_installation sources installation_id = List.exists (function
  | Browser_document {installation_id=bound;_} -> String.equal bound installation_id
  | Fusion_run _ | Snapshot_file _ | Msx_capture _ | Dos_capture _ | Lane_output _ -> false) sources
(* Which typed activity a finished misc tool stands for, named beside the
   activity it produces. Every operation is listed: a tool added to
   {!Tool_schemas_misc.misc_operation} has to say whether it moves an MSX or a
   browser source, instead of joining the generic arm without a word. Reads
   (screen, peek, ram_diff, tabs, read) do not move a source. *)
let activity_of_misc_operation : Tool_schemas_misc.misc_operation -> activity = function
  | Misc_msx tool ->
    (match tool with
     | Msx_tool.(Load | Eject | Restore | Change_disk | Press | Step | Step_until_change) ->
       Machine_changed Machine_lane.Msx
     | Msx_tool.(Export_disk | Save | Screen | Meta | Checkpoint_info | Peek | Ram_diff) ->
       Tool_completed)
  | Misc_dos_load | Misc_dos_eject | Misc_dos_step | Misc_dos_press
  | Misc_dos_click | Misc_dos_type
  (* Handing the controller on changes no pixel, but the capture carries the
     holder, so a watcher would keep showing the old one. *)
  | Misc_dos_pass
  (* A restore replaces the machine a watcher shows. *)
  | Misc_dos_restore -> Machine_changed Machine_lane.Dos
  | Misc_browser_session | Misc_browser_goto | Misc_browser_act
  | Misc_browser_interact -> Browser_changed
  | Misc_browser_tabs | Misc_browser_read
  | Misc_dos_meta | Misc_dos_inventory | Misc_dos_screen | Misc_dos_peek | Misc_dos_save
  | Misc_lane_declaration_read | Misc_lane_declaration_save | Misc_lane_attach
  | Misc_lane_inspect | Misc_lane_observe | Misc_lane_slice | Misc_lane_detach
  | Misc_lane_evidence | Misc_lane_act | Misc_lane_action_status | Misc_lane_updates
  | Misc_ask | Misc_ask_status | Misc_ask_withdraw
  | Misc_config | Misc_dashboard | Misc_gc | Misc_sandbox_volume_gc
  | Misc_gate_connector_bind | Misc_gate_connector_unbind
  | Misc_keeper_waiting_inventory
  | Misc_candle_balance | Misc_candle_catalog | Misc_candle_purchase | Misc_candle_equip
  | Misc_candle_gift
  | Misc_play_room
  | Misc_pull_requests
  | Misc_tool_help | Misc_web_fetch | Misc_web_search -> Tool_completed
let refresh_fingerprint interest captured =
  let stable = function
    | Snapshot_file _ | Lane_output _ -> true
    | Fusion_run _ | Msx_capture _ | Dos_capture _ | Browser_document _ -> false in
  if interest=[] || not (List.for_all stable interest) then Ok None
  else
    let observation = function
      | `Assoc fields -> Ok (`Assoc (List.remove_assoc "observed_at" fields))
      | _ -> Error "Lane-port observation must be an object" in
    let normalize source captured = match source with
      | Snapshot_file _ -> Ok captured
      | Lane_output _ ->
          (match captured with
           | `Assoc fields ->
               (match List.assoc_opt "observations" fields with
                | Some (`List observations) ->
                    let* observations = List.fold_left (fun acc value ->
                      let* acc = acc in let* value = observation value in
                      Ok (value :: acc)) (Ok []) observations in
                    Ok (`Assoc (List.map (fun (key,value) ->
                      if key="observations" then key,`List (List.rev observations)
                      else key,value) fields))
                | Some _ | None -> Error "Lane-port source requires observations")
           | _ -> Error "Lane-port source must be an object")
      | Fusion_run _ | Msx_capture _ | Dos_capture _ | Browser_document _ ->
          Error "live captures have no stable refresh fingerprint" in
    match captured with
    | `List values when List.length values=List.length interest ->
        let* values = List.fold_left2 (fun acc source value ->
          let* acc = acc in let* value = normalize source value in
          Ok (value :: acc)) (Ok []) interest values in
        Ok (Some (Lane_addon_store.digest (Yojson.Safe.to_string (`List (List.rev values)))))
    | _ -> Error "captured sources do not match the installed binding"
let dependencies binding =
  let* sources = parse binding in
  Ok (List.filter_map (function Lane_output {installation_id;_} -> Some installation_id
    | Fusion_run _ | Snapshot_file _ | Msx_capture _ | Dos_capture _ | Browser_document _ -> None) sources |> List.sort_uniq String.compare)
let validate binding =
  let* sources = parse binding in
  let ids = List.map source_id sources in
  if List.length ids <> List.length (List.sort_uniq String.compare ids)
  then Error "source_id must be unique within a binding" else Ok ()
let evidence_json (e : Lane_addon_types.evidence) =
  `Assoc ["uri", `String e.uri; "sha256", (match e.sha256 with Some s -> `String s | None -> `Null)]
let envelope ~id ~incarnation ~cursor ~complete ~detail observations =
  `Assoc ["source_id", `String id; "incarnation", `String incarnation;
    "cursor", cursor; "complete", `Bool complete; "detail", detail;
    "observations", `List observations]
let unavailable source message = envelope ~id:(source_id source) ~incarnation:"unobserved"
  ~cursor:`Null ~complete:false ~detail:(`String message) []

type access = Operator_configuration | Keeper of string | Unauthenticated

let host_account_for access client =
  match access with
  | Operator_configuration ->
    Runtime_account_access.authorize_host_for Runtime_account_access.Operator_call client
  | Keeper keeper_name ->
    Runtime_account_access.authorize_host_for
      (Runtime_account_access.keeper_tool_request ~keeper_name)
      client
  | Unauthenticated -> Error (Runtime_account_access.Host_account client)

let access_to_json = function
  | Operator_configuration -> `Assoc ["kind",`String "operator_configuration"]
  | Keeper keeper -> `Assoc ["kind",`String "keeper";"keeper",`String keeper]
  | Unauthenticated -> `Assoc ["kind",`String "unauthenticated"]
let access_of_json = function
  | `Assoc fields ->
      (match List.sort (fun (a,_) (b,_) -> String.compare a b) fields with
       | ["kind",`String "operator_configuration"] -> Ok Operator_configuration
       | ["kind",`String "unauthenticated"] -> Ok Unauthenticated
       | ["keeper",`String keeper;"kind",`String "keeper"] when String.trim keeper <> "" -> Ok (Keeper keeper)
       | _ -> Error "invalid retained source authority")
  | _ -> Error "invalid retained source authority"

let authorized_fusion_run ~access ~run_id =
  match Fusion_run_registry.get_for_observer (Fusion_run_registry.global ()) ~run_id with
  | Error _ | Ok None -> Error "Fusion run is unavailable to this caller"
  | Ok (Some run) ->
      let* () = match access with
        | Operator_configuration -> Ok ()
        | Keeper keeper when String.equal keeper run.Fusion_run_registry.keeper -> Ok ()
        | Keeper _ | Unauthenticated -> Error "Fusion run is unavailable to this caller" in
      Ok run
let fusion_owner ~access ~run_id =
  Result.map (fun run -> run.Fusion_run_registry.keeper) (authorized_fusion_run ~access ~run_id)
let fusion_run_keeper ~run_id =
  match Fusion_run_registry.get_for_observer (Fusion_run_registry.global ()) ~run_id with
  | Error _ | Ok None -> Error "Fusion run is unavailable to this caller"
  | Ok (Some run) -> Ok run.Fusion_run_registry.keeper
let snapshot_outside_workspace = "snapshot_file path must name a file inside the workspace"

let resolve_snapshot_in_workspace ~workspace path =
  let absolute =
    if Filename.is_relative path then Filename.concat workspace path else path
  in
  match Unix.realpath workspace, Unix.realpath absolute with
  | root, resolved when Exec_policy_paths.is_within_dir ~dir:root resolved -> Some resolved
  | _ -> None
  | exception Unix.Unix_error _ -> None

let workspace_root_of_store store =
  let root = Lane_addon_store.root store in
  let masc_dir = Filename.dirname root in
  if String.equal (Filename.basename root) Lane_addon_store.name_in_masc_dir
     && String.equal (Filename.basename masc_dir) ".masc"
  then Some (Filename.dirname masc_dir)
  else None

let authorize_snapshot_path ?workspace ~access path =
  match access with
  | Operator_configuration -> Ok path
  | Keeper _ | Unauthenticated -> (
      match workspace with
      | None -> Error "snapshot_file source requires operator configuration"
      | Some root -> (
          match resolve_snapshot_in_workspace ~workspace:root path with
          | Some resolved -> Ok resolved
          | None -> Error snapshot_outside_workspace))

let authorize ?workspace ~access binding =
  let* sources = parse binding in
  List.fold_left (fun checked -> function
    | Fusion_run {run_id;_} ->
        let* () = checked in
        (match access with Operator_configuration -> Ok ()
         | Keeper _ | Unauthenticated -> Result.map (fun _ -> ()) (authorized_fusion_run ~access ~run_id))
    | Snapshot_file {path;_} ->
        let* () = checked in
        Result.map (fun _ -> ()) (authorize_snapshot_path ?workspace ~access path)
    | Msx_capture _ | Dos_capture _ | Lane_output _ | Browser_document _ -> checked)
    (Ok ()) sources
let fusion_run ~access ~store ~max_bytes ~id ~run_id =
      let* run = authorized_fusion_run ~access ~run_id in
      let* post = match Board_dispatch.find_post_by_run_id_unchecked ~run_id with
        | Some post ->
            (match post.Board.origin with
             | Some {source=Some source;fusion_run_id=Some origin_id;fusion_producer=Some producer;_}
               when String.equal source "fusion" && String.equal origin_id run_id
                 && String.equal (Board.Agent_id.to_string producer) run.keeper
                 && String.equal (Board.Agent_id.to_string post.author) run.keeper -> Ok (Some post)
             | Some _ | None -> Error "Fusion evidence is unavailable to this caller")
        | None -> Ok None in
      let status = match post,run.Fusion_run_registry.status with
        | Some _, _ -> "recorded"
        | None,Fusion_run_registry.Running -> "pending"
        | None,Fusion_run_registry.Completed _ -> "absent" in
      let observed_at = Time_compat.now () in
      let detail = `Assoc [
        "generated_at",`String (Masc_domain.now_iso ());
        "run",Fusion_run_registry.run_to_yojson run;
        "evidence",`Assoc ["status",`String status;
          "post",(match post with Some post -> Board.post_to_yojson post | None -> `Null)]] in
      let bytes = Yojson.Safe.to_string detail in
      let* () = if String.length bytes > max_bytes then
        Error "Fusion detail exceeds the available source ingress envelope"
        else Ok () in
      (* Include the evidence address and source metadata before retaining bytes.
         A discarded capture owns no blob; existing content-addressed evidence
         can already belong to another observation and must not be removed. *)
      let captured, size = Systhread_host.run ~label:"addon-source-capture-encode" (fun () ->
        let reference = Lane_addon_store.blob_reference bytes in
        let observation = `Assoc [
          "id",`String reference.Lane_addon_types.uri;"kind",`String "fusion_run";
          "observed_at",`Float observed_at;"actor",`Null;
          "evidence",`List [evidence_json reference];"detail",detail] in
        let captured = envelope ~id ~incarnation:run_id ~cursor:(`String reference.uri)
          ~complete:true ~detail:(`String "One current Fusion detail; not an exhaustive run history")
          [observation] in
        captured, String.length (Yojson.Safe.to_string captured)) in
      let* () = if size > max_bytes then
        Error "Fusion observation exceeds the available source ingress envelope"
        else Ok () in
      let* _ = Systhread_host.run ~label:"addon-source-blob-write" (fun () -> Lane_addon_store.write_blob store bytes) in
      Ok captured
let read_bounded ~max_bytes path =
  try
    let fd = Unix.openfile path [Unix.O_RDONLY; Unix.O_NONBLOCK; Unix.O_CLOEXEC] 0 in
    let channel = Unix.in_channel_of_descr fd in
    Fun.protect ~finally:(fun () -> close_in_noerr channel) (fun () ->
      let stat = Unix.fstat fd in
      if stat.Unix.st_kind <> Unix.S_REG then Error "source must be a regular file"
      else if stat.Unix.st_size > max_bytes then Error "source snapshot exceeds package ingress envelope"
      else
        let bytes = really_input_string channel stat.Unix.st_size in
        match input_char channel with
        | _ -> Error "source grew while reading; retry from a completed snapshot"
        | exception End_of_file ->
            let after = Unix.fstat fd in
            if after.Unix.st_size <> stat.Unix.st_size
               || after.Unix.st_mtime <> stat.Unix.st_mtime
               || after.Unix.st_ctime <> stat.Unix.st_ctime
            then Error "source changed while reading; retry from a completed snapshot"
            else Ok bytes)
  with Sys_error message -> Error message
     | End_of_file -> Error "source changed while reading"
     | Unix.Unix_error (error,call,path) -> Error (call ^ " " ^ path ^ ": " ^ Unix.error_message error)
let unique_snapshot_keys json =
  let rec walk = function
    | [] -> Ok ()
    | `Assoc fields :: rest ->
        let names = List.map fst fields in
        if List.length names <> List.length (List.sort_uniq String.compare names)
        then Error "snapshot contains duplicate object keys"
        else walk (List.rev_append (List.map snd fields) rest)
    | `List values :: rest -> walk (List.rev_append values rest)
    | _ :: rest -> walk rest in
  walk [json]
let snapshot_file ~access ~store ~max_bytes ~id path =
  let workspace = workspace_root_of_store store in
  let* bytes = Systhread_host.run ~label:"addon-source-file-read" (fun () ->
    let* resolved = authorize_snapshot_path ?workspace ~access path in
    read_bounded ~max_bytes resolved) in
  try
    let json = Yojson.Safe.from_string bytes in
    let* () = unique_snapshot_keys json in
    let* fields = match json with `Assoc fields -> Ok fields | _ -> Error "snapshot must be an envelope" in
    let* observed_id = text fields "source_id" in
    let* _incarnation = text fields "incarnation" in
    if id <> observed_id then Error "snapshot source identity does not match binding"
    else match List.assoc_opt "cursor" fields, List.assoc_opt "complete" fields,
               List.assoc_opt "detail" fields, List.assoc_opt "observations" fields with
      | Some (`Null | `String _), Some (`Bool _), Some (`Null | `String _), Some (`List observations) ->
          let* reference = Systhread_host.run ~label:"addon-source-blob-write" (fun () -> Lane_addon_store.write_blob store bytes) in
          let own_evidence = evidence_json reference in
          let rec retain acc = function
            | [] -> Ok (List.rev acc)
            | `Assoc observation :: rest ->
                let* existing = match List.assoc_opt "evidence" observation with
                  | None -> Ok []
                  | Some (`List refs) -> Ok refs
                  | Some _ -> Error "observation evidence must be an array" in
                let captured = `Assoc (("evidence", `List (own_evidence :: existing))
                  :: List.remove_assoc "evidence" observation) in
                retain (captured :: acc) rest
            | _ -> Error "observations must contain objects" in
          let* observations = retain [] observations in
          (* Preserve the original bytes, including formatting and original
             declared references. The extra evidence points to our own copy;
             nothing follows a URI supplied by the file or the package. *)
          Ok (`Assoc (("snapshot_evidence", own_evidence)
            :: ("observations", `List observations)
            :: List.remove_assoc "snapshot_evidence" (List.remove_assoc "observations" fields)))
      | _ -> Error "source must include cursor, complete, detail and observations"
  with Yojson.Json_error message -> Error message
type machine_screen = { width : int; height : int; png : Lane_addon_types.evidence }
let machine_screen_of_json json =
  Result.map (fun { Machine_observation_packet.Screen_reference.width; height; uri; sha256 } ->
    { width; height; png = { Lane_addon_types.uri; sha256 = Some sha256 } })
    (Machine_observation_packet.Screen_reference.of_json json)
let read_machine_screen ~store ~max_bytes screen =
  let* png = Lane_addon_store.read_png_blob ~max_bytes store screen.png in
  if Rgb_png.dimensions png = Some (screen.width, screen.height) && Rgb_png.has_complete_chunks png
  then Ok png
  else Error "machine screen blob is not the PNG its observation names"
let read_machine_sound ~store ~max_bytes (range : Machine_observation_packet.Sound.range)
    (wav : Machine_observation_packet.Sound_reference.wav) =
  let* bytes = Lane_addon_store.read_wav_blob ~max_bytes store
    { Lane_addon_types.uri = wav.uri; sha256 = Some wav.sha256 } in
  match Machine_observation_packet.Wav.read bytes with
  | Ok { rate; samples } when rate = range.rate && samples = range.samples -> Ok bytes
  | Ok _ | Error _ -> Error "machine sound blob is not the WAV its observation names"
let machine_capture ~store ~resolve_machine_output ~machine ~id =
  let* captured = resolve_machine_output machine in
  let* row = match List.filter (fun (row : Lane_addon_types.row) ->
      List.mem_assoc "machine_live" row.fields) captured.worker_output.rows with
    | [row] -> Ok row | _ -> Error "machine worker must provide one screen observation" in
  let declared_reference value =
    let* reference = Lane_addon_types.evidence_of_json value in
    if List.mem reference row.evidence then Ok reference else Error "machine reference is not declared row evidence" in
  let* live_ref = declared_reference (List.assoc "machine_live" row.fields) in
  (* The machine_live blob's digest check and parse, and the PNG read below,
     run on the system-thread host, not on the calling domain (#46410). *)
  let* live = Systhread_host.run ~label:"machine-capture-screen-read" (fun () ->
    let* bytes = Lane_addon_store.read_blob ~max_bytes:captured.worker_max_bytes store live_ref in
    try match Yojson.Safe.from_string bytes with
      | `Assoc fields -> Ok fields | _ -> Error "machine screen artifact must be an object"
    with Yojson.Json_error detail -> Error detail) in
  let* () = if List.assoc_opt "source_kind" live = Some (`String (kind_to_string (kind_of_machine machine)))
      && List.assoc_opt "state" live = Some (`String "changed") then Ok ()
    else Error "machine worker has no complete loaded screen" in
  let* incarnation = text live "incarnation" in
  let* () = if incarnation = row.subject_id then Ok () else Error "machine screen and input capture identities differ" in
  let* screen = match List.assoc_opt "screen" live with
    | Some json -> machine_screen_of_json json
    | None -> Error "machine screen artifact has no PNG frame" in
  let* () = if List.mem screen.png row.evidence then Ok ()
    else Error "machine screen PNG is not declared row evidence" in
  (* Every observation names its sound. The capture carries no sound, but a
     clip's WAV must be the row's declared evidence, as the PNG is. *)
  let* sound = match List.assoc_opt "sound" live with
    | Some json -> Machine_observation_packet.Sound_reference.of_json json
    | None -> Error "machine screen artifact has no sound" in
  let* () = match sound with
    | Machine_observation_packet.Sound_reference.Off | Silent _ -> Ok ()
    | Clip (_, wav) ->
        if List.mem { Lane_addon_types.uri = wav.uri; sha256 = Some wav.sha256 } row.evidence then Ok ()
        else Error "machine sound WAV is not declared row evidence" in
  let* ledger = match List.assoc_opt "input_ledger" row.fields with
    | Some (`Assoc fields) when List.assoc_opt "format" fields = Some (`String "machine-input-jsonl-sequence") -> Ok fields
    | _ -> Error "machine worker input history has not been retained" in
  let* count = match List.assoc_opt "entry_count" ledger with
    | Some (`Int n) when n >= 0 -> Ok n | _ -> Error "invalid machine input count" in
  let* input_ledger = match List.assoc_opt "evidence" ledger with
    | Some value -> declared_reference value | None -> Error "machine input evidence missing" in
  (* The capture names the PNG the worker retained, after reading it back:
     a reference to a missing or foreign blob is refused here (#49804). *)
  let* _png = Systhread_host.run ~label:"machine-capture-screen-png-read" (fun () ->
    read_machine_screen ~store ~max_bytes:captured.worker_max_bytes screen) in
  let* current = resolve_machine_output machine in
  let* () = if current.worker_instance=captured.worker_instance && current.worker_seq=captured.worker_seq
    then Ok () else Error "machine observation changed during acquisition" in
  let machine_id, format, clock_field = match machine with
    | Machine_lane.Msx -> "workspace-msx", "msx-input-jsonl-sequence", "frame"
    | Machine_lane.Dos -> "workspace-dos", "dos-input-jsonl-sequence", "steps" in
  let* clock = match List.assoc_opt clock_field row.fields with
    | Some (`Int n) when n >= 0 -> Ok (`Int n) | _ -> Error "machine observation clock missing" in
  let cursor = `String (string_of_int count) in
  let extra = match machine with
    | Machine_lane.Msx -> []
    | Machine_lane.Dos -> List.filter (fun (key,_) -> key="program" || key="controller") row.fields in
  let observation = `Assoc (["id",`String row.id;"kind",`String "capture";
    "observed_at",`Float row.observed_at;"actor",`Null;
    "evidence",`List [evidence_json screen.png;evidence_json input_ledger];"screen",evidence_json screen.png;
    "screen_image",`Assoc ["format",`String "png";"width",`Int screen.width;"height",`Int screen.height];
    "machine_id",`String machine_id;"incarnation",`String incarnation;clock_field,clock;
    "input_cursor",cursor;"input_ledger",`Assoc ["format",`String format;
      "entry_count",`Int count;"evidence",evidence_json input_ledger]] @ extra) in
  Ok (envelope ~id ~incarnation ~cursor ~complete:true ~detail:`Null [observation])
let browser_document ~store ~max_bytes ~read_browser_document ~id ~installation_id ~selection ~tab_id ~target_id ~environment ~request_id =
  let route = match selection with
    | Live client -> Browser_lane.Live_route (Some client) in
  let* fields = match read_browser_document ~installation_id ~route ~tab_id with
    | Error message -> Error message
    | Ok (Browser_lane.Answered (`Assoc envelope)) ->
        (match List.assoc_opt "ok" envelope, List.assoc_opt "data" envelope with
         | Some (`Bool true), Some (`Assoc fields) -> Ok fields
         | _ -> Error "browser did not produce a document capture")
    | Ok (Browser_lane.Answered _) -> Error "invalid browser envelope"
    | Ok Browser_lane.Lane_absent -> Error "browser lane unavailable"
    | Ok Browser_lane.Timed_out -> Error "browser transport deadline elapsed"
    | Ok (Browser_lane.Refused reason | Browser_lane.Rejected_before_effect reason) -> Error reason in
  let* url = text fields "url" in let* document_id = text fields "documentId" in
  let* client = text fields "clientId" in
  let* () = match selection with
    | Live expected when not (String.equal client (Browser_lane.client_id_to_string expected)) ->
        Error "document belongs to a different browser client"
    | Live _ -> Ok () in
  let* observed_at = match List.assoc_opt "observedAt" fields with
    | Some (`Float n) when Float.is_finite n -> Ok n
    | Some (`Int n) -> Ok (float_of_int n) | _ -> Error "document timestamp missing" in
  let* html, complete = match List.assoc_opt "html" fields, List.assoc_opt "htmlComplete" fields with
    | Some (`String html), Some (`Bool true) when String.length html <= max_bytes -> Ok (`String html,true)
    | Some (`String _), Some (`Bool true) -> Ok (`Null,false)
    | Some `Null, Some (`Bool false) -> Ok (`Null,false)
    | _ -> Error "inconsistent same-document HTML capture" in
  let* returned_tab = match List.assoc_opt "tabId" fields with Some (`Int value) -> Ok value
    | _ -> Error "document tab identity missing" in
  if returned_tab <> tab_id then Error "document belongs to a different tab" else
  let body = `Assoc fields in
  let body_bytes = Yojson.Safe.to_string body in
  let* () = if String.length body_bytes > max_bytes
    then Error "document capture exceeds package ingress envelope" else Ok () in
  let* evidence = Systhread_host.run ~label:"addon-source-blob-write" (fun () -> Lane_addon_store.write_blob store body_bytes) in
  let observation = `Assoc ["id", `String (Printf.sprintf "%s/%d/%s/%.6f" client tab_id document_id observed_at);
    "kind", `String "browser"; "observed_at", `Float observed_at;
    "actor", `String ("browser:" ^ client); "evidence", `List [evidence_json evidence];
    "target", `Assoc ["id", `String target_id; "environment", `String environment; "url", `String url];
    "request_id", `String request_id; "client_id", `String client;
    "tab_id", `String (string_of_int returned_tab); "document_id", `String document_id; "html", html] in
  let detail = if complete then `Null else
    match List.assoc_opt "htmlUnavailableReason" fields with
    | Some (`String reason) when reason <> "" -> `String reason
    | _ -> `String "same-document HTML unavailable or exceeds ingress envelope" in
  Ok (envelope ~id ~incarnation:(client ^ "/" ^ document_id)
    ~cursor:(`String evidence.uri) ~complete
    ~detail [observation])
let lane_output ~store ~max_bytes ~resolve_lane_output ~id ~installation_id ~output_id =
  let* captured = resolve_lane_output ~installation_id in
  let* selection = match output_id with
    | None -> Ok Lane_addon_types.All_lanes
    | Some name -> (match List.assoc_opt name captured.outputs with
        | Some selection -> Ok selection
        | None -> Error ("upstream package does not expose output_id: " ^ name)) in
  let selected = match selection with
    | Lane_addon_types.All_lanes -> captured.output
    | Lane_addon_types.Selected_lanes lanes ->
        let identities = List.map (fun lane -> captured.instance_id ^ "/" ^ lane) lanes in
        { captured.output with rows = List.filter (fun (row : Lane_addon_types.row) ->
            List.mem row.lane_id identities) captured.output.rows } in
  let producer = `Assoc ["installation_id", `String captured.installation_id;
    "instance_id", `String captured.instance_id; "run_id", `String captured.run_id;
    "configuration_revision", `String captured.configuration_revision;
    "package_revision", `String captured.package_revision;
    "observation_seq", `Int captured.observation_seq;
    "output_id", Option.fold ~none:`Null ~some:(fun name -> `String name) output_id;
    "output_selection", Lane_addon_types.output_selection_to_json selection;
    "coverage_scope", `String "whole_producer"] in
  let* sampling_receipts = Systhread_host.run ~label:"addon-source-sampling-receipts" (fun () ->
    Lane_addon_sampling.retained_receipts ~store ~instance_id:captured.instance_id ~max_bytes selected) in
  let sampling_receipts = `List sampling_receipts in
  let output = Lane_addon_types.output_to_json selected in
  let bytes = Yojson.Safe.to_string (`Assoc ["producer", producer; "output", output; "sampling_receipts",sampling_receipts]) in
  if String.length bytes > max_bytes then Error "upstream output exceeds the remaining ingress envelope"
  else
    let* reference = Systhread_host.run ~label:"addon-source-blob-write" (fun () -> Lane_addon_store.write_blob store bytes) in
    let complete = captured.status.complete
      && List.for_all (fun (c : Lane_addon_types.coverage) -> c.complete) captured.output.coverage in
    let detail = if complete then None else Some "latest completed output has incomplete source or worker coverage" in
    let observation = `Assoc ["id", `String (captured.instance_id ^ "/output/" ^ string_of_int captured.observation_seq);
      "kind", `String "lane_output"; "observed_at", `Float (Time_compat.now ());
      "actor", `Null; "producer", producer; "output", output; "sampling_receipts",sampling_receipts;
      "producer_status", Lane_addon_types.coverage_to_json captured.status;
      "evidence", `List [evidence_json reference]] in
    Ok (envelope ~id ~incarnation:captured.instance_id
      ~cursor:(`String (string_of_int captured.observation_seq)) ~complete
      ~detail:(Option.fold ~none:`Null ~some:(fun value -> `String value) detail) [observation])

let acquire ~access ~store ~(package : Lane_addon_types.package) ~resolve_machine_output ~resolve_lane_output
    ~read_browser_document ~binding =
  let* () = validate binding in
  let* sources = parse binding in
  let capture ~max_bytes source =
    let result = match source with
      | Fusion_run {id;run_id} -> fusion_run ~access ~store ~max_bytes ~id ~run_id
      | Snapshot_file {id;path} -> snapshot_file ~access ~store ~max_bytes ~id path
      | Msx_capture {id} -> machine_capture ~store ~resolve_machine_output ~machine:Machine_lane.Msx ~id
      | Dos_capture {id} -> machine_capture ~store ~resolve_machine_output ~machine:Machine_lane.Dos ~id
      | Lane_output {id;installation_id;output_id} ->
          lane_output ~store ~max_bytes ~resolve_lane_output ~id ~installation_id ~output_id
      | Browser_document {id;installation_id;selection;tab_id;target_id;environment;request_id} ->
          browser_document ~store ~max_bytes ~read_browser_document ~id ~installation_id ~selection
            ~tab_id ~target_id ~environment ~request_id in
    match result with Ok json -> json | Error message -> unavailable source message in
  (* Reserve room for an honest unavailable result for every source before
     capturing any. A large first snapshot cannot silently hide later sources
     or multiply the configured ingress envelope by the source count. *)
  let budget_message = "source omitted: combined observation ingress envelope exhausted" in
  let fallback source = unavailable source budget_message in
  let wire_length json = String.length (Yojson.Safe.to_string json) in
  let reserved = List.map (fun source -> source, fallback source, wire_length (fallback source)) sources in
  let separators = max 0 (List.length sources - 1) in
  let minimum = List.fold_left (fun n (_, _, length) -> n + length) (2 + separators) reserved in
  if minimum > (Lane_addon_types.max_reply_bytes package) then
    Error "binding source identities exceed the combined ingress envelope"
  else
    let rec loop acc remaining reserved_rest = function
      | [] -> Ok (`List (List.rev acc))
      | (source, missing, missing_size) :: rest ->
          let tail_reserved = reserved_rest - missing_size in
          let available = remaining - tail_reserved in
          let captured = capture ~max_bytes:available source in
          let size = wire_length captured in
          let selected, size = if size <= available then captured, size else missing, missing_size in
          loop (selected :: acc) (remaining - size) tail_reserved rest in
    let available = (Lane_addon_types.max_reply_bytes package) - 2 - separators in
    loop [] available (minimum - 2 - separators) reserved
