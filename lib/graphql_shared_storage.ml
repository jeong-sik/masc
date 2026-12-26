module Schema = Gql_field_error.Schema
module Arg = Schema.Arg
module Storage = Keeper_storage
module Name = Keeper_id.Keeper_name
module Disk = Keeper_disk_pressure
open Result.Syntax

type backend_kind =
  | Backend_local
  | Backend_s3

type volume =
  { snapshot : Disk.disk_snapshot
  ; shares_workspace_disk : bool option
  }

type located_folder =
  { base_path : string
  ; folder : Storage.inspection
  }

let device path =
  match Unix.stat path with
  | stats -> Some stats.Unix.st_dev
  | exception Unix.Unix_error _ -> None
;;

(* A bucket has no local filesystem to measure. Only a local folder still at
   its registered identity is measured: statvfs on whatever sits at an
   unverified path describes some other disk. A failed probe is logged by
   [Disk.probe_directory] and leaves the volume unknown, and so does a
   filesystem that reports no size, which has nothing to fill. The registered
   folder may be a network or cloud mount, so the statvfs and both stats run
   off the request fiber together. *)
let measure { base_path; folder } =
  match folder.backend with
  | Storage.S3_inspection (_ : Storage.s3_target) -> None
  | Storage.Local_inspection when not folder.directory_verified -> None
  | Storage.Local_inspection ->
    Eio_guard.run_in_systhread ~label:"graphql_shared_storage.volume" (fun () ->
      match Disk.probe_directory folder.path with
      | Disk.Probe_error (_ : string) -> None
      | Disk.Snapshot snapshot when snapshot.total_bytes <= 0 -> None
      | Disk.Snapshot snapshot ->
        let shares_workspace_disk =
          match device folder.path, device (Config_dir_resolver.masc_root ~base_path) with
          | Some folder_device, Some workspace_device -> Some (folder_device = workspace_device)
          | None, (Some _ | None) | Some _, None -> None
        in
        Some { snapshot; shares_workspace_disk })
;;

(* One stored for a name that no Keeper can have is shown too, so that the
   operator can revoke it. *)
let stored_grants (folder : Storage.inspection) =
  List.map
    (fun ((g : Storage.grant), identity) -> Name.to_string g.keeper, g.access, identity)
    folder.checked_grants
  @ List.map
      (fun (g : string Storage.granted) -> g.keeper, g.access, Storage.Unverified)
      folder.refused_grants
;;

let make_field ~read =
  let access =
    Schema.enum "SharedStorageAccess"
      ~values:
        [ Schema.enum_value "READ" ~value:Storage.Read
        ; Schema.enum_value "READ_WRITE" ~value:Storage.Read_write
        ]
  in
  let backend_enum =
    Schema.enum "SharedStorageBackend"
      ~values:
        [ Schema.enum_value "LOCAL" ~value:Backend_local
        ; Schema.enum_value "S3" ~value:Backend_s3
        ]
  in
  let s3_provider_out =
    Schema.enum "SharedStorageS3Provider"
      ~values:
        [ Schema.enum_value "CLOUDFLARE_R2" ~value:S3_sigv4.Cloudflare_r2
        ; Schema.enum_value "AWS_S3" ~value:S3_sigv4.Aws_s3
        ; Schema.enum_value "S3_COMPATIBLE" ~value:S3_sigv4.S3_compatible
        ]
  in
  let s3_info =
    Schema.obj "SharedStorageS3Info"
      ~fields:
        [ Schema.field "provider" ~typ:(Schema.non_null s3_provider_out) ~args:[]
            ~resolve:(fun _ (t : Storage.s3_target) -> t.config.provider)
        ; Schema.field "endpoint" ~typ:(Schema.non_null Schema.string) ~args:[]
            ~resolve:(fun _ (t : Storage.s3_target) -> t.config.endpoint)
        ; Schema.field "region" ~typ:(Schema.non_null Schema.string) ~args:[]
            ~resolve:(fun _ (t : Storage.s3_target) -> t.config.region)
        ; Schema.field "bucket" ~typ:(Schema.non_null Schema.string) ~args:[]
            ~resolve:(fun _ (t : Storage.s3_target) -> t.config.bucket)
        ; Schema.field "prefix" ~typ:Schema.string ~args:[]
            ~resolve:(fun _ (t : Storage.s3_target) -> t.config.prefix)
        ; Schema.field "pathStyle" ~typ:(Schema.non_null Schema.bool) ~args:[]
            ~resolve:(fun _ (t : Storage.s3_target) ->
              match t.config.addressing with
              | S3_sigv4.Path_style -> true
              | S3_sigv4.Virtual_hosted -> false)
        ; Schema.field "accessKeyHint" ~typ:(Schema.non_null Schema.string) ~args:[]
            ~resolve:(fun _ (t : Storage.s3_target) -> t.access_key_hint)
        ]
  in
  let identity =
    Schema.enum "SharedStorageIdentity"
      ~values:
        [ Schema.enum_value "CURRENT" ~value:Storage.Current
        ; Schema.enum_value "REPLACED" ~value:Storage.Replaced
        ; Schema.enum_value "UNVERIFIED" ~value:Storage.Unverified
        ]
  in
  let grant =
    Schema.obj "SharedStorageGrant"
      ~fields:
        [ Schema.field "keeperName" ~typ:(Schema.non_null Schema.string) ~args:[]
            ~resolve:(fun _ (keeper_name, _, _) -> keeper_name)
        ; Schema.field "access" ~typ:(Schema.non_null access) ~args:[]
            ~resolve:(fun _ (_, permission, _) -> permission)
        ; Schema.field "identity" ~typ:(Schema.non_null identity) ~args:[]
            ~resolve:(fun _ (_, _, state) -> state)
        ]
  in
  let lane_grant =
    Schema.obj "SharedStorageAddonGrant"
      ~fields:
        [ Schema.field "installationId" ~typ:(Schema.non_null Schema.string) ~args:[]
            ~resolve:(fun _ (g : Storage.lane_grant) -> g.lane.installation_id)
        ; Schema.field "workerRevision" ~typ:(Schema.non_null Schema.string) ~args:[]
            ~resolve:(fun _ (g : Storage.lane_grant) ->
              Agent_core_sha256.to_hex g.lane.worker_revision)
        ; Schema.field "access" ~typ:(Schema.non_null access) ~args:[]
            ~resolve:(fun _ (g : Storage.lane_grant) -> g.permission)
        ]
  in
  let level =
    Schema.enum "SharedStorageVolumeLevel"
      ~values:
        [ Schema.enum_value "ROOMY" ~value:Disk.Roomy
        ; Schema.enum_value "LOW" ~value:Disk.Low
        ; Schema.enum_value "CRITICAL" ~value:Disk.Critical
        ]
  in
  (* Byte counts exceed GraphQL's 32-bit Int, so they travel as decimal
     strings like RuntimeStoreComplete.bytes. *)
  let volume =
    Schema.obj "SharedStorageVolume"
      ~fields:
        [ Schema.field "totalBytes" ~typ:(Schema.non_null Schema.string) ~args:[]
            ~resolve:(fun _ (v : volume) -> Int.to_string v.snapshot.total_bytes)
        ; Schema.field "availableBytes" ~typ:(Schema.non_null Schema.string) ~args:[]
            ~resolve:(fun _ (v : volume) -> Int.to_string v.snapshot.available_bytes)
        ; Schema.field "usedPercent" ~typ:(Schema.non_null Schema.float) ~args:[]
            ~resolve:(fun _ (v : volume) -> v.snapshot.capacity_percent)
        ; Schema.field "level" ~typ:(Schema.non_null level) ~args:[]
            ~resolve:(fun _ (v : volume) -> Disk.space_level v.snapshot)
        ; Schema.field "sharesWorkspaceDisk" ~typ:Schema.bool ~args:[]
            ~doc:"True when the folder and the workspace .masc are on one filesystem, so they draw on one free space. False for different filesystems, which can still share a pool such as an APFS container. Null when either could not be read."
            ~resolve:(fun _ (v : volume) -> v.shares_workspace_disk)
        ]
  in
  let folder =
    Schema.obj "SharedStorageFolder"
      ~fields:
        [ Schema.field "name" ~typ:(Schema.non_null Schema.string) ~args:[]
            ~resolve:(fun _ (o : located_folder) -> o.folder.name)
        ; Schema.field "path" ~typ:(Schema.non_null Schema.string) ~args:[]
            ~resolve:(fun _ (o : located_folder) -> o.folder.path)
        ; Schema.field "backend" ~typ:(Schema.non_null backend_enum) ~args:[]
            ~resolve:(fun _ (o : located_folder) ->
              match o.folder.backend with
              | Storage.Local_inspection -> Backend_local
              | Storage.S3_inspection _ -> Backend_s3)
        ; Schema.field "s3" ~typ:s3_info ~args:[]
            ~resolve:(fun _ (o : located_folder) ->
              match o.folder.backend with
              | Storage.Local_inspection -> None
              | Storage.S3_inspection s3 -> Some s3)
        ; Schema.field "revision" ~typ:(Schema.non_null Schema.string) ~args:[]
            ~resolve:(fun _ (o : located_folder) -> Agent_core_sha256.to_hex o.folder.revision)
        ; Schema.field "directoryVerified" ~typ:(Schema.non_null Schema.bool) ~args:[]
            ~resolve:(fun _ (o : located_folder) -> o.folder.directory_verified)
        ; Schema.field "grants" ~typ:(Schema.non_null (Schema.list (Schema.non_null grant)))
            ~args:[] ~resolve:(fun _ (o : located_folder) -> stored_grants o.folder)
        ; Schema.field "laneGrants" ~typ:(Schema.non_null (Schema.list (Schema.non_null lane_grant)))
            ~args:[] ~resolve:(fun _ (o : located_folder) -> o.folder.lane_grants)
        ; Schema.field "volume" ~typ:volume ~args:[]
            ~doc:"The filesystem holding the folder, as statvfs reports it, measured when this field is read. Null for a bucket, when the directory is not verified, the probe failed or the filesystem reports no size. A folder a cloud app syncs on this computer reports the local disk, not the cloud plan; a network or FUSE mount reports what its filesystem reports."
            ~resolve:(fun _ (o : located_folder) -> measure o)
        ]
  in
  Schema.io_field "sharedStorage"
    ~doc:"Operator-only local folder registrations and saved grants. Checks directory and Keeper identity without listing files or observing cloud sync."
    ~typ:(Schema.non_null (Schema.list (Schema.non_null folder)))
    ~args:[] ~resolve:(fun info () ->
      let* base_path, folders = read info.Schema.ctx in
      Ok (List.map (fun folder -> { base_path; folder }) folders))
