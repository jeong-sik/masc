module FC = Patchbay_first_class
module Signal = Patchbay_signal
module Toml = Patchbay_toml
module Changes = Patchbay_cable_changes
module Sources = Server_patch_plan_sources
module Offered = Patchbay_offered_jacks
module Inputs = Patchbay_offered_in_jacks
module Tool = Runtime_official_client_tool

open Result.Syntax

type catalog = {
  index : Yojson.Safe.t;
  schedules : (string * string option) list;
  finished_goals : FC.module_addr list;
  at : FC.module_addr -> Inputs.jacks option;
  members : FC.slug -> string list;
}

type proposal = {
  draft : Toml.patch_doc;
  changes : Changes.t;
  since_previous : Changes.t option;
  explanation : string;
  evidence : Sources.t;
}

type answer =
  | Proposed of { proposal : proposal; note : string option; catalog : catalog }
  | Replied of string
  | Restored of string

type exchange = { request : string; answer : string }

(* A provisional id is only an address in the copy displayed by the
   browser. The tools operate on the rechecked document, never those ids. *)
type preview = { shown : Signal.cable list; checked : Toml.patch_doc }

type edit = {
  original : Toml.patch_doc;
  preview : preview option;
  history : exchange list;
}

let start original = {original; preview = None; history = []}

let working edit = match edit.preview with
  | None -> edit.original
  | Some previous -> previous.checked

(* The model only edits ordinary routes. A connector reply, tool judgement
   or owner mention needs its own editor and an explicit choice of policy. *)
let managed (c : Signal.cable) =
  FC.followed_by_host c.from_jack.port
  || FC.is_connector_target c.to_jack.port
  || FC.equal_in_port c.to_jack.port FC.In_tool_run

