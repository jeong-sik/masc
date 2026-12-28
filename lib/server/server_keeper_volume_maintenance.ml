(* Read image-backed Keeper volume superblocks on the maintenance pulse and
   report new damage. Volume names do not prove workspace ownership, so this
   observation does not authorize a repair or guest teardown. *)
module Fs = Keeper_volume_filesystem
module Watch = Keeper_volume_filesystem_watch

let hearth = "sandbox"
let notice_kind = "keeper_volume_filesystem_damage"

let run_volume_cli_json ~label argv =
  let timeout_sec = Env_config_sandbox.Shell_timeout.timeout_sec ~bucket:Io () in
  match Process_eio.run_argv_with_status_split ~timeout_sec argv with
  | Unix.WEXITED 0, stdout, _ ->
    (* A listing holds every volume on the host. *)
    Domain_pool_ref.submit_cpu_or_inline ~name:__FUNCTION__ (fun () ->
      match Yojson.Safe.from_string stdout with
      | json -> Ok json
      | exception Yojson.Json_error detail ->
        Error (Printf.sprintf "%s printed invalid JSON: %s" label detail))
  | ((Unix.WEXITED _ | Unix.WSIGNALED _ | Unix.WSTOPPED _) as status), _, stderr ->
    Error
      (Printf.sprintf
         "%s: %s"
         (Keeper_sandbox_exec_failure.status_label status)
         (String.trim stderr))
;;

let inspect ~volume =
  run_volume_cli_json
    ~label:"volume inspect"
    (Keeper_sandbox_microvm.apple_volume_inspect_argv ~volume_name:volume)
;;

let list_volumes () =
  run_volume_cli_json
    ~label:"volume list"
    (Keeper_sandbox_microvm.apple_volume_list_argv ())
;;

type volume_list_snapshot =
  | Listed of { by_name : (string, Yojson.Safe.t list) Hashtbl.t; complete : bool }
  | List_failed of string
  | List_non_array of Yojson.Safe.t

let entry_volume_name = function
  | `Assoc fields ->
    let open Option.Syntax in
    let* configuration = String_assoc.unique "configuration" fields in
    (match configuration with
     | `Assoc config ->
       (match String_assoc.unique "name" config with
        | Some (`String name) when String.trim name <> "" ->
          (match String_assoc.find "id" fields with
           | Missing -> Some name
           | One (`String id) when String.equal id name -> Some name
           | One _ | Duplicate -> None)
        | Some _ | None -> None)
     | _ -> None)
  | _ -> None
;;

