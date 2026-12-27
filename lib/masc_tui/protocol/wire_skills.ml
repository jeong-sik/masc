open Json_decode_fields
open Wire_common
open Result.Syntax

let skills_path = Skills_graphql_query.get_path
let skill_editor_sources_path = "/api/v1/skills/editor/sources"
let skill_editor_tools_path = "/api/v1/skills/editor/tools"
let skill_editor_read_path = "/api/v1/skills/editor/read"
let skill_editor_preview_new_path = "/api/v1/skills/editor/preview-new"
let skill_editor_create_path = "/api/v1/skills/editor/create"
let skill_editor_preview_path = "/api/v1/skills/editor/preview"
let skill_editor_save_path = "/api/v1/skills/editor/save"
let skill_editor_delete_path = "/api/v1/skills/editor"
let skills_refresh_path = "/api/v1/skills/refresh"

type skill_surface_kind =
  | Skill_instruction
  | Skill_unavailable

let skill_surface_kind_label = function
  | Skill_instruction -> "instruction"
  | Skill_unavailable -> "unavailable"

type skill_surface_entry = {
  reference : string;
  reference_json : Yojson.Safe.t option;
  kind : skill_surface_kind;
  summary : string option;
  error : string option;
}

type skills_snapshot = {
  state : string;
  snapshot_revision : string option;
  surfaces : skill_surface_entry list;
  shadows : string list;
  rejections : string list;
}

let string_of_skill_identity obj =
  match optional_nonblank_string obj "name" with
  | Ok (Some name) -> (
      match optional_nonblank_string obj "package_id" with
      | Ok (Some pkg) when not (String.equal pkg name) ->
          Printf.sprintf "%s (%s)" name pkg
      | Ok _ | Error _ -> name)
  | Ok None | Error _ -> (
      match optional_nonblank_string obj "package_id" with
      | Ok (Some pkg) -> pkg
      | Ok None | Error _ -> (
          match optional_nonblank_string obj "source_id" with
          | Ok (Some src) -> src
          | Ok None | Error _ -> "skill"))

let string_of_ref_or_obj json =
  match json with
  | `String s -> s
  | `Assoc _ -> (
      match optional_object_field json "identity" with
      | Ok (Some id_obj) -> string_of_skill_identity id_obj
      | Ok None | Error _ -> (
          match optional_nonblank_string json "name" with
          | Ok (Some n) -> n
          | Ok None | Error _ -> (
              match optional_nonblank_string json "identity" with
              | Ok (Some id) -> id
              | Ok None | Error _ -> (
                  match optional_nonblank_string json "package_id" with
                  | Ok (Some pkg) -> (
                      match optional_object_field json "reason" with
                      | Ok (Some r_obj) -> (
                          match optional_nonblank_string r_obj "kind" with
                          | Ok (Some rk) -> Printf.sprintf "%s: %s" pkg rk
                          | Ok None | Error _ -> pkg)
                      | Ok None | Error _ -> pkg)
                  | Ok None | Error _ -> (
                      match optional_nonblank_string json "source_id" with
                      | Ok (Some src) -> (
                          match optional_object_field json "reason" with
                          | Ok (Some r_obj) -> (
                              match optional_nonblank_string r_obj "kind" with
                              | Ok (Some rk) -> Printf.sprintf "%s: %s" src rk
                              | Ok None | Error _ -> src)
                          | Ok None | Error _ -> src)
                      | Ok None | Error _ -> (
                          match optional_nonblank_string json "id" with
                          | Ok (Some id) -> id
                          | Ok None | Error _ -> "entry"))))))
  | other -> Yojson.Safe.to_string other

let skill_identity_display (identity : Skills_graphql_t.skill_identity) =
  if String.equal identity.package_id identity.name then identity.name
  else Printf.sprintf "%s (%s)" identity.name identity.package_id

(* The editor endpoints take a reference back in the shape the server
   publishes it: [identity] and [content_revision]. *)
let skill_reference_json (reference : Skills_graphql_t.skill_reference) =
  `Assoc
    [
      ( "identity",
        `Assoc
          [
            ("source_id", `String reference.identity.source_id);
            ("package_id", `String reference.identity.package_id);
            ("name", `String reference.identity.name);
          ] );
      ("content_revision", `String reference.content_revision);
    ]

let skill_rejection_kind_token = function
  | Skills_graphql_t.Document_rejected -> "document_rejected"
  | Skills_graphql_t.Document_unreadable -> "document_unreadable"
  | Skills_graphql_t.Exact_identity_duplicate -> "exact_identity_duplicate"
  | Skills_graphql_t.Invalid_package_id -> "invalid_package_id"