let route_json (c : Signal.cable) =
  `Assoc [
    "id", `String c.id;
    "from", `String (FC.out_jack_to_string c.from_jack);
    "to", `String (FC.in_jack_to_string c.to_jack);
    "wake", `String (FC.wake_mode_to_string c.wake);
    "when", `String (Toml.filter_to_string c.filter);
    "exclude_actor", `Bool c.exclude_actor;
    "members", (match c.to_members with
      | Every_member -> `Null
      | These_members names -> `List (List.map (fun name -> `String name) names));
    "gate", (match c.gate with None -> `Null | Some gate -> `String (Toml.gate_to_string gate));
    "managed", `Bool (managed c)
  ]

let prompt plan edit ~restorable =
  (* Number the user's actual lines. Model replies, document metadata
     and instructions are never citable. *)
  let lines = List.mapi (fun index {request; _} ->
      Sources.lines ~turn:(index + 1) request) edit.history in
  let current = Sources.lines ~turn:(List.length lines + 1) plan in
  let exchange rows {answer; _} =
    `Assoc ["request", Sources.lines_json rows; "answer", `String answer] in
  let history = match edit.history with
    | [] -> []
    | turns -> ["previous_turns", `List (List.map2 exchange lines turns)]
  in
  let input = `Assoc ([
    "plan", Sources.lines_json current;
    "current_cables", `List (List.map route_json (working edit).cables);
    "restorable_cables", `List (List.map route_json restorable)
  ] @ history) in
  Yojson.Safe.to_string input, List.concat (lines @ [current])

let require_module catalog address =
  match catalog.at address with
  | Some ports -> Ok ports
  | None -> Error ("Module unavailable: " ^ FC.module_addr_to_string address)

let rec check_gate catalog (gate : Signal.gate_condition) =
  let known address = Result.map ignore (require_module catalog address) in
  match gate with
  | Gate_const _ | Gate_approval_clear -> Ok ()
  | Gate_group_has_idle slug -> known (FC.Mod_group slug)
  | Gate_goal_phase_is {goal_id; phase=_} -> known (FC.Mod_goal (Specific_goal goal_id))
  | Gate_not inner -> check_gate catalog inner
  | Gate_all gates ->
      List.fold_left (fun acc g -> Result.bind acc (fun () -> check_gate catalog g)) (Ok ()) gates

let require_produced catalog (from : FC.out_jack) (source : Inputs.jacks) =
  let is_source (o : Offered.out_jack_view) = FC.equal_out_port o.jack.port from.port && o.produced in
  if List.exists (FC.equal_module_addr from.owner) catalog.finished_goals then
    Error "A finished goal cannot emit a new change until reopened."
  else if not (List.exists is_source source.out_jacks) then
    Error ("Unavailable or silent source: " ^ FC.out_jack_to_string from)
  else Ok ()

let require_source catalog (from : FC.out_jack) =
  let* source = require_module catalog from.owner in
  require_produced catalog from source

let offered catalog (c : Signal.cable) =
  let from = c.from_jack and target = c.to_jack in
  let* source = require_module catalog from.owner in
  let* receiver = require_module catalog target.target in
  let* () =
    if managed c then Error "Use the dedicated channel or tool editor for this connection."
    else require_produced catalog from source
  in
  let is_target (i : Inputs.in_jack_view) = FC.equal_in_port i.in_jack.port target.port in
  let quorum (Inputs.Group_quorum group) =
    FC.equal_module_addr group target.target
    && match target.port with
       | FC.In_group_quorum count -> count > 0
       | FC.In_keeper_inbox | In_group_dispatch_one | In_group_route_owner | In_group_broadcast
       | In_panel_deliberate | In_addon_refresh | In_addon_act _ | In_utility_trigger
       | In_walk_run | In_connector_turn | In_connector_reply | In_tool_run -> false
  in
  if not (List.exists is_target receiver.in_jacks || List.exists quorum receiver.in_jack_forms) then
    Error ("Input unavailable: " ^ FC.in_jack_to_string target)
  else
    let* () = match FC.schedule_id_of_module_addr from.owner with
      | None -> Ok ()
      | Some id ->
          (match List.assoc_opt id catalog.schedules with
           | Some (Some keeper_name) when Signal.accepts_schedule_tick ~keeper_name target -> Ok ()
           | Some _ | None -> Error "A schedule only reaches the Keeper it wakes.")
    in
    let* () = match c.to_members with
      | Every_member -> Ok ()
      | These_members names ->
          let known = match target.target with
            | FC.Mod_group group -> catalog.members group
            | FC.Mod_keeper _ | Mod_goal _ | Mod_tasks | Mod_verifier | Mod_panel _ | Mod_board _
            | Mod_schedule _ | Mod_addon _ | Mod_tool _ | Mod_utility _ | Mod_walk _ -> []
          in
          (match List.find_opt (fun name -> not (List.exists (String.equal name) known)) names with
           | None -> Ok ()
           | Some name ->
               Error (FC.module_addr_to_string target.target ^ " has no member named " ^ name))
    in
    let* () = match c.filter with
      | Filter_goal_id id -> Result.map ignore (require_module catalog (FC.Mod_goal (Specific_goal id)))
      | Filter_group_goals group -> Result.map ignore (require_module catalog (FC.Mod_group group))
      | Filter_tool_name name -> Result.map ignore (require_module catalog (FC.Mod_tool name))
      | Filter_any | Filter_has_ref _ | Filter_verdict _ | Filter_channels _
      | Filter_writers _ | Filter_slack_mentions _ | Filter_effects _ -> Ok ()
    in
    match c.gate with
    | None -> Ok ()
    | Some g when Signal.gate_never_opens g -> Error "The gate cannot open."
    | Some g -> check_gate catalog g

let fields (json : Yojson.Safe.t) =
  match json with
  | `Assoc items -> Some (List.sort (fun (a, _) (b, _) -> String.compare a b) items)
  | _ -> None

