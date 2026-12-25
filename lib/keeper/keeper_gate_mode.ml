type t = Scoped_review_laws.mode =
  | Manual
  | Auto_judge
  | Always_allow

type change =
  { previous : t option
  ; current : t
  ; actor : string
  ; changed_at : string
  ; replaced_read_error : string option
  }

let default = Auto_judge

let to_string = function
  | Manual -> "manual"
  | Auto_judge -> "auto_judge"
  | Always_allow -> "always_allow"
;;

let of_string raw =
  match String.trim raw |> String.lowercase_ascii with
  | "manual" -> Some Manual
  | "auto_judge" -> Some Auto_judge
  | "always_allow" -> Some Always_allow
  | _ -> None
;;

let parse_json = function
  | `String raw ->
    (match of_string raw with
     | Some mode -> Ok mode
     | None -> Error "mode must be one of: manual, auto_judge, always_allow")
  | _ -> Error "mode must be a string"
;;

let path = Keeper_gate_path.mode
let external_path = Keeper_gate_path.external_mode

(* The external-services lane answers one question the workspace lane cannot:
   what happens to a call that leaves for an attached outside service when
   the workspace lane is opened for internal velocity. Measured on
   2026-08-27, 374 of 379 Gate decisions rode workspace Always_allow; a lane
   that inherited that switch would have let the incident's Jira writes
   through with only an audit row. Manual is the default for the same reason
   the approval policy treats silence as "might write". *)
let default_external = Manual

let state_json ~actor ~changed_at mode =
  `Assoc
    [ "mode", `String (to_string mode)
    ; "updated_by", `String actor
    ; "updated_at", `String changed_at
    ]
;;

let mode_of_state_json = function
  | `Assoc fields ->
    (match List.assoc_opt "mode" fields with
     | Some mode -> parse_json mode
     | None -> Error "keeper Gate mode state is missing mode")
  | _ -> Error "keeper Gate mode state must be an object"
;;

type mode_file_stamp =
  { mfs_dev : int
  ; mfs_ino : int
  ; mfs_size : int
  ; mfs_mtime : float
  ; mfs_ctime : float
  ; mfs_perm : int
  ; mfs_uid : int
  ; mfs_gid : int
  }

let equal_mode_file_stamp a b =
  a.mfs_dev = b.mfs_dev
  && a.mfs_ino = b.mfs_ino
  && a.mfs_size = b.mfs_size
  && Float.equal a.mfs_mtime b.mfs_mtime
  && Float.equal a.mfs_ctime b.mfs_ctime
  && a.mfs_perm = b.mfs_perm
  && a.mfs_uid = b.mfs_uid
  && a.mfs_gid = b.mfs_gid
;;

let mode_lstat_regular path =
  match Unix.lstat path with
  | st ->
    (match st.Unix.st_kind with
     | Unix.S_REG ->
       Some
         { mfs_dev = st.Unix.st_dev
         ; mfs_ino = st.Unix.st_ino
         ; mfs_size = st.Unix.st_size
         ; mfs_mtime = st.Unix.st_mtime
         ; mfs_ctime = st.Unix.st_ctime
         ; mfs_perm = st.Unix.st_perm
         ; mfs_uid = st.Unix.st_uid
         ; mfs_gid = st.Unix.st_gid
         }
     | Unix.S_DIR | Unix.S_CHR | Unix.S_BLK | Unix.S_LNK | Unix.S_FIFO | Unix.S_SOCK ->
       None)
  | exception Unix.Unix_error _ -> None
;;

let mode_stamp_is_settled ~now stamp =
  now -. stamp.mfs_mtime > 0.05 && now -. stamp.mfs_ctime > 0.05
;;

let mode_cache_max_entries = 32
let mode_cache_mu = Stdlib.Mutex.create ()
let mode_cache_forget_gen = Atomic.make 0
let mode_cache : (string, mode_file_stamp * t) Hashtbl.t = Hashtbl.create 8

let forget_mode_cache file =
  Stdlib.Mutex.protect mode_cache_mu (fun () ->
    Atomic.incr mode_cache_forget_gen;
    Hashtbl.remove mode_cache file)
;;

let read_lane ~file ~absent =
  let now_before = Unix.gettimeofday () in
  let start_gen = Atomic.get mode_cache_forget_gen in
  let before = mode_lstat_regular file in
  let cached =
    match before with
    | Some stamp when mode_stamp_is_settled ~now:now_before stamp ->
      Stdlib.Mutex.protect mode_cache_mu (fun () ->
        match Hashtbl.find_opt mode_cache file with
        | Some (cached_stamp, mode) when equal_mode_file_stamp cached_stamp stamp ->
          Some mode
        | Some _ | None -> None)
    | Some _ | None -> None
  in
  match cached with
  | Some mode ->
    (match Eio_guard.execution_context () with
     | Eio_guard.Eio_fiber -> Eio.Fiber.check ()
     | Eio_guard.Non_eio -> ());
    Ok mode
  | None ->
    if not (Sys.file_exists file)
    then Ok absent
    else (
      match Safe_ops.read_json_file_safe file with
      | Ok json ->
        (match mode_of_state_json json with
         | Ok mode ->
           (match before, mode_lstat_regular file with
            | Some s1, Some s2
              when mode_stamp_is_settled ~now:now_before s1
                   && equal_mode_file_stamp s1 s2
                   && mode_stamp_is_settled ~now:(Unix.gettimeofday ()) s2 ->
              Stdlib.Mutex.protect mode_cache_mu (fun () ->
                if Atomic.get mode_cache_forget_gen = start_gen
                then (
                  if
                    Hashtbl.length mode_cache >= mode_cache_max_entries
                    && not (Hashtbl.mem mode_cache file)
                  then Hashtbl.clear mode_cache;
                  Hashtbl.replace mode_cache file (s2, mode)))
            | (Some _ | None), (Some _ | None) -> ());
           Ok mode
         | Error _ as err -> err)
      | Error detail -> Error (Printf.sprintf "keeper Gate mode read failed: %s" detail))
;;

let read ~base_path = read_lane ~file:(path ~base_path) ~absent:default

let read_external ~base_path =
  read_lane ~file:(external_path ~base_path) ~absent:default_external
;;

let status_json_lane ~file read_result =
  match read_result with
  | Ok Auto_judge ->
    (match Hitl_summary_worker.snapshot_topology_readiness () with
     | Ok () ->
       `Assoc
         [ "mode", `String (to_string Auto_judge)
         ; "configured", `Bool (Sys.file_exists file)
         ; "state", `String "ready"
         ]
     | Error detail ->
       `Assoc
         [ "mode", `String (to_string Auto_judge)
         ; "configured", `Bool (Sys.file_exists file)
         ; "state", `String "unavailable"
         ; "read_error", `String detail
         ])
  | Ok ((Manual | Always_allow) as mode) ->
    `Assoc
      [ "mode", `String (to_string mode)
      ; "configured", `Bool (Sys.file_exists file)
      ; "state", `String "ready"
      ]
  | Error detail ->
    `Assoc
      [ "mode", `String (to_string Manual)
      ; "configured", `Bool true
      ; "state", `String "invalid"
      ; "read_error", `String detail
      ]
;;

let status_json ~base_path =
  status_json_lane ~file:(path ~base_path) (read ~base_path)
;;

let status_json_external ~base_path =
  status_json_lane ~file:(external_path ~base_path) (read_external ~base_path)
;;

type lane =
  { read_mode : base_path:string -> (t, string) result
  ; file : base_path:string -> string
  ; audit_action : string
  }

let workspace_lane =
  { read_mode = read; file = path; audit_action = "keeper_gate_mode_set" }
;;

let external_lane =
  { read_mode = read_external
  ; file = external_path
  ; audit_action = "keeper_gate_external_mode_set"
  }
;;

(* A change reads the mode it replaces and writes the new one under this lock.
   The audit record is written after it, so it holds up no other change. *)
let writer = Cross_context_mutex.create ()

(* Under [writer]. *)
let write_lane lane ~base_path ~actor ~previous ~replaced_read_error mode =
  let changed_at = Masc_domain.now_iso () in
  Fs_compat.mkdir_p (Keeper_gate_path.dir ~base_path);
  let file = lane.file ~base_path in
  match
    Fun.protect
      ~finally:(fun () -> forget_mode_cache file)
      (fun () ->
        Fs_compat.save_file_atomic
          file
          (Yojson.Safe.pretty_to_string (state_json ~actor ~changed_at mode)))
  with
  | Error detail -> Error (Printf.sprintf "keeper Gate mode write failed: %s" detail)
  | Ok () -> Ok { previous; current = mode; actor; changed_at; replaced_read_error }
;;

let record_change lane config change =
  Audit_log.log_action
    config
    ~agent_id:change.actor
    ~action:(Audit_log.Custom lane.audit_action)
    ~details:
      (`Assoc
         ([ ( "previous_mode"
            , match change.previous with
              | Some value -> `String (to_string value)
              | None -> `Null )
          ; "mode", `String (to_string change.current)
          ; "changed_at", `String change.changed_at
          ; "actor", `String change.actor
          ]
          @
          match change.replaced_read_error with
          | Some detail -> [ "replaced_read_error", `String detail ]
          | None -> []))
    ~outcome:Audit_log.Success
    ()
;;

let set_lane lane (config : Workspace.config) ~actor mode =
  let base_path = config.base_path in
  let saved =
    Cross_context_mutex.with_durable_lock writer (fun () ->
      let previous, replaced_read_error =
        match lane.read_mode ~base_path with
        | Ok previous -> Some previous, None
        | Error detail -> None, Some detail
      in
      write_lane lane ~base_path ~actor ~previous ~replaced_read_error mode)
  in
  Result.iter (record_change lane config) saved;
  saved
;;

let set_lane_if_current lane (config : Workspace.config) ~actor ~expected mode =
  let base_path = config.base_path in
  let saved =
    Cross_context_mutex.with_durable_lock writer (fun () ->
      match lane.read_mode ~base_path with
      | Error detail -> Error detail
      | Ok previous when previous <> expected -> Ok None
      | Ok previous ->
        write_lane
          lane
          ~base_path
          ~actor
          ~previous:(Some previous)
          ~replaced_read_error:None
          mode
        |> Result.map Option.some)
  in
  Result.iter (Option.iter (record_change lane config)) saved;
  saved
;;

let set config ~actor mode = set_lane workspace_lane config ~actor mode
let set_external config ~actor mode = set_lane external_lane config ~actor mode

let set_if_current config ~actor ~expected mode =
  set_lane_if_current workspace_lane config ~actor ~expected mode
;;

let set_external_if_current config ~actor ~expected mode =
  set_lane_if_current external_lane config ~actor ~expected mode
;;

let change_json change =
  `Assoc
    ([ "ok", `Bool true
     ; ( "previous_mode"
       , match change.previous with
         | Some previous -> `String (to_string previous)
         | None -> `Null )
     ; "mode", `String (to_string change.current)
     ; "actor", `String change.actor
     ; "changed_at", `String change.changed_at
     ]
     @
     match change.replaced_read_error with
     | Some detail -> [ "replaced_read_error", `String detail ]
     | None -> [])
;;