let skill_unready_state_token = function
  | Skills_graphql_t.Invalid_workspace -> "invalid_workspace"
  | Skills_graphql_t.Not_registered -> "not_registered"
  | Skills_graphql_t.Uninitialized -> "uninitialized"

let decode_skill_surface : Skills_graphql_t.skill_surface -> skill_surface_entry = function
  | Skills_graphql_t.SkillInstructionSurface (s : Skills_graphql_t.instruction_surface)
    ->
      let parts =
        List.filter
          (fun part -> String.trim part <> "")
          [ s.execution; s.activation_tool ]
        @ [ Printf.sprintf "%dB" s.body_bytes ]
      in
      {
        reference = skill_identity_display s.reference.identity;
        reference_json = Some (skill_reference_json s.reference);
        kind = Skill_instruction;
        summary = Some (String.concat " · " parts);
        error = None;
      }
  | Skills_graphql_t.SkillUnavailableSurface (s : Skills_graphql_t.unavailable_surface)
    ->
      {
        reference = skill_identity_display s.reference.identity;
        reference_json = Some (skill_reference_json s.reference);
        kind = Skill_unavailable;
        summary = None;
        error = Some s.error;
      }

let decode_skills_snapshot json =
  let* data = Planning_graphql_normalize.extract_normalized_data json in
  let* (root : Skills_graphql_t.query_root) =
    try
      Ok (Skills_graphql_j.query_root_of_string (Yojson.Safe.to_string data))
    with
    | Atdgen_runtime.Oj_run.Error msg ->
        Error ("skills GraphQL decode failed: " ^ msg)
    | Yojson.Json_error msg -> Error ("skills GraphQL JSON error: " ^ msg)
  in
  match root.skills with
  | Skills_graphql_t.SkillCatalogUnready (u : Skills_graphql_t.catalog_unready) ->
      Ok
        ({
          state = skill_unready_state_token u.state;
          snapshot_revision = None;
          surfaces = [];
          shadows = [];
          rejections = [];
        } : skills_snapshot)
  | Skills_graphql_t.SkillCatalogReady (r : Skills_graphql_t.catalog_ready) ->
      Ok
        ({
          state = "ready";
          snapshot_revision = Some r.snapshot_revision;
          surfaces = List.map decode_skill_surface r.surfaces;
          shadows =
            List.map
              (fun (sh : Skills_graphql_t.skill_shadow) ->
                Printf.sprintf "%s (%s) shadows %s (%s)" sh.winner.name
                  sh.winner.source_id sh.shadowed.name sh.shadowed.source_id)
              r.shadows;
          rejections =
            List.map
              (fun (rj : Skills_graphql_t.skill_rejection) ->
                let subject =
                  match rj.package_id with
                  | Some package_id -> package_id
                  | None -> rj.source_id
                in
                let reason =
                  match rj.diagnostics with
                  | [] -> skill_rejection_kind_token rj.kind
                  | sentences -> String.concat ", " sentences
                in
                Printf.sprintf "%s: %s" subject reason)
              r.rejections;
        } : skills_snapshot)

type skill_access =
  | Skill_read_only
  | Skill_read_write

let skill_access_to_string = function
  | Skill_read_only -> "read_only"
  | Skill_read_write -> "read_write"

type skill_authoring_tool = {
  name : string;
  description : string option;
  execution : string option;
}

type skill_editor_loaded = {
  reference : string;
  reference_json : Yojson.Safe.t;
  snapshot_revision : string;
  source_text : string;
  access : skill_access;
}

type skill_editor_preview = {
  reference : string option;
  kind : string option;
  activation_tool : string option;
  execution : string option;
  body_bytes : int option;
  diagnostics : string list;
}

type skill_write_request =
  | Create_skill of { source_id : string; package_id : string }
  | Save_skill of Yojson.Safe.t
  | Delete_skill of Yojson.Safe.t

type history_root = Workspace_root | Source_root

type skill_history = {
  previous : Skills_graphql_t.skill_reference;
  root : history_root;
  path : string;
}

type skill_replacement = {
  history : skill_history;
  written_revision : string;
}

type skill_write_status =
  | Skill_unchanged
  | Skill_saved_published of skill_replacement
  | Skill_saved_unpublished of skill_replacement
  | Skill_save_unconfirmed of skill_history
  | Skill_created_published
  | Skill_created_shadowed
  | Skill_created_unpublished
  | Skill_deleted_published
  | Skill_deleted_unpublished

type skill_editor_outcome = {
  status : skill_write_status;
  snapshot_revision : string option;
  reason : string option;
  recovery_id : string option;
  audit_status : string option;
  preview : skill_editor_preview option;
}

type skill_refresh_receipt = {
  ok : bool;
  snapshot_revision : string;
  publication : string;
}

