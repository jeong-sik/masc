(** Comment-preserving runtime config text edits and route references.
    File observations, locking, validation and publication belong to Runtime. *)

open Result.Syntax

let runtime_table = Runtime_toml_namespace.(key Runtime)
let egress_table = Runtime_toml_namespace.(key Egress)
let assignments_path = [ runtime_table; "assignments" ]
let assignments_table = String.concat "." assignments_path
let fusion_presets_table = Runtime_toml_namespace.(path Fusion) "presets"

(* Every writer below replaces a span it located by structural lines. A value
   left open runs that span to the end of the file, and a stray bracket in a
   file that does not parse can close a value past the lines that follow it;
   either way a replacement would drop those lines and the result would still
   load. Such a file is refused before anything is located. *)
let closed_lines = Toml_line_editor.readable_lines

(* The lines after the value opening on [opening]. Reached only through
   [closed_lines], so the value closes before the lines run out; were it not
   to, keeping [rest] would lose nothing. *)
let after_value ~opening rest =
  Option.value ~default:rest (Toml_line_editor.skip_value ~opening rest)
;;

let contains_newline s =
  String.exists (function
    | '\n' | '\r' -> true
    | _ -> false)
    s
;;


let is_runtime_header = Toml_line_editor.is_table ~path:runtime_table

let find_structural_index pred lines =
  let rec loop index = function
    | [], _ | _, [] -> None
    | line :: rest_lines, structural :: rest_structural ->
      if structural && pred line
      then Some index
      else loop (index + 1) (rest_lines, rest_structural)
  in
  loop 0 (lines, Toml_line_editor.structural_lines lines)
;;


let replace_or_append_line section_lines ~key ~line =
  match
    find_structural_index
      (fun existing ->
         match Toml_line_editor.key_path_of_line existing with
         | Some existing_key -> List.equal String.equal existing_key [ key ]
         | None -> false)
      section_lines
  with
  | None -> section_lines @ [ line ]
  | Some index ->
    let before, from_key = Toml_line_editor.split_at index section_lines in
    (match from_key with
     | [] -> before @ [ line ]
     | opening :: rest ->
       before @ (line :: after_value ~opening rest))
;;

let remove_key_span section_lines ~key =
  match
    find_structural_index
      (fun existing ->
         match Toml_line_editor.key_path_of_line existing with
         | Some existing_key -> List.equal String.equal existing_key [ key ]
         | None -> false)
      section_lines
  with
  | None -> section_lines
  | Some index ->
    let before, from_key = Toml_line_editor.split_at index section_lines in
    (match from_key with
     | [] -> before
     | opening :: rest ->
       before @ after_value ~opening rest)
;;

let replace_or_append_runtime_scalar section_lines ~key ~runtime_id =
  let line = Toml_line_editor.scalar_line ~key ~value:runtime_id in
  replace_or_append_line section_lines ~key ~line
;;

let remove_runtime_scalar section_lines ~key =
  remove_key_span section_lines ~key
;;

let append_runtime_section lines ~key ~runtime_id =
  let section = [ "[" ^ runtime_table ^ "]"; Toml_line_editor.scalar_line ~key ~value:runtime_id ] in
  match List.rev lines with
  | [] -> section
  | last :: _ when String.equal (String.trim last) "" -> lines @ section
  | _ -> lines @ ("" :: section)
;;

let edit_runtime_assignment_text content ~keeper_name ~runtime_id =
  let read_assignments source =
    let* document = Otoml.Parser.from_string_result source in
    Runtime_toml.parse_keeper_assignments document
    |> Result.map_error (fun errors ->
      String.concat "; "
        (List.map (fun (e : Runtime_toml.parse_error) -> e.path ^ ": " ^ e.message) errors))
  in
  let edit =
    let* text = Toml_line_editor.edit_nested_scalar content
      ~path:assignments_path ~key:keeper_name
      ~value:(Option.map (fun id -> Toml_line_editor.String id) runtime_id)
      |> Result.map_error Toml_line_editor.nested_edit_error_message in
    let* before = read_assignments content in
    let* after = if String.equal content text then Ok before else read_assignments text in
    let others = List.remove_assoc keeper_name before in
    let expected = match runtime_id with
      | None -> others
      | Some id -> (keeper_name, id) :: others in
    if List.sort compare after = List.sort compare expected then Ok text
    else Error "the runtime loader reads different assignments after this edit"
  in
  Result.map_error (Printf.sprintf "keeper %S assignment: %s" keeper_name) edit
;;

(* [\[egress.keepers.<name>\]] as text, so a keeper's allowlist can be written
   by the same call that puts the keeper in the policy lane. Two files edited
   by hand is how the two halves come apart, and an allowlist that does not
   match its keeper's mode fails silently in the direction that looks like
   permission.

   The table is replaced wholesale rather than merged: an allowlist is the
   complete statement of what a keeper may reach, so a write that kept
   unnamed entries would mean an operator could not remove one. *)