let index_volume_list = function
  | `List entries ->
    let by_name = Hashtbl.create (Int.max 16 (List.length entries)) in
    let complete = ref true in
    List.iter
      (fun entry ->
         match entry_volume_name entry with
         | Some name ->
           let prev = Option.value ~default:[] (Hashtbl.find_opt by_name name) in
           Hashtbl.replace by_name name (entry :: prev)
         | None -> complete := false)
      entries;
    Listed { by_name; complete = !complete }
  | other -> List_non_array other
;;

(* [container volume list --format json] returns the same entry shape as
   [container volume inspect NAME] for every volume on the host in one CLI call.
   One listing per sweep answers both which volumes a Keeper mounts and where
   their images are, so a pulse spawns one subprocess however many Keepers it
   covers, and none when no Keeper is image-backed. *)
let once read =
  let result = ref None in
  fun () ->
    match !result with
    | Some answer -> answer
    | None ->
      let answer = read () in
      result := Some answer;
      answer
;;

(* A listing with a row that cannot be named proves no absence, so each name
   is then asked for on its own, as boot asks. The names are read from the
   listing once: a sweep probes several for each Keeper. *)
let probe_from_list ~list_volumes ~fallback_probe =
  let listed_names =
    once (fun () ->
      Result.map Keeper_sandbox_microvm.volume_names_of_json (list_volumes ()))
  in
  fun ~volume_name ->
  try
    match listed_names () with
    | Error detail -> Keeper_sandbox_microvm.Volume_probe_failed detail
    | Ok (Error _) -> fallback_probe ~volume_name
    | Ok (Ok names) when List.exists (String.equal volume_name) names ->
      Keeper_sandbox_microvm.Volume_present
    | Ok (Ok _) -> Keeper_sandbox_microvm.Volume_absent
  with
  | Eio.Cancel.Cancelled _ as exn -> raise exn
  | exn -> Keeper_sandbox_microvm.Volume_probe_failed (Printexc.to_string exn)
;;

let inspect_from_list ~list_volumes ~fallback_inspect =
  let snapshot = ref None in
  let load () =
    match !snapshot with
    | Some cached -> cached
    | None ->
      let loaded =
        match list_volumes () with
        | Ok json -> index_volume_list json
        | Error detail -> List_failed detail
      in
      snapshot := Some loaded;
      loaded
  in
  fun ~volume ->
    match load () with
    | List_failed detail -> Error detail
    | List_non_array json -> Ok (Some json)
    | Listed { by_name; complete } ->
      if not complete
      then Result.map Option.some (fallback_inspect ~volume)
      else (
        match Hashtbl.find_opt by_name volume with
        | Some [ entry ] -> Ok (Some (`List [ entry ]))
        | Some ((_ :: _ :: _) as entries) -> Ok (Some (`List (List.rev entries)))
        | Some [] | None -> Ok None)
;;

let read_image ~path = Systhread_host.run ~label:__FUNCTION__ (fun () -> Fs.read_image ~path)

let site_line label = function
  | None -> Printf.sprintf "%s error: not recorded." label
  | Some (site : Fs.error_site) ->
    Printf.sprintf
      "%s error: %s in %s:%d (%s, inode %d)."
      label
      (Masc_domain.iso8601_of_unix_seconds site.at)
      site.func
      site.line
      (Fs.error_code_to_string site.code)
      site.inode
;;

let what_happens_next = function
  | Watch.Work ->
    "Files on this volume may be unreadable or lost, and the Keeper may continue to write. \
     This server does not start automatic filesystem repair because workspace ownership is \
     unverified; verify every owner, stop all usage, and verify a recoverable backup before repair."
  | Watch.Build ->
    "This server does not start automatic filesystem repair because workspace ownership is unverified. \
     A fresh guest boot may still recreate this build volume; verify every owner before proceeding."
;;

let damage_content ~keeper_name ~(volume : Watch.volume) ~count ~first ~last =
  String.concat
    "\n"
    [ Printf.sprintf
        "Keeper %s: volume %s has ext4 errors recorded by the guest kernel (%d errors)."
        keeper_name
        volume.name
        count
    ; site_line "First" first
    ; site_line "Last" last
    ; what_happens_next volume.kind
    ]
;;

(* The sweep is normally one fiber. The guard also makes a second sweep
   using this ledger yield its turn, so a notice is claimed before a Board
   write without holding a lock across I/O. It does not coordinate servers. *)
type notice =
  | Publishing
  | Recorded
  | Outcome_unknown of string

type notice_attempt =
  { keeper_name : string
  ; observed_at : float
  ; notice : notice
  }

type notice_entry =
  { current : notice_attempt option
  ; unresolved : notice_attempt list
  }

type notice_ledger =
  { busy : bool Atomic.t
  ; by_volume : (string, notice_entry) Hashtbl.t
  }

let create_notice_ledger () =
  { busy = Atomic.make false; by_volume = Hashtbl.create 16 }
;;

let post ~keeper_name:_ ~volume:_ ~content ~meta_json =
  Board_dispatch.create_post
    ~author:"system"
    ~content
    ~post_kind:Board.System_post
    ~meta_json
    ~visibility:Board.Internal
    ~hearth
    ()
  |> Result.map (fun _ -> ())
  |> Result.map_error Board.Post_publication_failure.to_string
;;

let post_damage ~post ~keeper_name ~(volume : Watch.volume) ~state ~count ~first ~last =
  post
    ~keeper_name
    ~volume:volume.name
    ~content:(damage_content ~keeper_name ~volume ~count ~first ~last)
    ~meta_json:
      (`Assoc
          [ "kind", `String notice_kind
          ; "keeper", `String keeper_name
          ; "volume", `String volume.name
          ; "filesystem", Fs.state_to_yojson state
          ])
;;

let warn_uncertain ~keeper_name ~volume ~observed_at ~detail =
  Log.Server.error
    "keeper volume damage notice outcome unknown keeper=%s volume=%s observed_at=%.3f: %s; \
     do not assume the Board post was absent"
    keeper_name volume observed_at detail
;;

(* Boot makes the build volume again each time and the work volume only once, so
   a work volume that is missing after the Keeper ran on one is a loss. *)
let report_absent ~last_work_volume ~keeper_name (volume : Watch.volume) =
  match volume.kind, last_work_volume ~keeper_name with
  | Watch.Work, Some last ->
    Log.Server.warn
      "keeper volume gone keeper=%s volume=%s: the Keeper last ran on %s, and the next boot \
       starts on an empty volume"
      keeper_name volume.name last
  | Watch.Work, None | Watch.Build, (Some _ | None) ->
    Log.Server.info "keeper volume absent keeper=%s volume=%s" keeper_name volume.name
;;

let report ~notices ~post ~last_work_volume ~keeper_name ~(volume : Watch.volume)
    ~previous (observation : Watch.observation) =
  let entry =
    match Hashtbl.find_opt notices.by_volume volume.name with
    | Some entry -> entry
    | None -> { current = None; unresolved = [] }
  in
  let remember notice =
    let current = Some { keeper_name; observed_at = observation.observed_at; notice } in
    Hashtbl.replace notices.by_volume volume.name { entry with current }
  in
  match observation.result with
  | Ok { state = Fs.Errors_recorded { count; first; last } as state; _ } ->
    (match entry.current with
     | Some { notice = Publishing | Recorded | Outcome_unknown _; _ } -> ()
     | None ->
       Log.Server.warn
         "keeper volume filesystem errors keeper=%s volume=%s count=%d"
         keeper_name volume.name count;
       (* Claim before entering Board: an exception after its durable write
          must never be read as proof that no post was created. *)
       remember Publishing;
       (match post_damage ~post ~keeper_name ~volume ~state ~count ~first ~last with
        | Ok () -> remember Recorded
        | Error detail -> remember (Outcome_unknown detail)
        | exception (Eio.Cancel.Cancelled _ as exn) ->
          remember (Outcome_unknown "Board publication was interrupted without a receipt");
          raise exn
        | exception exn ->
          remember (Outcome_unknown (Printexc.to_string exn));
          raise exn))
  | Ok { state = Fs.Clean; _ } ->
    (match entry.current with
     | Some { notice = Recorded; _ } ->
       if List.is_empty entry.unresolved
       then Hashtbl.remove notices.by_volume volume.name
       else Hashtbl.replace notices.by_volume volume.name { entry with current = None }
     | Some ({ notice = Outcome_unknown _; _ } as unknown) ->
       Hashtbl.replace notices.by_volume volume.name
         { current = None; unresolved = unknown :: entry.unresolved }
     | Some { notice = Publishing; _ } | None -> ());
    (match previous with
     | Some { Watch.result = Ok { state = Fs.Errors_recorded _; _ }; _ } ->
       Log.Server.info
         "keeper volume filesystem clean again keeper=%s volume=%s"
         keeper_name volume.name
     | Some
         { Watch.result =
             ( Ok { state = Fs.Clean; _ }
             | Error
                 ( Watch.Volume_absent
                 | Watch.Inspect_refused _
                 | Watch.Inspect_unparsed _
                 | Watch.Image_unreadable _ ) )
         ; _
         }
     | None -> ())
  | Error failure ->
    (match previous with
     | Some { Watch.result = Error previous_failure; _ } when previous_failure = failure -> ()
     | Some
         { Watch.result =
             ( Ok { state = Fs.Clean | Fs.Errors_recorded _; _ }
             | Error
                 ( Watch.Volume_absent
                 | Watch.Inspect_refused _
                 | Watch.Inspect_unparsed _
                 | Watch.Image_unreadable _ ) )
         ; _
         }
     | None ->
       (match failure with
        | Watch.Volume_absent -> report_absent ~last_work_volume ~keeper_name volume
        | Watch.Inspect_refused _ | Watch.Inspect_unparsed _ | Watch.Image_unreadable _ ->
          Log.Server.warn
            "keeper volume filesystem unread keeper=%s volume=%s: %s"
            keeper_name volume.name (Watch.failure_to_string failure)))
;;

let observe_volume ~notices ~now ~inspect ~read_image ~post ~last_work_volume
    ~keeper_name (volume : Watch.volume) =
  try
    let previous, observation = Watch.observe ~now:(now ()) ~inspect ~read_image ~volume:volume.name in
    report ~notices ~post ~last_work_volume ~keeper_name ~volume ~previous observation
  with
  | Eio.Cancel.Cancelled _ as exn -> raise exn
  | exn ->
    Log.Server.warn
      "keeper volume filesystem sweep keeper=%s volume=%s: %s"
      keeper_name volume.name (Printexc.to_string exn)
;;

let workspace_volumes ~(config : Workspace.config) ~now ~probe () =
  match Keeper_owner_registry.all_projections ~base_path:config.base_path with
  | Error _ -> []
  | Ok projections ->
    List.concat_map
      (fun (projection : Keeper_owner_reducer.projection) ->
         match projection.meta with
         | None -> []
         | Some meta ->
           let previous, selection =
             Watch.select ~now:(now ()) ~probe ~base_path:config.base_path meta
           in
           (match selection with
            | Watch.Established _ -> ()
            | Watch.Not_established { detail; _ } ->
              (match previous with
               | Some (Watch.Not_established { detail = previous_detail; _ })
                 when String.equal previous_detail detail -> ()
               | Some (Watch.Established _ | Watch.Not_established _) | None ->
                 Log.Server.warn
                   "keeper volume filesystem volumes not identified keeper=%s: %s"
                   meta.name detail));
           List.map (fun volume -> meta.name, volume) (Watch.known_volumes selection))
      projections
;;

let last_work_volume ~base_path ~keeper_name =
  match Keeper_microvm_volume_record.load ~base_path ~keeper_name with
  | Ok record ->
    Option.bind
      (Keeper_microvm_volume_record.of_this_folder ~base_path record)
      (fun (record : Keeper_microvm_volume_record.t) ->
         Option.map
           (fun (used : Keeper_microvm_volume_record.used) -> used.volume)
           record.used)
  | Error _ ->
    (* The volumes could not have been named either, and that is logged. *)
    None
;;

let sweep ~notices ~now ~inspect ~read_image ~post ~last_work_volume ~warn_uncertain ~volumes =
  (* A3-2b: the sweep reads the workspace's own durable Keeper metadata and its
     volumes; it never walks a per-person home, so a multi-account host runs it
     too. *)
  if Atomic.compare_and_set notices.busy false true
  then
    Fun.protect
      ~finally:(fun () -> Atomic.set notices.busy false)
      (fun () ->
         let warn_unknown () =
           Hashtbl.iter
             (fun volume { current; unresolved } ->
                let warn { keeper_name; observed_at; notice } =
                  match notice with
                  | Outcome_unknown detail ->
                    warn_uncertain ~keeper_name ~volume ~observed_at ~detail
                  | Publishing | Recorded -> ()
                in
                Option.iter warn current;
                List.iter warn unresolved)
             notices.by_volume
         in
         match
           List.iter
             (fun (keeper_name, volume) ->
                observe_volume ~notices ~now ~inspect ~read_image ~post ~last_work_volume
                  ~keeper_name volume)
             (volumes ())
         with
         | () -> warn_unknown ()
         | exception (Eio.Cancel.Cancelled _ as exn) ->
           (* The warning is best effort under cancellation. Preserve the
              original cancellation even if its callback also fails. *)
           (match warn_unknown () with
            | () -> ()
            | exception _ -> ());
           raise exn
         | exception exn ->
           (match warn_unknown () with
            | () -> ()
            | exception (Eio.Cancel.Cancelled _ as cancelled) -> raise cancelled
            | exception warning_error ->
              Log.Server.error "keeper volume notice warning failed: %s"
                (Printexc.to_string warning_error));
           raise exn)
;;

let start ~sw ~clock ~config =
  let notices = create_notice_ledger () in
  Server_bootstrap_loops_fiber.fork_logged_fiber
    ~sw
    ~on_error:(Server_bootstrap_loops_fiber.log_server_fiber_crash "keeper_volume_filesystem")
    (fun () ->
       let rec tick () =
         let now = Time_compat.now in
         let list_volumes = once list_volumes in
         let batch_inspect = inspect_from_list ~list_volumes ~fallback_inspect:inspect in
         let probe =
           probe_from_list ~list_volumes ~fallback_probe:(fun ~volume_name ->
             Keeper_sandbox_microvm.apple_volume_probe
               ~volume_name
               ~timeout_sec:(Env_config_sandbox.Shell_timeout.timeout_sec ~bucket:Io ()))
         in
         sweep ~notices ~now ~inspect:batch_inspect ~read_image ~post
           ~last_work_volume:(last_work_volume ~base_path:config.Workspace.base_path)
           ~warn_uncertain ~volumes:(workspace_volumes ~config ~now ~probe);
         Eio.Time.sleep clock (Env_config_runtime_services.Timeouts.maintenance_pulse_interval_sec ());
         tick ()
       in
       tick ())
;;
