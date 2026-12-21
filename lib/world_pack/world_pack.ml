module String_map = Map.Make (String)

let current_format_version = 1

type asset_kind =
  | Asset_constitution_xml
  | Asset_charter_toml
  | Asset_keeper_persona_toml
  | Asset_prompt_markdown
  | Asset_wit_catalog_toml

type bundle_asset = {
  logical_path : string;
  kind : asset_kind;
  sha256 : string;
  content : string;
}

type world_bundle = {
  format_version : int;
  world_id : string;
  title : string;
  bundle_sha256 : string;
  assets : bundle_asset list;
}

let kind_to_string = function
  | Asset_constitution_xml -> "constitution_xml"
  | Asset_charter_toml -> "charter_toml"
  | Asset_keeper_persona_toml -> "keeper_persona_toml"
  | Asset_prompt_markdown -> "prompt_markdown"
  | Asset_wit_catalog_toml -> "wit_catalog_toml"

let kind_of_string = function
  | "constitution_xml" -> Ok Asset_constitution_xml
  | "charter_toml" -> Ok Asset_charter_toml
  | "keeper_persona_toml" -> Ok Asset_keeper_persona_toml
  | "prompt_markdown" -> Ok Asset_prompt_markdown
  | "wit_catalog_toml" -> Ok Asset_wit_catalog_toml
  | other -> Error (Printf.sprintf "unknown asset_kind %S" other)

let validate_logical_path raw =
  let p = String.trim raw in
  if String.length p = 0 then Error "logical_path must not be empty"
  else if p.[0] = '/' then
    Error (Printf.sprintf "logical_path must be relative: %S" p)
  else if
    List.exists
      (fun seg -> String.equal seg "." || String.equal seg "..")
      (String.split_on_char '/' p)
  then Error (Printf.sprintf "logical_path contains dot traversal: %S" p)
  else Ok p

let compute_bundle_sha256 ~format_version ~world_id ~title
    (sorted_assets : bundle_asset list) =
  let buf = Buffer.create 512 in
  Buffer.add_string
    buf
    (Printf.sprintf "v=%d\nworld=%s\ntitle=%s\n" format_version world_id title);
  List.iter
    (fun (a : bundle_asset) ->
      Buffer.add_string
        buf
        (Printf.sprintf
           "%s|%s|%s\n"
           a.logical_path
           (kind_to_string a.kind)
           a.sha256))
    sorted_assets;
  Checkpoint_header.sha256_hex (Buffer.contents buf)

let validate_bundle_shape ~world_id ~title ~has_assets =
  if String.trim world_id = "" then Error "world_id must not be empty"
  else if String.trim title = "" then Error "title must not be empty"
  else if not has_assets then
    Error "world_bundle must contain at least one externalized asset"
  else Ok ()

let add_asset_path seen path =
  if String_map.mem path seen then
    Error (Printf.sprintf "duplicate logical_path %S in world_bundle" path)
  else Ok (String_map.add path () seen)

let export_world_bundle ~world_id ~title ~raw_assets =
  let ( let* ) = Result.bind in
  let world_id = String.trim world_id in
  let title = String.trim title in
  let* () = validate_bundle_shape ~world_id ~title ~has_assets:(raw_assets <> []) in
  let rec build seen acc = function
    | [] -> Ok (List.rev acc)
    | (raw_path, kind, content) :: rest ->
        let* logical_path = validate_logical_path raw_path in
        let* seen = add_asset_path seen logical_path in
        let asset =
          { logical_path; kind; sha256 = Checkpoint_header.sha256_hex content; content }
        in
        build seen (asset :: acc) rest
  in
  match build String_map.empty [] raw_assets with
  | Error _ as err -> err
  | Ok built ->
      let sorted =
        List.sort
          (fun a b -> String.compare a.logical_path b.logical_path)
          built
      in
      let bundle_sha256 =
        compute_bundle_sha256
          ~format_version:current_format_version
          ~world_id
          ~title
          sorted
      in
      Ok
        {
          format_version = current_format_version;
          world_id;
          title;
          bundle_sha256;
          assets = sorted;
          }