let egress_keepers_table = [ egress_table; "keepers" ]

(* Quoted, like an assignment row's key: a keeper name carries dots
   (edgar.a.poe is live), and [egress.keepers.edgar.a.poe] would be a path
   into nested tables rather than one keeper. Unquoted, the loader reads
   "a" as an unknown key under keeper "edgar" and refuses the file. *)
let egress_keepers_header keeper_name =
  Printf.sprintf
    "[%s.\"%s\"]"
    (String.concat "." egress_keepers_table)
    (Toml_line_editor.escape_string keeper_name)
;;

let egress_allow_line allow =
  Printf.sprintf
    "allow = [%s]"
    (allow
     |> List.map (fun entry -> Printf.sprintf "\"%s\"" (Toml_line_editor.escape_string entry))
     |> String.concat ", ")
;;

(* The file has two authors, so the header is recognised by what the TOML
   grammar reads out of it rather than by its spelling: this writer quotes
   the key; an operator's hand may not, may space the brackets, may
   single-quote, may leave a note on the line. The loader reads every one of
   those as the path egress, keepers, name, and so does this, which is what
   keeps one keeper at one table. [\[\[egress.keepers.<name>\]\]] is not the
   keeper's table: the loader refuses an array of tables as a keeper, so the
   writer leaves it as the table boundary it is. *)
let is_egress_keeper_header ~keeper_name line =
  match Toml_line_editor.header_of_line line with
  | Some (Toml_line_editor.Table path) ->
    List.equal String.equal path (egress_keepers_table @ [ keeper_name ])
  | Some (Toml_line_editor.Table_array _) | None -> false
;;

let update_egress_allow_text content ~keeper_name ~allow =
  let* lines, _trailing_newline = closed_lines content in
  let section = [ egress_keepers_header keeper_name; egress_allow_line allow ] in
  let updated_lines =
    match find_structural_index (is_egress_keeper_header ~keeper_name) lines with
    | None ->
      (match List.rev lines with
       | [] -> section
       | last :: _ when String.equal (String.trim last) "" -> lines @ section
       | _ -> lines @ ("" :: section))
    | Some header_index ->
      let before, from_header = Toml_line_editor.split_at header_index lines in
      (match from_header with
       | [] -> lines @ section
       | _ :: after_header ->
         let _replaced, after_section =
           match find_structural_index Toml_line_editor.is_table_header after_header with
           | None -> after_header, []
           | Some next -> Toml_line_editor.split_at next after_header
         in
         before @ section @ after_section)
  in
  Ok (Toml_line_editor.join_lines updated_lines ~trailing_newline:true)
;;

let remove_egress_allow_text content ~keeper_name =
  let* lines, _trailing_newline = closed_lines content in
  let updated_lines =
    match find_structural_index (is_egress_keeper_header ~keeper_name) lines with
    | None -> lines
    | Some header_index ->
      let before, from_header = Toml_line_editor.split_at header_index lines in
      (match from_header with
       | [] -> lines
       | _ :: after_header ->
         let _dropped, after_section =
           match find_structural_index Toml_line_editor.is_table_header after_header with
           | None -> after_header, []
           | Some next -> Toml_line_editor.split_at next after_header
         in
         before @ after_section)
  in
  Ok (Toml_line_editor.join_lines updated_lines ~trailing_newline:true)
;;

let update_runtime_scalar_text content ~key ~runtime_id =
  let* lines, _trailing_newline = closed_lines content in
  let updated_lines =
    match find_structural_index is_runtime_header lines, runtime_id with
    | None, None -> lines
    | None, Some runtime_id -> append_runtime_section lines ~key ~runtime_id
    | Some header_index, _ ->
      let before, from_header = Toml_line_editor.split_at header_index lines in
      (match from_header with
       | [] ->
         (match runtime_id with
          | None -> lines
          | Some runtime_id -> append_runtime_section lines ~key ~runtime_id)
       | header :: after_header ->
         let section_lines, after_section =
           match find_structural_index Toml_line_editor.is_table_header after_header with
           | None -> after_header, []
           | Some next_header_index -> Toml_line_editor.split_at next_header_index after_header
         in
         let next_section_lines =
           match runtime_id with
           | None -> remove_runtime_scalar section_lines ~key
           | Some runtime_id -> replace_or_append_runtime_scalar section_lines ~key ~runtime_id
         in
         before @ (header :: next_section_lines) @ after_section)
  in
  Ok (Toml_line_editor.join_lines updated_lines ~trailing_newline:true)
;;