;;

type action = Allow_read | Allow_read_write | Revoke
type outcome = Saved | Registration_changed | Keeper_changed | Addon_changed | Directory_unavailable | Unconfirmed

type registration_outcome =
  | Registered
  | Already_registered
  | Preset_unavailable
  | Invalid_registration_name
  | Invalid_subfolder
  | Register_directory_unavailable
  | Register_unconfirmed

type remove_outcome =
  | Removed
  | Remove_registration_changed
  | Remove_unconfirmed

type s3_connect_outcome =
  | S3_connected
  | S3_outcome_already_registered
  | S3_outcome_invalid_name
  | S3_outcome_invalid_config
  | S3_outcome_endpoint_refused
  | S3_outcome_auth_failed
  | S3_outcome_bucket_not_found
  | S3_outcome_connection_failed
  | S3_outcome_unconfirmed

type s3_probe_outcome =
  | S3_probe_reachable
  | S3_probe_not_found
  | S3_probe_not_s3
  | S3_probe_credentials_unavailable
  | S3_probe_endpoint_refused
  | S3_probe_auth_failed
  | S3_probe_bucket_not_found
  | S3_probe_connection_failed

type s3_connect_reply =
  { connect_outcome : s3_connect_outcome
  ; connect_detail : string option
  }

type s3_probe_reply =
  { probe_outcome : s3_probe_outcome
  ; probe_detail : string option
  }

(* The page sends back a revision it read. Text that is no SHA-256 was never the
   revision of anything, so it is a bad argument; only another digest means that
   the folder, the Keeper or the worker changed. *)
let revision_argument name text =
  Agent_core_sha256.of_hex text
  |> Result.map_error (fun error -> name ^ ": " ^ Agent_core_sha256.hex_error_to_string error)
;;

let expected_revision_argument text =
  revision_argument "expectedRevision" text |> Result.map_error Gql_field_error.failed
;;

let parse_action action keeper_name revision =
  let grant access text =
    let* keeper = Name.of_string keeper_name in
    let+ keeper_revision = revision_argument "keeperRevision" text in
    Storage.Grant { keeper; access; keeper_revision }
  in
  match action, revision with
  | Revoke, None -> Ok (Storage.Revoke keeper_name)
  | Revoke, Some _ -> Error "Omit keeperRevision when revoking a saved grant."
  | (Allow_read | Allow_read_write), None -> Error "Select a Keeper before assigning access."
  | Allow_read, Some keeper_revision -> grant Storage.Read keeper_revision
  | Allow_read_write, Some keeper_revision -> grant Storage.Read_write keeper_revision
;;

let outcome = function
  | Ok () -> Ok Saved
  | Error Storage.Registration_changed -> Ok Registration_changed
  | Error Storage.Keeper_changed -> Ok Keeper_changed
  | Error Storage.Folder_unavailable -> Ok Directory_unavailable
  | Error Storage.Change_unconfirmed -> Ok Unconfirmed
  | Error Storage.Denied ->
      Error (Gql_field_error.Forbidden (Storage.error_message Storage.Denied))
  | Error ((Storage.Invalid_name | Invalid_grants | Invalid_config | Registry_unavailable) as error) ->
      Error (Gql_field_error.Failed (Storage.error_message error))
;;

let registration_outcome = function
  | Ok () -> Ok Registered
  | Error Storage.Already_registered -> Ok Already_registered
  | Error Storage.Preset_unavailable -> Ok Preset_unavailable
  | Error Storage.Invalid_subfolder -> Ok Invalid_subfolder
  | Error (Storage.Storage Storage.Invalid_name) -> Ok Invalid_registration_name
  | Error (Storage.Storage Storage.Folder_unavailable) -> Ok Register_directory_unavailable
  | Error (Storage.Storage Storage.Change_unconfirmed) -> Ok Register_unconfirmed
  | Error (Storage.Storage ((Storage.Invalid_grants | Invalid_config | Registry_unavailable | Registration_changed | Keeper_changed | Denied) as error)) ->
      Error (Gql_field_error.Failed (Storage.error_message error))