let addition ~id json =
  match fields json with
  | Some [ "exclude_actor", `Bool exclude_actor; "from", `String source;
           "gate", gate; "members", members; "to", `String target; "wake", `String wake; "when", `String filter ] ->
      let* from_jack = FC.parse_out_jack source in
      let* to_jack = FC.parse_in_jack target in
      let* wake = FC.wake_mode_of_string wake |> Option.to_result ~none:"Unknown wake mode." in
      let* filter = Toml.parse_filter filter in
      let* to_members = match members with
        | `Null -> Ok Signal.Every_member
        | `List names ->
            let name = function
              | `String name -> Ok name
              | _ -> Error "members must be Keeper names or null." in
            let* names = List.fold_right (fun item rest ->
              let* rest = rest in
              Result.map (fun name -> name :: rest) (name item)) names (Ok []) in
            Ok (Signal.These_members names)
        | _ -> Error "members must be a list of Keeper names or null."
      in
      let* gate = match gate with
        | `Null -> Ok None
        | `String expr -> Result.map Option.some (Toml.parse_gate expr)
        | _ -> Error "gate must be a gate expression or null."
      in
      Ok { Signal.id; from_jack; to_jack; to_members; wake; filter; exclude_actor; gate }
  | _ -> Error "A connection requires from, to, members, wake, when, exclude_actor and gate."

let revise (draft : Toml.patch_doc) ~add ~remove ~restore =
  let rec without cables = function
    | [] -> Ok cables
    | id :: ids ->
        (match List.find_opt (fun (c : Signal.cable) -> String.equal c.id id) cables with
         | None -> Error ("Unknown or repeated cable id: " ^ id)
         | Some c when managed c -> Error "Cannot remove a managed channel or tool connection."
         | Some _ -> without (List.filter (fun (c : Signal.cable) -> not (String.equal id c.id)) cables) ids)
  in
  let* kept = without draft.cables remove in
  (* Only original cables resolved on the server can rejoin another
     identical route. Reserve their ids before assigning provisional ones. *)
  let kept = kept @ restore in
  (* Allocate against the original too. A newly proposed route must not
     inherit the identity of one removed in this same change. *)
  let taken = List.map (fun (c : Signal.cable) -> c.id) (draft.cables @ restore) in
  let rec append taken added = function
    | [] ->
        let additions = List.rev added in
        Ok ({draft with cables = kept @ List.map fst additions}, additions)
    | (make, evidence) :: rest ->
        let id = Patchbay_drop_commit.alloc_cable_id taken ("cable-" ^ string_of_int (List.length taken + 1)) in
        let* (cable : Signal.cable) = make ~id in
        if List.mem cable.id taken then Error "This cable id already belongs to the draft."
        else if List.exists (Changes.same_route cable) kept
                || List.exists (fun (other, _) -> Changes.same_route cable other) added then
          Error "This connection already exists."
        else append (cable.id :: taken) ((cable, evidence) :: added) rest
  in
  let* revised, additions = append taken [] add in
  let changes = Changes.between ~before:draft.cables ~after:revised.cables in
  if Changes.is_empty changes then Error "The proposed connections are unchanged."
  else if List.length changes.added <> List.length add + List.length restore then
    Error "Leave unchanged connections in place. Do not remove and recreate them."
  else Ok (revised, additions)

let tool_edit ~lines ~restorable draft ~add ~remove ~restore =
  let rec read_rows decode acc = function
    | [] -> Ok (List.rev acc)
    | `Assoc row :: rest ->
        let refs, content = List.partition (fun (k, _) -> String.equal k "sources") row in
        let* sources = match refs with
          | [_, value] -> Sources.read lines value
          | _ -> Error "Each change requires sources."
        in
        let* value = decode content in
        read_rows decode ((value, sources) :: acc) rest
    | _ -> Error "Each change must be an object."
  in
  let cable_id = function
    | ["id", `String id] -> Ok id
    | _ -> Error "Supply only a cable id and sources."
  in
  let* removed = read_rows cable_id [] remove in
  let* requested = read_rows cable_id [] restore in
  let rec originals available acc = function
    | [] -> Ok (List.rev acc)
    | (id, _) :: rest ->
        match List.partition (fun (c : Signal.cable) -> String.equal c.id id) available with
        | [original], remaining -> originals remaining (original :: acc) rest
        | _ -> Error "Restore a distinct id from restorable_cables."
  in
  let* restored = originals restorable [] requested in
  let* additions = read_rows (fun row -> Ok (fun ~id -> addition ~id (`Assoc row))) [] add in
  let* revised, added = revise draft ~remove:(List.map fst removed) ~add:additions ~restore:restored in
  Ok (revised, added, removed, restored)

let rec check_routes catalog = function
  | [] -> Ok ()
  | cable :: rest ->
      let* () = offered catalog cable in
      check_routes catalog rest

(* A proposed route is not yet a published identity. Rebuild the net edit
   against the actual editor document, preserving its metadata and ids even
   when a later turn restores a route removed by an earlier suggestion.
   Previous proposals from the browser go through exactly the same checks. *)
type validation = Suggestion | Revision | Selection

let validate ~purpose ~read ~check (base : Toml.patch_doc) cables =
  let* catalog = read () in
  let changes = Changes.between ~before:base.cables ~after:cables in
  let* () = check_routes catalog changes.added in
  let* draft = match purpose with
    | Revision when Changes.is_empty changes -> Ok base
    | Suggestion | Revision | Selection ->
        let remove = List.map (fun (c : Signal.cable) -> c.id) changes.removed in
        let add = List.map (fun (c : Signal.cable) ->
          (fun ~id -> Ok (if purpose = Selection then c else {c with id})), ()) changes.added in
        revise base ~add ~remove ~restore:[] |> Result.map fst
  in
  let* (checked : Toml.patch_doc) = check draft in
  Ok (checked, Changes.between ~before:base.cables ~after:checked.cables, catalog)

let review_selection ~read ~check base cables =
  let* draft, changes, _ = validate ~purpose:Selection ~read ~check base cables in
  Ok (draft, changes)

let resume ~read ~check ~history ~preview (original : Toml.patch_doc) =
  let* preview = match preview with
    | None -> Ok None
    | Some shown ->
        let* checked, _, _ = validate ~purpose:Suggestion ~read ~check original shown in
        Ok (Some {shown; checked})
  in
  Ok {original; preview; history}

let object_schema required properties : Yojson.Safe.t =
  `Assoc ["type", `String "object"; "additionalProperties", `Bool false;
          "properties", `Assoc properties; "required", `List (List.map (fun key -> `String key) required)]

let string_schema = `Assoc ["type", `String "string"]
let array_schema items = `Assoc ["type", `String "array"; "items", items]

let all_fields properties = object_schema (List.map fst properties) properties

let cable_schema sources = all_fields [
  "sources", sources;
  "from", string_schema; "to", string_schema;
  "members", `Assoc ["type", `List [`String "array"; `String "null"]; "items", string_schema;
                     "description", `String "For a cable into a group: the Keepers of the group it reaches. The group's input then chooses among these alone. Use null for every member, and for a cable into anything else."];
  "when", `Assoc ["type", `String "string"; "description", `String "Patchbay filter such as any, has_ref:task or has_ref:goal. On an output carrying Goal references, use goal:<id> for one Goal or group_goals:<group-id> to follow an offered group's current Goals."];
  "wake", `Assoc ["type", `String "string";
                  "enum", `List (List.map (fun name -> `String name) FC.wake_mode_names)];
  "exclude_actor", `Assoc ["type", `String "boolean"];
  "gate", `Assoc ["type", `List [`String "string"; `String "null"];
                  "description", `String "Test at delivery, e.g. group_has_idle:<group> or approval_clear. A closed gate skips this signal without queuing it. Use null for no gate."]
]

let tool name description input_schema respond : Tool.dynamic_tool =
  { name; description; input_schema; loading = Tool.Upfront; result_bound = Tool.Unbounded;
    execution_mode = (fun _ -> Agent_core.Tool_contract.Serial);
    call_effect = Agent_core.Tool.(Always Read_only);
    call = (fun ~call_id:_ input ->
      let success, content =
        match respond input with
        | Ok result -> true, Yojson.Safe.to_string result
        | Error reason -> false, reason
      in
      { success; content; content_blocks = None; abort_turn = None; on_response_sent = None }) }

let ask ~read ~check ~turn ~plan edit =
  let active = working edit in
  let previous = match edit.preview with
    | None -> Changes.empty
    | Some preview -> Changes.between ~before:edit.original.cables ~after:preview.shown
  in
  let* restorable = match previous.removed with
    | [] -> Ok []
    | missing ->
        let* catalog = read () in
        Ok (List.filter (fun cable -> Result.is_ok (offered catalog cable)) missing)
  in
  let prompt, lines = prompt plan edit ~restorable in
  let sources = Sources.citation_schema in
  let by_id = array_schema (all_fields ["id", string_schema; "sources", sources]) in
  let review ~restored (draft : Toml.patch_doc) =
    let purpose = match edit.preview with None -> Suggestion | Some _ -> Revision in
    let* checked, changes, catalog = validate ~purpose ~read ~check edit.original draft.cables in
    (* A restored cable cancels a removal in the cumulative diff. It
       therefore needs its own port check, including at final handoff. *)
    let* () = check_routes catalog restored in
    Ok (checked, changes, catalog)
  in
  let catalog =
    tool "patchbay_catalog"
      "List available modules and shared ports. Supply module for its full jack addresses. Only produced outputs can be used."
      (object_schema [] ["module", string_schema])
      (fun input ->
        let* offer = read () in
        match fields input with
        | Some [] -> Ok offer.index
        | Some ["module", `String name] ->
            let* address = FC.parse_module_addr name in
            let* jacks = require_module offer address in
            Ok (`Assoc (Server_person_patches.jacks_fields jacks))
        | _ -> Error "Supply either an empty object or a module address.")
  in
  let accepted = ref None in
  let propose =
    tool "patchbay_propose"
      "Edit current_cables. Remove by current id. Restore by id from restorable_cables to keep all original settings. Use empty arrays for unused operations. Validation only."
      (all_fields ["add", array_schema (cable_schema sources);
                   "remove", by_id; "restore", by_id;
                   "explanation", string_schema])
      (fun input ->
        (* A rejected revision must not silently offer an earlier proposal. *)
        accepted := None;
        match fields input with
        | Some ["add", `List add; "explanation", `String explanation;
                "remove", `List remove; "restore", `List restore]
          when not (String.equal (String.trim explanation) "") ->
            let* draft, added, removed, restored =
              tool_edit ~lines ~restorable active ~add ~remove ~restore in
            let* () =
              if List.exists (fun (c, _) -> List.exists (Changes.same_route c) previous.removed) added
              then Error "Use restore with the original id for a removed connection."
              else Ok ()
            in
            let* checked, cumulative, _ = review ~restored draft in
            (* A tool removing a provisional route must see that removal,
               under the same id that appeared in current_cables. *)
            let step = match edit.preview with
              | None -> cumulative
              | Some _ -> Changes.between ~before:active.cables ~after:checked.cables
            in
            accepted := Some (checked, explanation, added, removed, restored);
            Ok (`Assoc ["added", `List (List.map route_json step.added);
                        "removed", `List (List.map route_json step.removed)])
        | _ -> Error "Supply add, remove, restore and a nonempty explanation.")
  in
  let* reply = turn ~prompt ~tools:[catalog; propose] in
  match !accepted with
  | Some (candidate, explanation, added, removed, restored) ->
      let* draft, changes, catalog = review ~restored candidate in
      let text = String.trim reply in
      let note =
        if String.equal text "" || String.equal text (String.trim explanation) then None
        else Some text
      in
      if Changes.is_empty changes then
        Ok (Restored (String.concat "\n\n" (explanation :: Option.to_list note)))
      else
        let* evidence = Sources.resolve ~lines ~previous ~added ~removed changes in
        let since_previous = Option.map (fun previous ->
          Changes.between ~before:previous.shown ~after:draft.cables) edit.preview
        in
        Ok (Proposed {proposal = {draft; changes; since_previous; explanation; evidence}; note; catalog})
  | None when not (String.equal (String.trim reply) "") -> Ok (Replied reply)
  | None -> Error "No proposal or answer was returned."