(* A place in runtime.toml that names a lane. [resolve_assignment] reads a lane
   before a runtime of the same id, and each of these is resolved that way: a
   keeper's route is its assignment or, without one, the default, an operator
   Keeper's turn walks the spare after its route, and a Fusion run resolves
   each seat when it reaches it. [\[runtime.media\]] overrides and
   [verifier_exact] slots name runtimes only and never reach a lane, so they
   are not here. *)
type route_reference =
  | Keeper_assignment of string
  | Default_runtime
  | Spare_lane
  | Fusion_seat of
      { preset : string
      ; seat : Fusion_policy.seat_kind
      }

let route_reference_to_string = function
  | Keeper_assignment keeper_name -> Printf.sprintf "[%s].%s" assignments_table keeper_name
  | Default_runtime -> "[runtime].default, which every keeper without an assignment walks"
  | Spare_lane -> "[runtime].spare, which operator keeper turns walk after their own route"
  | Fusion_seat { preset; seat } ->
    Printf.sprintf "[%s.%s].%s" fusion_presets_table preset (Fusion_policy.seat_kind_key seat)
;;

(* [\[runtime.lanes."<id>"\]] is written by table path: the candidates live in
   their own table, one per lane.

   The id is quoted exactly when TOML requires it: a bare key is
   [A-Za-z0-9_-] and every runtime id carries a dot, so in practice this
   quotes. Either spelling names the same table to [Toml_line_editor.is_table],
   which compares the key path the grammar reads, so the choice is only what
   the operator sees in the file. *)