let encode_skill_read_body ~reference_json =
  `Assoc [ ("reference", reference_json) ]

let encode_skill_preview_or_save_body ~reference_json ~source_text =
  `Assoc
    [ ("reference", reference_json); ("source_text", `String source_text) ]

let encode_skill_create_body ~source_id ~package_id ~kind ~source_text =
  let kind_s =
    match kind with
    | `Instruction -> "instruction"
    | `Composition -> "composition"
  in
  `Assoc
    [
      ("source_id", `String (String.trim source_id));
      ("package_id", `String (String.trim package_id));
      ("kind", `String kind_s);
      ("source_text", `String source_text);
    ]

let encode_skill_delete_body ~reference_json ~confirmed =
  `Assoc [ ("reference", reference_json); ("confirmed", `Bool confirmed) ]

let decode_skill_editor_sources json =
  let* _, body = unwrap_v2_or_raw json in
  let* raw = required_list_field body "sources" in
  decode_list "sources"
    (fun item -> required_nonblank_string item "source_id")
    raw

let decode_skill_editor_tools json =
  let* _, body = unwrap_v2_or_raw json in
  let* raw = required_list_field body "tools" in
  decode_list "tools"
    (fun item ->
      let* name = required_nonblank_string item "name" in
      let description =
        match optional_nonblank_string item "description" with
        | Ok v -> v
        | Error _ -> None
      in
      let execution =
        match optional_nonblank_string item "execution" with
        | Ok v -> v
        | Error _ -> None
      in
      Ok { name; description; execution })
    raw

let reference_of_json json =
  let* identity = required_object_field json "identity" in
  let* source_id = required_nonblank_string identity "source_id" in
  let* package_id = required_nonblank_string identity "package_id" in
  let* name = required_nonblank_string identity "name" in
  let* content_revision = required_nonblank_string json "content_revision" in
  Ok ({ identity = { source_id; package_id; name }; content_revision }
      : Skills_graphql_t.skill_reference)

let decode_skill_editor_loaded json =
  let* _, body = unwrap_v2_or_raw json in
  let* status = required_string_field body "status" in
  if not (String.equal status "ready") then
    Error (Printf.sprintf "unexpected Skill read status %S" status)
  else
    let* reference_json = required_object_field body "reference" in
    let* document = reference_of_json reference_json in
    let reference = skill_identity_display document.identity in
    let* snapshot_revision = required_nonblank_string body "snapshot_revision" in
    let* source_text = required_string_field body "source_text" in
    let* access_raw = required_nonblank_string body "access" in
    let* access =
      match access_raw with
      | "read_only" -> Ok Skill_read_only
      | "read_write" -> Ok Skill_read_write
      | other -> Error (Printf.sprintf "unknown skill access %S" other)
    in
    Ok { reference; reference_json; snapshot_revision; source_text; access }

let decode_skill_preview_obj obj =
  let* diagnostics = optional_string_list obj "diagnostics" in
  let profile_opt =
    match optional_object_field obj "profile" with
    | Ok v -> v
    | Error _ -> None
  in
  let reference, kind, activation_tool, execution, body_bytes =
    match profile_opt with
    | None -> (None, None, None, None, None)
    | Some p ->
        let ref_s =
          if has_field p "reference" then
            Some (string_of_ref_or_obj (member "reference" p))
          else None
        in
        let k =
          match optional_nonblank_string p "kind" with
          | Ok v -> v
          | Error _ -> None
        in
        let act =
          match optional_nonblank_string p "activation_tool" with
          | Ok v -> v
          | Error _ -> None
        in
        let exec =
          match optional_nonblank_string p "execution" with
          | Ok v -> v
          | Error _ -> None
        in
        let bb =
          match optional_object_field p "context" with
          | Ok (Some ctx) -> (
              match optional_int_field ctx "body_bytes" with
              | Ok v -> v
              | Error _ -> None)
          | Ok None | Error _ -> None
        in
        (ref_s, k, act, exec, bb)
  in
  Ok { reference; kind; activation_tool; execution; body_bytes; diagnostics }

let decode_skill_editor_preview json =
  let* _, body = unwrap_v2_or_raw json in
  let* prev_obj =
    match optional_object_field body "preview" with
    | Ok (Some p) -> Ok p
    | Ok None -> Ok body
    | Error _ as err -> err
  in
  decode_skill_preview_obj prev_obj

let history_for_reference ~stale status json =
  match reference_of_json json with
  | Error _ -> None
  | Ok reference ->
      let previous_read history = stale && reference = history.previous in
      (match status with
       | Skill_saved_published { history; written_revision }
       | Skill_saved_unpublished { history; written_revision } ->
           if previous_read history ||
              (reference.identity = history.previous.identity &&
               String.equal reference.content_revision written_revision)
           then Some history else None
       | Skill_save_unconfirmed history ->
           if previous_read history then Some history else None
       | Skill_unchanged | Skill_created_published | Skill_created_shadowed
       | Skill_created_unpublished | Skill_deleted_published | Skill_deleted_unpublished -> None)