;;

let remove_outcome = function
  | Ok () -> Ok Removed
  | Error Storage.Registration_changed -> Ok Remove_registration_changed
  | Error Storage.Change_unconfirmed -> Ok Remove_unconfirmed
  | Error ((Storage.Invalid_name | Invalid_grants | Invalid_config | Registry_unavailable | Keeper_changed | Folder_unavailable | Denied) as error) ->
      Error (Gql_field_error.Failed (Storage.error_message error))
;;

let s3_connect_reply = function
  | Ok () -> Ok { connect_outcome = S3_connected; connect_detail = None }
  | Error Storage.S3_already_registered ->
      Ok { connect_outcome = S3_outcome_already_registered; connect_detail = None }
  | Error Storage.S3_invalid_name ->
      Ok { connect_outcome = S3_outcome_invalid_name; connect_detail = None }
  | Error (Storage.S3_invalid_config err) ->
      Ok { connect_outcome = S3_outcome_invalid_config
         ; connect_detail = Some (S3_sigv4.config_error_to_string err)
         }
  | Error (Storage.S3_probe (Keeper_s3_client.Endpoint_refused detail)) ->
      Ok { connect_outcome = S3_outcome_endpoint_refused; connect_detail = Some detail }
  | Error (Storage.S3_probe Keeper_s3_client.Auth_failed) ->
      Ok { connect_outcome = S3_outcome_auth_failed; connect_detail = None }
  | Error (Storage.S3_probe Keeper_s3_client.Bucket_not_found) ->
      Ok { connect_outcome = S3_outcome_bucket_not_found; connect_detail = None }
  | Error (Storage.S3_probe (Keeper_s3_client.Connection_failed detail)) ->
      Ok { connect_outcome = S3_outcome_connection_failed; connect_detail = Some detail }
  | Error (Storage.S3_storage Storage.Change_unconfirmed) ->
      Ok { connect_outcome = S3_outcome_unconfirmed; connect_detail = None }
  | Error (Storage.S3_storage ((Storage.Invalid_name | Invalid_grants | Invalid_config
                               | Registry_unavailable | Registration_changed
                               | Keeper_changed | Folder_unavailable | Denied) as error)) ->
      Error (Gql_field_error.Failed (Storage.error_message error))
;;

let s3_probe_reply = function
  | Ok () -> Ok { probe_outcome = S3_probe_reachable; probe_detail = None }
  | Error Storage.Probe_not_found ->
      Ok { probe_outcome = S3_probe_not_found; probe_detail = None }
  | Error Storage.Probe_not_s3 ->
      Ok { probe_outcome = S3_probe_not_s3; probe_detail = None }
  | Error Storage.Probe_credentials_unavailable ->
      Ok { probe_outcome = S3_probe_credentials_unavailable; probe_detail = None }
  | Error (Storage.Probe_failed (Keeper_s3_client.Endpoint_refused detail)) ->
      Ok { probe_outcome = S3_probe_endpoint_refused; probe_detail = Some detail }
  | Error (Storage.Probe_failed Keeper_s3_client.Auth_failed) ->
      Ok { probe_outcome = S3_probe_auth_failed; probe_detail = None }
  | Error (Storage.Probe_failed Keeper_s3_client.Bucket_not_found) ->
      Ok { probe_outcome = S3_probe_bucket_not_found; probe_detail = None }
  | Error (Storage.Probe_failed (Keeper_s3_client.Connection_failed detail)) ->
      Ok { probe_outcome = S3_probe_connection_failed; probe_detail = Some detail }
  | Error (Storage.Probe_storage ((Storage.Invalid_name | Invalid_grants | Invalid_config
                                  | Registry_unavailable | Change_unconfirmed
                                  | Registration_changed | Keeper_changed
                                  | Folder_unavailable | Denied) as error)) ->
      Error (Gql_field_error.Failed (Storage.error_message error))
;;

type authorized =
  { config : Workspace.config
  ; reads_keeper : string -> bool
  ; actor : string
  }

let truncate_utf8 ~max_bytes s =
  let len = String.length s in
  if len <= max_bytes then s
  else
    let rec back i =
      if i <= 0 then 0
      else if Char.code s.[i] land 0xc0 = 0x80 then back (i - 1)
      else i
    in
    String.sub s 0 (back max_bytes)
;;

let audit_text ?(max_bytes = 80) s =
  s |> String.trim |> Observability_redact.redact_text |> truncate_utf8 ~max_bytes
;;

let record_audit ~config ~actor ~action ~details ~outcome =
  let action = Audit_log.Shared_storage action in
  try
    Audit_log.log_action config ~agent_id:actor ~action ~details ~outcome ()
  with
  | Eio.Cancel.Cancelled _ as exn ->
      let bt = Printexc.get_raw_backtrace () in
      Printexc.raise_with_backtrace exn bt
  | exn ->
      Log.Misc.warn "shared storage audit write failed action=%s actor=%s: %s"
        (Audit_log.action_to_string action) actor (Printexc.to_string exn)
;;

let grant_action_name = function
  | Allow_read -> "allow_read"
  | Allow_read_write -> "allow_read_write"
  | Revoke -> "revoke"
;;

let grant_outcome_audit = function
  | Ok Saved -> "saved", Audit_log.Success
  | Ok Registration_changed -> "registration_changed", Audit_log.Failure "registration_changed"
  | Ok Keeper_changed -> "keeper_changed", Audit_log.Failure "keeper_changed"
  | Ok Addon_changed -> "addon_changed", Audit_log.Failure "addon_changed"
  | Ok Directory_unavailable -> "directory_unavailable", Audit_log.Failure "directory_unavailable"
  | Ok Unconfirmed -> "unconfirmed", Audit_log.Failure "unconfirmed"
  | Error err -> "error", Audit_log.Failure (audit_text (Gql_field_error.message_of_field_error err))
;;

let registration_outcome_audit = function
  | Ok Registered -> "registered", Audit_log.Success
  | Ok Already_registered -> "already_registered", Audit_log.Failure "already_registered"
  | Ok Preset_unavailable -> "preset_unavailable", Audit_log.Failure "preset_unavailable"
  | Ok Invalid_registration_name -> "invalid_name", Audit_log.Failure "invalid_name"
  | Ok Invalid_subfolder -> "invalid_subfolder", Audit_log.Failure "invalid_subfolder"
  | Ok Register_directory_unavailable ->
      "directory_unavailable", Audit_log.Failure "directory_unavailable"
  | Ok Register_unconfirmed -> "unconfirmed", Audit_log.Failure "unconfirmed"
  | Error err -> "error", Audit_log.Failure (audit_text (Gql_field_error.message_of_field_error err))
;;

let remove_outcome_audit = function
  | Ok Removed -> "removed", Audit_log.Success
  | Ok Remove_registration_changed ->
      "registration_changed", Audit_log.Failure "registration_changed"
  | Ok Remove_unconfirmed -> "unconfirmed", Audit_log.Failure "unconfirmed"
  | Error err -> "error", Audit_log.Failure (audit_text (Gql_field_error.message_of_field_error err))
;;