let asset_to_yojson (a : bundle_asset) : Yojson.Safe.t =
  `Assoc
    [
      ("logical_path", `String a.logical_path);
      ("kind", `String (kind_to_string a.kind));
      ("sha256", `String a.sha256);
      ("content", `String a.content);
    ]

let bundle_to_yojson (b : world_bundle) : Yojson.Safe.t =
  `Assoc
    [
      ("format_version", `Int b.format_version);
      ("world_id", `String b.world_id);
      ("title", `String b.title);
      ("bundle_sha256", `String b.bundle_sha256);
      ("assets", `List (List.map asset_to_yojson b.assets));
    ]

let encode_bundle_json (b : world_bundle) : string =
  Yojson.Safe.pretty_to_string (bundle_to_yojson b)

let req_str fields k =
  match List.assoc_opt k fields with
  | Some (`String s) -> Ok s
  | Some _ | None -> Error (Printf.sprintf "field %S must be a string" k)

let req_int fields k =
  match List.assoc_opt k fields with
  | Some (`Int n) -> Ok n
  | Some _ | None -> Error (Printf.sprintf "field %S must be an integer" k)

let decode_asset = function
  | `Assoc fields ->
      let ( let* ) = Result.bind in
      let* raw_path = req_str fields "logical_path" in
      let* logical_path = validate_logical_path raw_path in
      let* kind_s = req_str fields "kind" in
      let* kind = kind_of_string kind_s in
      let* sha256 = req_str fields "sha256" in
      let* content = req_str fields "content" in
      let computed = Checkpoint_header.sha256_hex content in
      if not (String.equal computed sha256) then
        Error
          (Printf.sprintf
             "SHA-256 mismatch on asset %S (expected %s, computed %s)"
             logical_path
             sha256
             computed)
      else Ok { logical_path; kind; sha256; content }
  | _ -> Error "bundle asset entry must be a JSON object"

let import_bundle_json raw_json =
  match Yojson.Safe.from_string raw_json with
  | exception Yojson.Json_error msg -> Error ("invalid JSON: " ^ msg)
  | `Assoc fields ->
      let ( let* ) = Result.bind in
      let* format_version = req_int fields "format_version" in
      if format_version <> current_format_version then
        Error
          (Printf.sprintf
             "unsupported world_bundle format_version %d"
             format_version)
      else
        let* world_id = req_str fields "world_id" in
        let* title = req_str fields "title" in
        let* bundle_sha256 = req_str fields "bundle_sha256" in
        let* raw_list =
          match List.assoc_opt "assets" fields with
          | Some (`List xs) -> Ok xs
          | Some _ | None -> Error "field \"assets\" must be a list"
        in
        let* () = validate_bundle_shape ~world_id ~title ~has_assets:(raw_list <> []) in
        let rec parse_all seen acc = function
          | [] -> Ok (List.rev acc)
          | item :: rest ->
              let* a = decode_asset item in
              let* seen = add_asset_path seen a.logical_path in
              parse_all seen (a :: acc) rest
        in
        let* assets = parse_all String_map.empty [] raw_list in
        let sorted =
          List.sort
            (fun a b -> String.compare a.logical_path b.logical_path)
            assets
        in
        let expected_bundle_hash =
          compute_bundle_sha256 ~format_version ~world_id ~title sorted
        in
        if not (String.equal expected_bundle_hash bundle_sha256) then
          Error
            (Printf.sprintf
               "bundle_sha256 integrity failure (expected %s, computed %s)"
               bundle_sha256
               expected_bundle_hash)
        else
          Ok
            {
              format_version;
              world_id;
              title;
              bundle_sha256;
              assets = sorted;
            }
  | _ -> Error "world_bundle root must be a JSON object"

type file_record = {
  rel_path : string;
  byte_size : int;
  sha256 : string;
}

type sync_op =
  | Sync_upload_new of file_record
  | Sync_upload_modified of {
      local : file_record;
      remote_sha256 : string;
    }
  | Sync_retain_identical of string
  | Sync_prune_remote_orphan of string
  | Sync_excluded_sensitive_or_ephemeral of {
      rel_path : string;
      reason : string;
    }

let masc_dirname_lower = String.lowercase_ascii Common.masc_dirname

let has_masc_child_dir target_dirs segments =
  let rec loop = function
    | [] -> false
    | seg :: child :: rest ->
        if String.equal seg masc_dirname_lower && List.mem child target_dirs then
          true
        else loop (child :: rest)
    | [ _ ] -> false
  in
  loop segments

let is_sensitive_dir_segment seg =
  List.mem seg [ "secrets"; "authz"; "oauth"; "credentials"; "install-secrets" ]

let is_dotenv_segment seg =
  String.equal seg ".env" || String.starts_with ~prefix:".env." seg

let exclusion_reason rel_path =
  let raw = String.trim rel_path in
  let normalized =
    String.map
      (fun c -> if Char.equal c '\\' then '/' else c)
      (String.lowercase_ascii raw)
  in
  let raw_segments = String.split_on_char '/' normalized in
  let segments =
    List.filter (fun s -> not (String.equal s "" || String.equal s ".")) raw_segments
  in
  let base =
    match List.rev segments with
    | hd :: _ -> hd
    | [] -> ""
  in
  if
    List.exists is_sensitive_dir_segment segments
    || has_masc_child_dir [ "auth"; "accounts"; "tls" ] segments
    || List.exists is_dotenv_segment segments
    || String.ends_with ~suffix:".key" base
    || String.ends_with ~suffix:".pem" base
    || String.ends_with ~suffix:".p12" base
    || String.ends_with ~suffix:".pfx" base
  then Some "secret credential material stays host-local"
  else if
    String.contains raw '\x00'
    || List.exists
         (fun s -> String.equal s ".." || String.equal s ".worktrees")
         raw_segments
    || String.ends_with ~suffix:".sock" base
    || String.ends_with ~suffix:".vsock" base
    || String.ends_with ~suffix:".lock" base
  then Some "ephemeral runtime socket, lock, or worktree excluded from sync"
  else None

let plan_base_path_sync ~local_files ~remote_files =
  let remote_map =
    List.fold_left
      (fun acc (f : file_record) ->
        match exclusion_reason f.rel_path with
        | Some _ -> acc
        | None -> String_map.add f.rel_path f acc)
      String_map.empty
      remote_files
  in
  let local_seen, forward_ops =
    List.fold_left
      (fun (seen, ops) (lf : file_record) ->
        match exclusion_reason lf.rel_path with
        | Some reason ->
            ( seen,
              Sync_excluded_sensitive_or_ephemeral
                { rel_path = lf.rel_path; reason }
              :: ops )
        | None ->
            let seen = String_map.add lf.rel_path true seen in
            let op =
              match String_map.find_opt lf.rel_path remote_map with
              | None -> Sync_upload_new lf
              | Some rf ->
                  if String.equal lf.sha256 rf.sha256 then
                    Sync_retain_identical lf.rel_path
                  else
                    Sync_upload_modified
                      { local = lf; remote_sha256 = rf.sha256 }
            in
            (seen, op :: ops))
      (String_map.empty, [])
      local_files
  in
  let orphan_ops =
    String_map.bindings remote_map
    |> List.filter_map (fun (path, _rf) ->
         if String_map.mem path local_seen then None
         else Some (Sync_prune_remote_orphan path))
  in
  List.rev forward_ops @ orphan_ops

type locale =
  | Locale_ko
  | Locale_en

type wit_entry = {
  key : string;
  ko : string;
  en : string;
}

type wit_catalog = wit_entry String_map.t

let extract_non_empty_toml_string fields field_name =
  match List.assoc_opt field_name fields with
  | Some (Otoml.TomlString s) when String.length (String.trim s) > 0 ->
      Some (String.trim s)
  | None
  | Some
      ( Otoml.TomlString _
      | Otoml.TomlInteger _
      | Otoml.TomlFloat _
      | Otoml.TomlBoolean _
      | Otoml.TomlOffsetDateTime _
      | Otoml.TomlLocalDateTime _
      | Otoml.TomlLocalDate _
      | Otoml.TomlLocalTime _
      | Otoml.TomlArray _
      | Otoml.TomlTable _
      | Otoml.TomlInlineTable _
      | Otoml.TomlTableArray _ ) ->
      None

let parse_wit_catalog_toml raw_toml =
  match Otoml.Parser.from_string_result raw_toml with
  | Error msg -> Error ("wit_catalog TOML parse error: " ^ msg)
  | Ok (Otoml.TomlTable fields | Otoml.TomlInlineTable fields) ->
      (match List.assoc_opt "entries" fields with
       | Some (Otoml.TomlTable entry_tables | Otoml.TomlInlineTable entry_tables) ->
           let rec collect acc = function
             | [] -> Ok acc
             | (key, (Otoml.TomlTable kv | Otoml.TomlInlineTable kv)) :: rest ->
                 (match
                    ( extract_non_empty_toml_string kv "ko",
                      extract_non_empty_toml_string kv "en" )
                  with
                  | Some ko, Some en ->
                      collect (String_map.add key { key; ko; en } acc) rest
                  | None, (Some _ | None) | Some _, None ->
                      Error
                        (Printf.sprintf
                           "entries.%s must define non-empty ko and en strings"
                           key))
             | ( key,
                 ( Otoml.TomlString _
                 | Otoml.TomlInteger _
                 | Otoml.TomlFloat _
                 | Otoml.TomlBoolean _
                 | Otoml.TomlOffsetDateTime _
                 | Otoml.TomlLocalDateTime _
                 | Otoml.TomlLocalDate _
                 | Otoml.TomlLocalTime _
                 | Otoml.TomlArray _
                 | Otoml.TomlTableArray _ ) )
               :: _ ->
                 Error (Printf.sprintf "entries.%s must be a TOML table" key)
           in
           collect String_map.empty entry_tables
       | None
       | Some
           ( Otoml.TomlString _
           | Otoml.TomlInteger _
           | Otoml.TomlFloat _
           | Otoml.TomlBoolean _
           | Otoml.TomlOffsetDateTime _
           | Otoml.TomlLocalDateTime _
           | Otoml.TomlLocalDate _
           | Otoml.TomlLocalTime _
           | Otoml.TomlArray _
           | Otoml.TomlTableArray _ ) ->
           Error "wit_catalog must contain an [entries] table")
  | Ok
      ( Otoml.TomlString _
      | Otoml.TomlInteger _
      | Otoml.TomlFloat _
      | Otoml.TomlBoolean _
      | Otoml.TomlOffsetDateTime _
      | Otoml.TomlLocalDateTime _
      | Otoml.TomlLocalDate _
      | Otoml.TomlLocalTime _
      | Otoml.TomlArray _
      | Otoml.TomlTableArray _ ) ->
      Error "wit_catalog root must be a TOML table"

let lookup_wit (cat : wit_catalog) ~locale ~key =
  match String_map.find_opt key cat with
  | None -> None
  | Some entry ->
      Some
        (match locale with
         | Locale_ko -> entry.ko
         | Locale_en -> entry.en)

let file_record_to_yojson (f : file_record) : Yojson.Safe.t =
  `Assoc
    [
      ("rel_path", `String f.rel_path);
      ("byte_size", `Int f.byte_size);
      ("sha256", `String f.sha256);
    ]

let sync_op_to_yojson = function
  | Sync_upload_new f ->
      `Assoc
        [ ("op", `String "upload_new"); ("file", file_record_to_yojson f) ]
  | Sync_upload_modified { local; remote_sha256 } ->
      `Assoc
        [
          ("op", `String "upload_modified");
          ("local", file_record_to_yojson local);
          ("remote_sha256", `String remote_sha256);
        ]
  | Sync_retain_identical path ->
      `Assoc
        [ ("op", `String "retain_identical"); ("rel_path", `String path) ]
  | Sync_prune_remote_orphan path ->
      `Assoc
        [ ("op", `String "prune_remote_orphan"); ("rel_path", `String path) ]
  | Sync_excluded_sensitive_or_ephemeral { rel_path; reason } ->
      `Assoc
        [
          ("op", `String "excluded");
          ("rel_path", `String rel_path);
          ("reason", `String reason);
        ]