let decode_history body (previous : Skills_graphql_t.skill_reference) =
  let* revision = required_string_field body "previous_content_revision" in
  let* location = required_string_field body "previous_body_root" in
  let* root =
    match location with
    | "workspace" -> Ok Workspace_root
    | "source" -> Ok Source_root
    | other -> Error (Printf.sprintf "unknown Skill history root %S" other)
  in
  let* path = required_nonblank_string body "previous_body_path" in
  if not (String.equal revision previous.content_revision)
     || not (Filename.is_relative path)
     || List.mem ".." (String.split_on_char '/' path)
     || not (String.equal (Filename.basename path) (revision ^ ".md"))
  then Error "Skill history did not identify the previous revision"
  else Ok { previous; root; path }

(* A failed replacement can still confirm that the previous text was archived. *)
let decode_skill_save_failure ~requested json =
  let* _, body = unwrap_v2_or_raw json in
  let* ok = required_bool_field body "ok" in
  let* code = required_string_field body "code" in
  if ok || not (String.equal code "write_failed") then Error "not a Skill replacement failure"
  else
    let* previous = reference_of_json requested in
    let* history = decode_history body previous in
    let* audit_status = optional_nonblank_string body "audit_status" in
    Ok { status = Skill_save_unconfirmed history; snapshot_revision = None;
         reason = None; recovery_id = None; audit_status; preview = None }

let written_document body =
  let* obj = required_object_field body "preview" in
  let* profile = required_object_field obj "profile" in
  let* raw = required_object_field profile "reference" in
  let* reference = reference_of_json raw in
  let* preview = decode_skill_preview_obj obj in
  Ok (reference, Some preview)

let decode_skill_editor_outcome ~request json =
  let* _, body = unwrap_v2_or_raw json in
  let* status = required_string_field body "status" in
  let* audit_status = optional_nonblank_string body "audit_status" in
  let published ?recovery_id preview status =
    let* revision = required_nonblank_string body "snapshot_revision" in
    Ok { status; snapshot_revision = Some revision; reason = None;
         recovery_id; audit_status; preview }
  in
  let unpublished ?recovery_id preview status =
    let* reason = required_nonblank_string body "reason" in
    Ok { status; snapshot_revision = None; reason = Some reason;
         recovery_id; audit_status; preview }
  in
  let mismatch () = Error "Skill receipt belongs to a different document or revision" in
  let unexpected value = Error (Printf.sprintf "unexpected Skill editor status %S" value) in
  match request with
  | Create_skill { source_id; package_id } ->
      let* accepted, preview = written_document body in
      if not (String.equal source_id accepted.identity.source_id
              && String.equal package_id accepted.identity.package_id)
      then mismatch ()
      else (
        match status with
        | "created_and_published" -> published preview Skill_created_published
        | "created_but_shadowed" -> published preview Skill_created_shadowed
        | "created_but_unpublished" -> unpublished preview Skill_created_unpublished
        | other -> unexpected other)
  | Save_skill requested ->
      let* previous = reference_of_json requested in
      let* accepted, preview = written_document body in
      if previous.identity <> accepted.identity then mismatch ()
      else (
        match status with
        | "unchanged" ->
            if previous = accepted then published preview Skill_unchanged else mismatch ()
        | ("saved_and_published" | "saved_but_unpublished") when previous = accepted ->
            mismatch ()
        | "saved_and_published" ->
            let* history = decode_history body previous in
            published preview (Skill_saved_published { history; written_revision = accepted.content_revision })
        | "saved_but_unpublished" ->
            let* history = decode_history body previous in
            unpublished preview (Skill_saved_unpublished { history; written_revision = accepted.content_revision })
        | other -> unexpected other)
  | Delete_skill requested ->
      let* expected = reference_of_json requested in
      let* raw = required_object_field body "reference" in
      let* removed = reference_of_json raw in
      if expected <> removed then mismatch ()
      else (
        let* recovery_id = required_nonblank_string body "recovery_id" in
        match status with
        | "deleted_and_published" -> published ~recovery_id None Skill_deleted_published
        | "deleted_but_unpublished" -> unpublished ~recovery_id None Skill_deleted_unpublished
        | other -> unexpected other)

let decode_skill_refresh_receipt json =
  let* _, body = unwrap_v2_or_raw json in
  let* ok = required_bool_field body "ok" in
  let* snapshot_revision = required_string_field body "snapshot_revision" in
  let* publication = required_nonblank_string body "publication" in
  Ok { ok; snapshot_revision; publication }