let s3_connect_outcome_audit = function
  | Ok { connect_outcome = S3_connected; _ } -> "connected", Audit_log.Success
  | Ok { connect_outcome = S3_outcome_already_registered; _ } ->
      "already_registered", Audit_log.Failure "already_registered"
  | Ok { connect_outcome = S3_outcome_invalid_name; _ } ->
      "invalid_name", Audit_log.Failure "invalid_name"
  | Ok { connect_outcome = S3_outcome_invalid_config; _ } ->
      "invalid_config", Audit_log.Failure "invalid_config"
  | Ok { connect_outcome = S3_outcome_endpoint_refused; _ } ->
      "endpoint_refused", Audit_log.Failure "endpoint_refused"
  | Ok { connect_outcome = S3_outcome_auth_failed; _ } ->
      "auth_failed", Audit_log.Failure "auth_failed"
  | Ok { connect_outcome = S3_outcome_bucket_not_found; _ } ->
      "bucket_not_found", Audit_log.Failure "bucket_not_found"
  | Ok { connect_outcome = S3_outcome_connection_failed; _ } ->
      "connection_failed", Audit_log.Failure "connection_failed"
  | Ok { connect_outcome = S3_outcome_unconfirmed; _ } ->
      "unconfirmed", Audit_log.Failure "unconfirmed"
  | Error err -> "error", Audit_log.Failure (audit_text (Gql_field_error.message_of_field_error err))
;;

let s3_probe_outcome_audit = function
  | Ok { probe_outcome = S3_probe_reachable; _ } -> "reachable", Audit_log.Success
  | Ok { probe_outcome = S3_probe_not_found; _ } -> "not_found", Audit_log.Failure "not_found"
  | Ok { probe_outcome = S3_probe_not_s3; _ } -> "not_s3", Audit_log.Failure "not_s3"
  | Ok { probe_outcome = S3_probe_credentials_unavailable; _ } ->
      "credentials_unavailable", Audit_log.Failure "credentials_unavailable"
  | Ok { probe_outcome = S3_probe_endpoint_refused; _ } ->
      "endpoint_refused", Audit_log.Failure "endpoint_refused"
  | Ok { probe_outcome = S3_probe_auth_failed; _ } ->
      "auth_failed", Audit_log.Failure "auth_failed"
  | Ok { probe_outcome = S3_probe_bucket_not_found; _ } ->
      "bucket_not_found", Audit_log.Failure "bucket_not_found"
  | Ok { probe_outcome = S3_probe_connection_failed; _ } ->
      "connection_failed", Audit_log.Failure "connection_failed"
  | Error err -> "error", Audit_log.Failure (audit_text (Gql_field_error.message_of_field_error err))
;;

(* Short-TTL cache for [sharedStoragePresets] so repeated Settings -> Storage
   opens do not repeatedly stat iCloud / CloudStorage / external mount trees.
   Keyed by [(base_path, HOME, XDG_DATA_HOME)] and invalidated immediately by
   registration/removal mutations. Only [Ok] snapshots are cached. *)
let presets_cache_ttl_s = 10.0
let presets_cache_max_entries = 32
let presets_cache_mu = Stdlib.Mutex.create ()
let presets_cache_gen = ref 0
let presets_cache :
  (string * string option * string option, float * Storage.preset list) Hashtbl.t =
  Hashtbl.create 8

let presets_cache_key ~base_path =
  ( base_path
  , Sys.getenv_opt "HOME"
  , Sys.getenv_opt "XDG_DATA_HOME" )
;;

let cached_presets ~base_path =
  let key = presets_cache_key ~base_path in
  let now = Time_compat.now () in
  let hit, gen =
    Stdlib.Mutex.protect presets_cache_mu (fun () ->
      let current_gen = !presets_cache_gen in
      let found =
        match Hashtbl.find_opt presets_cache key with
        | Some (expires_at, items) when expires_at > now -> Some items
        | Some _ ->
            Hashtbl.remove presets_cache key;
            None
        | None -> None
      in
      found, current_gen)
  in
  match hit with
  | Some items -> Ok items
  | None ->
      (match Storage.presets ~base_path () with
       | Error _ as err -> err
       | Ok items ->
           let now_after = Time_compat.now () in
           Stdlib.Mutex.protect presets_cache_mu (fun () ->
             if !presets_cache_gen = gen then (
               if Hashtbl.length presets_cache >= presets_cache_max_entries then
                 Hashtbl.clear presets_cache;
               Hashtbl.replace presets_cache key (now_after +. presets_cache_ttl_s, items)));
           Ok items)
;;

let invalidate_presets_cache ~base_path =
  Stdlib.Mutex.protect presets_cache_mu (fun () ->
    incr presets_cache_gen;
    let matching =
      Hashtbl.fold
        (fun ((bp, _, _) as k) _ acc -> if String.equal bp base_path then k :: acc else acc)
        presets_cache []
    in
    List.iter (Hashtbl.remove presets_cache) matching)
;;

type directory_listing_reply =
  { listing_storage : string
  ; listing_directory : string list
  ; listing_directories : string list
  ; listing_files : (string * int) list
  ; listing_unavailable : string list
  }

type file_read_reply =
  { file_storage : string
  ; file_directory : string list
  ; file_name : string
  ; file_bytes : int
  ; file_sha256 : string
  ; file_binary : bool
  ; file_content : string option
  }

let max_inline_preview_bytes = 524_288

let validate_directory = function
  | None -> Ok []
  | Some segments ->
      if List.length segments > 32 then Error "Shared storage directory nesting is too deep."
      else if List.for_all Keeper_host_exchange.valid_component segments then Ok segments
      else Error "Invalid shared storage directory component."
;;

let browse_error_message ~preview_limit = function
  | Keeper_host_exchange.Storage_error Storage.Denied ->
      "Keeper does not hold current read access to this shared storage."
  | Keeper_host_exchange.Too_large ->
      Printf.sprintf "File is too large for inline preview (limit %d bytes)." preview_limit
  | (Keeper_host_exchange.Invalid_name | Unavailable | Unsupported_file | Different_file
    | Publication_incomplete | Publication_uncertain
    | Storage_error (Invalid_name | Invalid_grants | Invalid_config | Registry_unavailable
                    | Change_unconfirmed | Registration_changed | Keeper_changed
                    | Folder_unavailable)) as err ->
      Keeper_host_exchange.error_message err
;;