let table_path_under prefix id =
  let bare =
    String.for_all
      (function 'A' .. 'Z' | 'a' .. 'z' | '0' .. '9' | '_' | '-' -> true | _ -> false)
      id
  in
  if bare && not (String.equal id "")
  then Printf.sprintf "%s.%s" prefix id
  else
    (* [escape_string] escapes the contents; the quotes are the caller's. *)
    Printf.sprintf "%s.\"%s\"" prefix (Toml_line_editor.escape_string id)
;;

let lane_table_path lane_id = table_path_under (runtime_table ^ ".lanes") lane_id

let exec_ssh_endpoints_table = Runtime_toml_namespace.(path Exec) "ssh.endpoints"

type own_endpoint_kept =
  | Endpoint_account_shared
  | Endpoint_account_named_again of string
  | Endpoint_without_table_header

type own_endpoint_edit =
  | Own_endpoint_removed of
      { text : string
      ; endpoint : Exec_ssh_endpoint.t
      ; remaining : Exec_ssh_endpoint.t list
      }
  | Own_endpoint_undeclared
  | Own_endpoint_kept of own_endpoint_kept

let own_endpoint_kept_to_string = function
  | Endpoint_account_shared -> "it is not declared private_home = true"
  | Endpoint_account_named_again other ->
    Printf.sprintf "endpoint %s names the same account" other
  | Endpoint_without_table_header -> "it has no table header of its own"
;;

(* The account is one Keeper's alone only by the operator's declaration, so
   that declaration decides. A second registry name for the account keeps
   this one: with the private entry gone the account would read as shared,
   and the name left behind would open it to every Keeper's call. *)
let remove_own_exec_ssh_endpoint_text content (config : Runtime_schema.config) ~endpoint_name =
  match Runtime_schema.exec_ssh_endpoint config endpoint_name with
  | None -> Ok Own_endpoint_undeclared
  | Some endpoint when not endpoint.private_home ->
    Ok (Own_endpoint_kept Endpoint_account_shared)
  | Some endpoint ->
    let remaining =
      List.filter
        (fun (other : Exec_ssh_endpoint.t) -> not (String.equal other.name endpoint.name))
        config.exec_ssh_endpoints
    in
    let named_again = List.find_opt (Exec_ssh_endpoint.same_account endpoint) remaining in
    (match named_again with
     | Some other -> Ok (Own_endpoint_kept (Endpoint_account_named_again other.name))
     | None ->
       (match
          Toml_line_editor.remove_table
            content
            ~path:(table_path_under exec_ssh_endpoints_table endpoint.name)
        with
        | Toml_line_editor.Table_removed text ->
          Ok (Own_endpoint_removed { text; endpoint; remaining })
        | Toml_line_editor.Table_absent ->
          Ok (Own_endpoint_kept Endpoint_without_table_header)
        | Toml_line_editor.Table_removal_refused refusal -> Error refusal))
;;

let validated_lane_id lane_id =
  let lane_id = String.trim lane_id in
  if String.equal lane_id ""
  then Error "lane id must not be empty"
  else if contains_newline lane_id
  then Error "lane id must not contain newlines"
  else Ok lane_id
;;

let validated_lane_candidates runtime_ids =
  let runtime_ids = List.map String.trim runtime_ids in
  if runtime_ids = []
  then
    (* An empty list is not "no failover", it is a lane that resolves to
       nothing. Removing a lane is a different edit than emptying it. *)
    Error "a lane needs at least one candidate"
  else if List.exists (String.equal "") runtime_ids
  then Error "runtime_ids must not contain empty entries"
  else if List.exists contains_newline runtime_ids
  then Error "runtime_ids must not contain newlines"
  else Ok runtime_ids
;;

let lane_is_declared (config : Runtime_schema.config) lane_id =
  List.exists
    (fun (decl : Runtime_schema.lane_decl) -> String.equal decl.id lane_id)
    config.lane_decls
;;

let write_lane_candidates ~content ~lane_id ~runtime_ids =
  Toml_line_editor.edit_table_multiline_array
    content
    ~path:(lane_table_path lane_id)
    ~key:"candidates"
    ~values:runtime_ids
;;

(* Every place the config names a lane, with the route it names. The Fusion
   seats come from [Fusion_config.seat_routes_of_toml], which reads them
   without validating the presets. *)
let route_references (config : Runtime_schema.config) seats =
  List.map (fun (keeper_name, target) -> Keeper_assignment keeper_name, target)
    config.keeper_assignments
  @ (match config.default_runtime_id with
     | Some id -> [ Default_runtime, id ]
     | None -> [])
  @ (match config.spare_lane_id with
     | Some id -> [ Spare_lane, id ]
     | None -> [])
  @ List.map
      (fun (preset, seat, route) -> Fusion_seat { preset; seat }, String.trim route)
      seats
;;

(* A preset naming the lane at two panel seats is one reference to report. *)
let lane_references config seats ~lane_id =
  List.fold_left
    (fun found (reference, route) ->
       if String.equal route lane_id && not (List.mem reference found)
       then found @ [ reference ]
       else found)
    []
    (route_references config seats)
;;

let lane_edit_toml content =
  Result.map_error
    (fun detail -> "runtime config parse failed: " ^ detail)
    (Otoml.Parser.from_string_result content)
;;

(* The seats are read from the text under the lock, without validating the
   presets: a preset that does not validate still names what it names, so an
   error in another preset does not block a lane edit. Only a [fusion] whose
   values have the wrong TOML type hides its seats, and then a lane edit
   refuses rather than leave them pointing at a name that is gone. *)
let lane_fusion_seats toml ~lane_id =
  Fusion_config.seat_routes_of_toml toml
  |> Result.map_error (fun error ->
    Printf.sprintf
      "lane %S cannot be edited while the seats of [fusion] cannot be read (%s): \
       they may name the lane. Fix [fusion] first"
      lane_id
      (Fusion_config.config_error_message error))
;;

(* A seat is a route, so a rename rewrites every preset with a seat on the
   lane through the Fusion writer, in the same text as the header. The writer
   takes validated presets, so this needs [fusion] to load -- but only when a
   seat names the lane; otherwise [fusion] is not read. A preset the writer
   cannot address refuses the rename, and the refusal says the lane rename is
   what reached it. *)
let rename_fusion_seats text toml references ~lane_id ~new_lane_id =
  let seat_presets =
    List.filter_map
      (function
        | Fusion_seat { preset; _ } -> Some preset
        | Keeper_assignment _ | Default_runtime | Spare_lane -> None)
      references
  in
  match seat_presets with
  | [] -> Ok text
  | _ :: _ ->
    let* (fusion : Fusion_policy.t) =
      Fusion_config.of_toml toml
      |> Result.map_error (fun errors ->
        Printf.sprintf
          "renaming lane %S rewrites Fusion seats that name it, and [fusion] does not \
           load (%s). Fix [fusion] first"
          lane_id
          (String.concat "; " (List.map Fusion_config.config_error_message errors)))
    in
    List.fold_left
      (fun acc validated ->
         let* text = acc in
         let preset = Fusion_policy.Validated_preset.preset validated in
         if not (List.mem preset.name seat_presets)
         then Ok text
         else (
           let rename route =
             if String.equal (String.trim route) lane_id then new_lane_id else route
           in
           let* renamed =
             Fusion_policy.Validated_preset.of_preset
               (Fusion_policy.map_seat_routes rename preset)
             |> Result.map_error (fun invalid ->
               Printf.sprintf "preset %s %s after the rename" preset.name
                 (Fusion_policy.Validated_preset.invalid_to_string invalid))
           in
           Fusion_config_writer.upsert_preset text renamed
           |> Result.map_error (fun error ->
             Printf.sprintf "renaming lane %S rewrites a seat of preset %s, and %s"
               lane_id preset.name (Fusion_config_writer.error_message error))))
      (Ok text)
      fusion.presets
;;