let make_grant_fields ~authorize =
  let keeper_authority ctx ~parent ~field =
    let* auth = authorize ctx ~parent ~field in
    Ok (auth.config, auth.reads_keeper, auth.actor)
  in
  let candidate =
    Schema.obj "SharedStorageCandidate"
      ~fields:
        [ Schema.field "keeperName" ~typ:(Schema.non_null Schema.string) ~args:[]
            ~resolve:(fun _ (name, _) -> Name.to_string name)
        ; Schema.field "keeperRevision" ~typ:(Schema.non_null Schema.string) ~args:[]
            ~resolve:(fun _ (_, revision) -> Agent_core_sha256.to_hex revision)
        ]
  in
  let candidates =
    let field = "sharedStorageCandidates" in
    Schema.io_field field
      ~doc:"Readable operator Keepers with persisted identities whose profiles permit file transfer."
      ~typ:(Schema.non_null (Schema.list (Schema.non_null candidate))) ~args:[]
      ~resolve:(fun info () ->
        let* config, reads_keeper, _actor = keeper_authority info.Schema.ctx ~parent:"Query" ~field in
        Storage.candidates ~base_path:config.Workspace.base_path ~reads_keeper
        |> Result.map_error (fun e -> Gql_field_error.Failed (Storage.error_message e)))
  in
  let addon =
    Schema.obj "SharedStorageAddon"
      ~fields:
        [ Schema.field "installationId" ~typ:(Schema.non_null Schema.string) ~args:[]
            ~resolve:(fun _ (lane : Storage.lane) -> lane.installation_id)
        ; Schema.field "workerRevision" ~typ:(Schema.non_null Schema.string) ~args:[]
            ~resolve:(fun _ (lane : Storage.lane) ->
              Agent_core_sha256.to_hex lane.worker_revision)
        ]
  in
  let addons =
    let field = "sharedStorageAddons" in
    Schema.io_field field
      ~doc:"Running operator-only Lane installations that declared shared storage."
      ~typ:(Schema.non_null (Schema.list (Schema.non_null addon))) ~args:[]
      ~resolve:(fun info () ->
        let* auth = authorize info.Schema.ctx ~parent:"Query" ~field in
        Ok (Lane_addon_inventory.storage_installations ~config:auth.config))
  in
  let provider =
    Schema.enum "SharedStorageProvider"
      ~values:
        [ Schema.enum_value "LOCAL" ~value:Storage.Local
        ; Schema.enum_value "ICLOUD" ~value:Storage.Icloud
        ; Schema.enum_value "DROPBOX" ~value:Storage.Dropbox
        ; Schema.enum_value "GOOGLE_DRIVE" ~value:Storage.Google_drive
        ; Schema.enum_value "ONEDRIVE" ~value:Storage.Onedrive
        ; Schema.enum_value "EXTERNAL_DRIVE" ~value:Storage.External_drive
        ]
  in
  let preset =
    Schema.obj "SharedStoragePreset"
      ~fields:
        [ Schema.field "id" ~typ:(Schema.non_null Schema.string) ~args:[]
            ~resolve:(fun _ (p : Storage.preset) -> p.id)
        ; Schema.field "provider" ~typ:(Schema.non_null provider) ~args:[]
            ~resolve:(fun _ (p : Storage.preset) -> p.provider)
        ; Schema.field "accountLabel" ~typ:Schema.string ~args:[]
            ~resolve:(fun _ (p : Storage.preset) -> p.account_label)
        ; Schema.field "defaultName" ~typ:(Schema.non_null Schema.string) ~args:[]
            ~resolve:(fun _ (p : Storage.preset) -> p.default_name)
        ; Schema.field "targetPath" ~typ:(Schema.non_null Schema.string) ~args:[]
            ~resolve:(fun _ (p : Storage.preset) -> p.target_path)
        ; Schema.field "directoryExists" ~typ:(Schema.non_null Schema.bool) ~args:[]
            ~resolve:(fun _ (p : Storage.preset) -> p.directory_exists)
        ; Schema.field "registeredName" ~typ:Schema.string ~args:[]
            ~resolve:(fun _ (p : Storage.preset) -> p.registered_name)
        ; Schema.field "defaultNameTaken" ~typ:(Schema.non_null Schema.bool) ~args:[]
            ~resolve:(fun _ (p : Storage.preset) -> p.default_name_taken)
        ]
  in
  let presets =
    let field = "sharedStoragePresets" in
    Schema.io_field field
      ~doc:"Server-discovered operator-owned local and cloud-sync preset locations eligible for one-touch registration."
      ~typ:(Schema.non_null (Schema.list (Schema.non_null preset))) ~args:[]
      ~resolve:(fun info () ->
        let* auth = authorize info.Schema.ctx ~parent:"Query" ~field in
        cached_presets ~base_path:auth.config.Workspace.base_path
        |> Result.map_error (fun e -> Gql_field_error.Failed (Storage.error_message e)))
  in
  let file_entry =
    Schema.obj "SharedStorageFileEntry"
      ~fields:
        [ Schema.field "name" ~typ:(Schema.non_null Schema.string) ~args:[]
            ~resolve:(fun _ (name, _) -> name)
        ; Schema.field "bytes" ~typ:(Schema.non_null Schema.int) ~args:[]
            ~resolve:(fun _ (_, bytes) -> bytes)
        ]
  in
  let directory_listing =
    Schema.obj "SharedStorageDirectoryListing"
      ~fields:
        [ Schema.field "storage" ~typ:(Schema.non_null Schema.string) ~args:[]
            ~resolve:(fun _ (r : directory_listing_reply) -> r.listing_storage)
        ; Schema.field "directory"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string))) ~args:[]
            ~resolve:(fun _ (r : directory_listing_reply) -> r.listing_directory)
        ; Schema.field "directories"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string))) ~args:[]
            ~resolve:(fun _ (r : directory_listing_reply) -> r.listing_directories)
        ; Schema.field "files"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null file_entry))) ~args:[]
            ~resolve:(fun _ (r : directory_listing_reply) -> r.listing_files)
        ; Schema.field "unavailable"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string))) ~args:[]
            ~resolve:(fun _ (r : directory_listing_reply) -> r.listing_unavailable)
        ]
  in
  let file_read_obj =
    Schema.obj "SharedStorageFileRead"
      ~fields:
        [ Schema.field "storage" ~typ:(Schema.non_null Schema.string) ~args:[]
            ~resolve:(fun _ (r : file_read_reply) -> r.file_storage)
        ; Schema.field "directory"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string))) ~args:[]
            ~resolve:(fun _ (r : file_read_reply) -> r.file_directory)
        ; Schema.field "name" ~typ:(Schema.non_null Schema.string) ~args:[]
            ~resolve:(fun _ (r : file_read_reply) -> r.file_name)
        ; Schema.field "bytes" ~typ:(Schema.non_null Schema.int) ~args:[]
            ~resolve:(fun _ (r : file_read_reply) -> r.file_bytes)
        ; Schema.field "sha256" ~typ:(Schema.non_null Schema.string) ~args:[]
            ~resolve:(fun _ (r : file_read_reply) -> r.file_sha256)
        ; Schema.field "binary" ~typ:(Schema.non_null Schema.bool) ~args:[]
            ~resolve:(fun _ (r : file_read_reply) -> r.file_binary)
        ; Schema.field "content" ~typ:Schema.string ~args:[]
            ~resolve:(fun _ (r : file_read_reply) -> r.file_content)
        ]
  in
  let entries_field =
    let field = "sharedStorageEntries" in
    Schema.io_field field
      ~doc:"List files and subdirectories of one shared storage currently granted to a readable Keeper."
      ~typ:(Schema.non_null directory_listing)
      ~args:Arg.[ arg "directory" ~typ:(list (non_null string))
                ; arg "keeperName" ~typ:(non_null string)
                ; arg "storage" ~typ:(non_null string) ]
      ~resolve:(fun info () raw_directory keeper_name storage ->
        let* config, reads_keeper, actor = keeper_authority info.Schema.ctx ~parent:"Query" ~field in
        let* keeper = Name.of_string keeper_name |> Result.map_error Gql_field_error.failed in
        let* () =
          if reads_keeper keeper_name then Ok ()
          else Error (Graphql_keeper_access.refused Keeper_access.Denied_access)
        in
        let* () =
          Storage.validate_name storage
          |> Result.map_error (fun e -> Gql_field_error.Failed (Storage.error_message e))
        in
        let* directory = validate_directory raw_directory |> Result.map_error Gql_field_error.failed in
        let base_path = config.Workspace.base_path in
        let uid = Storage.current_uid ~base_path keeper in
        let max_bytes = Env_config_keeper.KeeperPeerArtifact.max_bytes () in
        let result =
          let* folder =
            Keeper_host_exchange.select ~base_path ~keeper:keeper_name ~uid
              ~access:Storage.Read (Keeper_host_exchange.Shared { storage; directory })
          in
          Keeper_host_exchange.incoming folder ~max_bytes
        in
        match result with
        | Error err ->
            (match err with
             | Keeper_host_exchange.Storage_error Storage.Denied ->
                 record_audit ~config ~actor ~action:Audit_log.Transfer
                   ~details:(`Assoc
                     [ "storage", `String (audit_text storage)
                     ; "directory", `String (audit_text (String.concat "/" directory))
                     ; "direction", `String "operator_list"
                     ; "keeper_name", `String (audit_text keeper_name)
                     ])
                   ~outcome:(Audit_log.Failure "not_allowed")
             | Keeper_host_exchange.Storage_error
                 (Invalid_name | Invalid_grants | Invalid_config | Registry_unavailable
                 | Change_unconfirmed | Registration_changed | Keeper_changed | Folder_unavailable)
             | Invalid_name | Unavailable | Unsupported_file | Too_large | Different_file
             | Publication_incomplete | Publication_uncertain -> ());
            Error (Gql_field_error.Failed (browse_error_message ~preview_limit:max_bytes err))
        | Ok listing ->
            Ok
              { listing_storage = storage
              ; listing_directory = directory
              ; listing_directories = List.sort String.compare listing.directories
              ; listing_files =
                  List.sort (fun (a, _) (b, _) -> String.compare a b) listing.files
              ; listing_unavailable = List.sort String.compare listing.unavailable
              })
  in
  let file_field =
    let field = "sharedStorageFile" in
    Schema.io_field field
      ~doc:"Read a bounded inline preview of one file inside a shared storage currently granted to a readable Keeper."
      ~typ:(Schema.non_null file_read_obj)
      ~args:Arg.[ arg "directory" ~typ:(list (non_null string))
                ; arg "keeperName" ~typ:(non_null string)
                ; arg "name" ~typ:(non_null string)
                ; arg "storage" ~typ:(non_null string) ]
      ~resolve:(fun info () raw_directory keeper_name name storage ->
        let* config, reads_keeper, actor = keeper_authority info.Schema.ctx ~parent:"Query" ~field in
        let* keeper = Name.of_string keeper_name |> Result.map_error Gql_field_error.failed in
        let* () =
          if reads_keeper keeper_name then Ok ()
          else Error (Graphql_keeper_access.refused Keeper_access.Denied_access)
        in
        let* () =
          Storage.validate_name storage
          |> Result.map_error (fun e -> Gql_field_error.Failed (Storage.error_message e))
        in
        let* directory = validate_directory raw_directory |> Result.map_error Gql_field_error.failed in
        let* () =
          if Keeper_host_exchange.valid_leaf name then Ok ()
          else Error (Gql_field_error.Failed "Invalid shared storage file name.")
        in
        let base_path = config.Workspace.base_path in
        let uid = Storage.current_uid ~base_path keeper in
        let preview_limit =
          Int.min (Env_config_keeper.KeeperPeerArtifact.max_bytes ()) max_inline_preview_bytes
        in
        let dir_label = audit_text (String.concat "/" directory) in
        let result =
          let* folder =
            Keeper_host_exchange.select ~base_path ~keeper:keeper_name ~uid
              ~access:Storage.Read (Keeper_host_exchange.Shared { storage; directory })
          in
          Keeper_host_exchange.receive folder ~name ~max_bytes:preview_limit
        in
        match result with
        | Error err ->
            let code = Keeper_host_exchange.error_code err in
            record_audit ~config ~actor ~action:Audit_log.Transfer
              ~details:(`Assoc
                [ "storage", `String (audit_text storage)
                ; "directory", `String dir_label
                ; "direction", `String "operator_preview"
                ; "keeper_name", `String (audit_text keeper_name)
                ; "name", `String (audit_text name)
                ])
              ~outcome:(Audit_log.Failure code);
            Error (Gql_field_error.Failed (browse_error_message ~preview_limit err))
        | Ok content ->
            let bytes = String.length content in
            let sha256 = Agent_core_sha256.hex content in
            let binary = String.contains content '\000' || not (String.is_valid_utf_8 content) in
            record_audit ~config ~actor ~action:Audit_log.Transfer
              ~details:(`Assoc
                [ "storage", `String (audit_text storage)
                ; "directory", `String dir_label
                ; "direction", `String "operator_preview"
                ; "keeper_name", `String (audit_text keeper_name)
                ; "name", `String (audit_text name)
                ; "bytes", `Int bytes
                ; "sha256", `String sha256
                ; "binary", `Bool binary
                ])
              ~outcome:Audit_log.Success;
            Ok
              { file_storage = storage
              ; file_directory = directory
              ; file_name = name
              ; file_bytes = bytes
              ; file_sha256 = sha256
              ; file_binary = binary
              ; file_content = if binary then None else Some content
              })
  in
  let action =
    Arg.enum "SharedStorageGrantAction"
      ~values:
        [ Schema.enum_value "ALLOW_READ" ~value:Allow_read
        ; Schema.enum_value "ALLOW_READ_WRITE" ~value:Allow_read_write
        ; Schema.enum_value "REVOKE" ~value:Revoke
        ]
  in
  let status =
    Schema.enum "SharedStorageGrantOutcome"
      ~values:
        [ Schema.enum_value "SAVED" ~value:Saved
        ; Schema.enum_value "REGISTRATION_CHANGED" ~value:Registration_changed
        ; Schema.enum_value "KEEPER_CHANGED" ~value:Keeper_changed
        ; Schema.enum_value "ADDON_CHANGED" ~value:Addon_changed
        ; Schema.enum_value "DIRECTORY_UNAVAILABLE" ~value:Directory_unavailable
        ; Schema.enum_value "UNCONFIRMED" ~value:Unconfirmed
        ]
  in
  let change =
    let field = "changeSharedStorageGrant" in
    Schema.io_field field
      ~doc:"Change one grant on the observed registration. No path can be supplied. Granting requires the selected Keeper's revision."
      ~typ:(Schema.non_null status)
      ~args:Arg.[ arg "storage" ~typ:(non_null string)
                ; arg "expectedRevision" ~typ:(non_null string)
                ; arg "keeperName" ~typ:(non_null string)
                ; arg "action" ~typ:(non_null action)
                ; arg "keeperRevision" ~typ:string ]
      ~resolve:(fun info () name expected_revision raw action keeper_revision ->
        let* config, reads_keeper, actor = keeper_authority info.Schema.ctx ~parent:"Mutation" ~field in
        let reply =
          let* expected_revision = expected_revision_argument expected_revision in
          let* change =
            parse_action action raw keeper_revision |> Result.map_error Gql_field_error.failed in
          Storage.change_grant ~base_path:config.Workspace.base_path
            ~name ~expected_revision ~reads_keeper change
          |> outcome
        in
        let result_str, audit_outcome = grant_outcome_audit reply in
        record_audit ~config ~actor ~action:Audit_log.Grant
          ~details:(`Assoc
            [ "storage", `String (audit_text name)
            ; "target_kind", `String "keeper"
            ; "keeper_name", `String (audit_text raw)
            ; "grant_action", `String (grant_action_name action)
            ; "result", `String result_str
            ])
          ~outcome:audit_outcome;
        reply)
  in
  let change_addon =
    let field = "changeSharedStorageAddonGrant" in
    Schema.io_field field
      ~doc:"Change one Lane grant. A new grant requires the current worker revision. Revocation also works after uninstall."
      ~typ:(Schema.non_null status)
      ~args:Arg.[ arg "storage" ~typ:(non_null string)
                ; arg "expectedRevision" ~typ:(non_null string)
                ; arg "installationId" ~typ:(non_null string)
                ; arg "action" ~typ:(non_null action)
                ; arg "workerRevision" ~typ:string ]
      ~resolve:(fun info () name expected_revision installation_id action worker_revision ->
        let* auth = authorize info.Schema.ctx ~parent:"Mutation" ~field in
        let config = auth.config in
        let reply =
          let* expected_revision = expected_revision_argument expected_revision in
          let apply edit =
            Storage.change_lane ~base_path:config.Workspace.base_path ~name ~expected_revision edit |> outcome
          in
          match action, worker_revision with
          | Revoke, None -> apply (Revoke_lane installation_id)
          | Revoke, Some _ ->
              Error (Gql_field_error.Failed "Omit workerRevision when revoking a saved grant.")
          | (Allow_read | Allow_read_write), None ->
              Error (Gql_field_error.Failed "Select a running installation before assigning access.")
          | (Allow_read | Allow_read_write), Some worker_revision ->
              let* worker_revision =
                revision_argument "workerRevision" worker_revision
                |> Result.map_error Gql_field_error.failed in
              let lane = Storage.{installation_id; worker_revision} in
              if List.mem lane (Lane_addon_inventory.storage_installations ~config) then
                let permission = if action = Allow_read then Storage.Read else Storage.Read_write in
                apply (Allow_lane {lane; permission})
              else Ok Addon_changed
        in
        let result_str, audit_outcome = grant_outcome_audit reply in
        record_audit ~config ~actor:auth.actor ~action:Audit_log.Grant
          ~details:(`Assoc
            [ "storage", `String (audit_text name)
            ; "target_kind", `String "addon"
            ; "installation_id", `String (audit_text installation_id)
            ; "grant_action", `String (grant_action_name action)
            ; "result", `String result_str
            ])
          ~outcome:audit_outcome;
        reply)
  in
  let registration_status =
    Schema.enum "SharedStorageRegistrationOutcome"
      ~values:
        [ Schema.enum_value "REGISTERED" ~value:Registered
        ; Schema.enum_value "ALREADY_REGISTERED" ~value:Already_registered
        ; Schema.enum_value "PRESET_UNAVAILABLE" ~value:Preset_unavailable
        ; Schema.enum_value "INVALID_NAME" ~value:Invalid_registration_name
        ; Schema.enum_value "INVALID_SUBFOLDER" ~value:Invalid_subfolder
        ; Schema.enum_value "DIRECTORY_UNAVAILABLE" ~value:Register_directory_unavailable
        ; Schema.enum_value "UNCONFIRMED" ~value:Register_unconfirmed
        ]
  in
  let remove_status =
    Schema.enum "SharedStorageRemoveOutcome"
      ~values:
        [ Schema.enum_value "REMOVED" ~value:Removed
        ; Schema.enum_value "REGISTRATION_CHANGED" ~value:Remove_registration_changed
        ; Schema.enum_value "UNCONFIRMED" ~value:Remove_unconfirmed
        ]
  in
  let register_preset =
    let field = "registerSharedStoragePreset" in
    Schema.io_field field
      ~doc:"Create (if needed) and register a server-approved preset folder or one verified subfolder inside it as an unassigned shared folder. Never accepts arbitrary host paths or overwrites an existing registration."
      ~typ:(Schema.non_null registration_status)
      ~args:Arg.[ arg "presetId" ~typ:(non_null string)
                ; arg "name" ~typ:string
                ; arg "subfolder" ~typ:string ]
      ~resolve:(fun info () preset_id name subfolder ->
        let* auth = authorize info.Schema.ctx ~parent:"Mutation" ~field in
        let reply =
          Storage.register_preset ?name ?subfolder
            ~base_path:auth.config.Workspace.base_path ~preset_id ()
          |> registration_outcome
        in
        invalidate_presets_cache ~base_path:auth.config.Workspace.base_path;
        let result_str, audit_outcome = registration_outcome_audit reply in
        let storage_label =
          match name, reply with
          | Some custom, _ -> audit_text custom
          | None, Ok Registered ->
              (match Storage.presets ~base_path:auth.config.Workspace.base_path () with
               | Ok presets ->
                   List.find_map
                     (fun (p : Storage.preset) ->
                        if String.equal p.id preset_id
                        then Some (Option.value p.registered_name ~default:p.default_name)
                        else None)
                     presets
                   |> Option.map audit_text
                   |> Option.value ~default:(audit_text preset_id)
               | Error _ -> audit_text preset_id)
          | None, (Ok (Already_registered | Preset_unavailable | Invalid_registration_name
                      | Invalid_subfolder | Register_directory_unavailable | Register_unconfirmed)
                  | Error _) ->
              audit_text preset_id
        in
        let fields =
          [ "backend", `String "local"
          ; "preset_id", `String (audit_text preset_id)
          ; "storage", `String storage_label
          ; "result", `String result_str
          ]
          @ (match subfolder with
             | Some s when reply <> Ok Invalid_subfolder -> [ "subfolder", `String (audit_text s) ]
             | Some _ | None -> [])
        in
        record_audit ~config:auth.config ~actor:auth.actor ~action:Audit_log.Register
          ~details:(`Assoc fields) ~outcome:audit_outcome;
        reply)
  in
  let remove_folder =
    let field = "removeSharedStorage" in
    Schema.io_field field
      ~doc:"Remove a registered shared folder declaration after verifying its observed revision. Leaves host files untouched and works even when the folder is offline."
      ~typ:(Schema.non_null remove_status)
      ~args:Arg.[ arg "storage" ~typ:(non_null string)
                ; arg "expectedRevision" ~typ:(non_null string) ]
      ~resolve:(fun info () name expected_revision ->
        let* auth = authorize info.Schema.ctx ~parent:"Mutation" ~field in
        let reply =
          let* expected_revision = expected_revision_argument expected_revision in
          Storage.remove_checked ~base_path:auth.config.Workspace.base_path
            ~name ~expected_revision
          |> remove_outcome
        in
        invalidate_presets_cache ~base_path:auth.config.Workspace.base_path;
        let result_str, audit_outcome = remove_outcome_audit reply in
        record_audit ~config:auth.config ~actor:auth.actor ~action:Audit_log.Remove
          ~details:(`Assoc [ "storage", `String (audit_text name); "result", `String result_str ])
          ~outcome:audit_outcome;
        reply)
  in
  let s3_provider_arg =
    Arg.enum "SharedStorageS3Provider"
      ~values:
        [ Schema.enum_value "CLOUDFLARE_R2" ~value:S3_sigv4.Cloudflare_r2
        ; Schema.enum_value "AWS_S3" ~value:S3_sigv4.Aws_s3
        ; Schema.enum_value "S3_COMPATIBLE" ~value:S3_sigv4.S3_compatible
        ]
  in
  let s3_connect_outcome_enum =
    Schema.enum "SharedStorageS3ConnectOutcome"
      ~values:
        [ Schema.enum_value "CONNECTED" ~value:S3_connected
        ; Schema.enum_value "ALREADY_REGISTERED" ~value:S3_outcome_already_registered
        ; Schema.enum_value "INVALID_NAME" ~value:S3_outcome_invalid_name
        ; Schema.enum_value "INVALID_CONFIG" ~value:S3_outcome_invalid_config
        ; Schema.enum_value "ENDPOINT_REFUSED" ~value:S3_outcome_endpoint_refused
        ; Schema.enum_value "AUTH_FAILED" ~value:S3_outcome_auth_failed
        ; Schema.enum_value "BUCKET_NOT_FOUND" ~value:S3_outcome_bucket_not_found
        ; Schema.enum_value "CONNECTION_FAILED" ~value:S3_outcome_connection_failed
        ; Schema.enum_value "UNCONFIRMED" ~value:S3_outcome_unconfirmed
        ]
  in
  let s3_connect_result_obj =
    Schema.obj "SharedStorageS3ConnectResult"
      ~fields:
        [ Schema.field "outcome" ~typ:(Schema.non_null s3_connect_outcome_enum) ~args:[]
            ~resolve:(fun _ (r : s3_connect_reply) -> r.connect_outcome)
        ; Schema.field "detail" ~typ:Schema.string ~args:[]
            ~resolve:(fun _ (r : s3_connect_reply) -> r.connect_detail)
        ]
  in
  let s3_probe_outcome_enum =
    Schema.enum "SharedStorageS3ProbeOutcome"
      ~values:
        [ Schema.enum_value "REACHABLE" ~value:S3_probe_reachable
        ; Schema.enum_value "NOT_FOUND" ~value:S3_probe_not_found
        ; Schema.enum_value "NOT_S3" ~value:S3_probe_not_s3
        ; Schema.enum_value "CREDENTIALS_UNAVAILABLE" ~value:S3_probe_credentials_unavailable
        ; Schema.enum_value "ENDPOINT_REFUSED" ~value:S3_probe_endpoint_refused
        ; Schema.enum_value "AUTH_FAILED" ~value:S3_probe_auth_failed
        ; Schema.enum_value "BUCKET_NOT_FOUND" ~value:S3_probe_bucket_not_found
        ; Schema.enum_value "CONNECTION_FAILED" ~value:S3_probe_connection_failed
        ]
  in
  let s3_probe_result_obj =
    Schema.obj "SharedStorageS3ProbeResult"
      ~fields:
        [ Schema.field "outcome" ~typ:(Schema.non_null s3_probe_outcome_enum) ~args:[]
            ~resolve:(fun _ (r : s3_probe_reply) -> r.probe_outcome)
        ; Schema.field "detail" ~typ:Schema.string ~args:[]
            ~resolve:(fun _ (r : s3_probe_reply) -> r.probe_detail)
        ]
  in
  let register_s3 =
    let field = "registerSharedStorageS3" in
    Schema.io_field field
      ~doc:"Validate, live-probe via AWS SigV4, and register an S3 or Cloudflare R2 bucket as an unassigned shared storage. Stores credentials exclusively in server-owned 0600 files."
      ~typ:(Schema.non_null s3_connect_result_obj)
      ~args:Arg.[ arg "accessKeyId" ~typ:(non_null string)
                ; arg "bucket" ~typ:(non_null string)
                ; arg "endpoint" ~typ:(non_null string)
                ; arg "name" ~typ:(non_null string)
                ; arg "pathStyle" ~typ:bool
                ; arg "prefix" ~typ:string
                ; arg "provider" ~typ:(non_null s3_provider_arg)
                ; arg "region" ~typ:(non_null string)
                ; arg "secretAccessKey" ~typ:(non_null string) ]
      ~resolve:(fun info () access_key_id bucket endpoint name path_style prefix provider region secret_access_key ->
        let* auth = authorize info.Schema.ctx ~parent:"Mutation" ~field in
        let addressing =
          Option.map
            (fun ps -> if ps then S3_sigv4.Path_style else S3_sigv4.Virtual_hosted)
            path_style
        in
        let reply =
          Storage.set_s3 ~base_path:auth.config.Workspace.base_path
            ~name ~provider ~endpoint ~region ~bucket ?prefix ?addressing
            ~access_key_id ~secret_access_key ()
          |> s3_connect_reply
        in
        invalidate_presets_cache ~base_path:auth.config.Workspace.base_path;
        let result_str, audit_outcome = s3_connect_outcome_audit reply in
        let access_key_hint = S3_sigv4.access_key_hint (String.trim access_key_id) in
        let config_validated =
          match reply with
          | Ok { connect_outcome = S3_outcome_invalid_config | S3_outcome_invalid_name; _ } -> false
          | Ok { connect_outcome = S3_connected | S3_outcome_already_registered
                                   | S3_outcome_endpoint_refused | S3_outcome_auth_failed
                                   | S3_outcome_bucket_not_found | S3_outcome_connection_failed
                                   | S3_outcome_unconfirmed; _ }
          | Error _ -> true
        in
        let validated_fields =
          if not config_validated then []
          else
            [ "bucket", `String (audit_text bucket)
            ; "region", `String (audit_text region)
            ]
            @ (match prefix with Some p -> [ "prefix", `String (audit_text p) ] | None -> [])
            @ (match path_style with Some b -> [ "path_style", `Bool b ] | None -> [])
        in
        let fields =
          [ "backend", `String "s3"
          ; "storage", `String (audit_text name)
          ; "provider", `String (S3_sigv4.provider_to_string provider)
          ; "access_key_hint", `String access_key_hint
          ; "result", `String result_str
          ]
          @ validated_fields
        in
        record_audit ~config:auth.config ~actor:auth.actor ~action:Audit_log.Register
          ~details:(`Assoc fields) ~outcome:audit_outcome;
        reply)
  in
  let test_s3 =
    let field = "testSharedStorageS3" in
    Schema.io_field field
      ~doc:"Run an on-demand SigV4 connectivity check against an existing S3 or Cloudflare R2 shared storage registration."
      ~typ:(Schema.non_null s3_probe_result_obj)
      ~args:Arg.[ arg "storage" ~typ:(non_null string) ]
      ~resolve:(fun info () storage ->
        let* auth = authorize info.Schema.ctx ~parent:"Mutation" ~field in
        let reply =
          Storage.test_s3 ~base_path:auth.config.Workspace.base_path ~name:storage
          |> s3_probe_reply
        in
        let result_str, audit_outcome = s3_probe_outcome_audit reply in
        record_audit ~config:auth.config ~actor:auth.actor ~action:Audit_log.Probe
          ~details:(`Assoc
            [ "backend", `String "s3"
            ; "storage", `String (audit_text storage)
            ; "result", `String result_str
            ])
          ~outcome:audit_outcome;
        reply)
  in
  [candidates; addons; presets; entries_field; file_field], [change; change_addon; register_preset; remove_folder; register_s3; test_s3]
;;
