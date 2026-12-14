type spec_entry =
  { name : string
  ; path : string
  ; category : string
  ; has_clean_cfg : bool
  ; has_buggy_cfg : bool
  ; mtime : float
  }

type tlc_status =
  | Tlc_passed
  | Tlc_violated
  | Tlc_running
  | Tlc_error
  | Tlc_not_run

type tlc_result_entry =
  { spec_name : string
  ; cfg_name : string
  ; category : string
  ; status : tlc_status
  ; states_explored : int option
  ; distinct_states : int option
  ; diameter : int option
  ; last_run_at : float option
  ; violation : string option
  ; log_path : string option
  }

let specs_dir () =
  match Sys.getenv_opt "MASC_SPECS_DIR" with
  | Some p when not (String.equal p "") -> p
  | _ -> "specs"
;;

let tlc_results_dir () =
  match Sys.getenv_opt "MASC_TLC_RESULTS_DIR" with
  | Some p when not (String.equal p "") -> p
  | _ -> Filename.get_temp_dir_name ()
;;

let category_of_subdir = function
  | "boundary" -> "boundary"
  | "bug-models" -> "bug-models"
  | _ -> "other"
;;

let is_tla_file name =
  Filename.check_suffix name ".tla"
  && not (String.equal (String.trim (Filename.chop_suffix name ".tla")) "")
;;

let safe_stat_mtime path =
  try (Unix.stat path).st_mtime with
  | Unix.Unix_error _ -> 0.0
;;

let readdir_safe dir =
  try Sys.readdir dir |> Array.to_list with
  | Sys_error _ -> []
;;

let is_directory_safe p =
  try Sys.is_directory p with
  | Sys_error _ -> false
;;

let file_exists_safe p =
  try Sys.file_exists p with
  | Sys_error _ -> false
;;

let companion_paths ~directory name =
  Filename.concat directory (name ^ ".cfg"),
  Filename.concat directory (name ^ "-buggy.cfg")
;;

let entry_for_file ~exists ~mtime ~root ~sub file =
  let name = Filename.chop_suffix file ".tla" in
  let directory = Filename.concat root sub in
  let clean_cfg, buggy_cfg = companion_paths ~directory name in
  { name
  ; path = Filename.concat sub file
  ; category = category_of_subdir sub
  ; has_clean_cfg = exists clean_cfg
  ; has_buggy_cfg = exists buggy_cfg
  ; mtime = mtime (Filename.concat directory file)
  }
;;

let scan_subdir ~root sub =
  let subpath = Filename.concat root sub in
  if not (is_directory_safe subpath)
  then []
  else
    readdir_safe subpath
    |> List.filter is_tla_file
    |> List.map (entry_for_file ~exists:file_exists_safe ~mtime:safe_stat_mtime ~root ~sub)
;;

type tla_stat_stamp =
  { ts_dev : int
  ; ts_ino : int
  ; ts_size : int
  ; ts_mtime : float
  ; ts_ctime : float
  ; ts_perm : int
  ; ts_uid : int
  ; ts_gid : int
  }

let equal_tla_stat_stamp a b =
  a.ts_dev = b.ts_dev
  && a.ts_ino = b.ts_ino
  && a.ts_size = b.ts_size
  && Float.equal a.ts_mtime b.ts_mtime
  && Float.equal a.ts_ctime b.ts_ctime
  && a.ts_perm = b.ts_perm
  && a.ts_uid = b.ts_uid
  && a.ts_gid = b.ts_gid
;;

let tla_stamp_of_stats (st : Unix.stats) =
  { ts_dev = st.Unix.st_dev
  ; ts_ino = st.Unix.st_ino
  ; ts_size = st.Unix.st_size
  ; ts_mtime = st.Unix.st_mtime
  ; ts_ctime = st.Unix.st_ctime
  ; ts_perm = st.Unix.st_perm
  ; ts_uid = st.Unix.st_uid
  ; ts_gid = st.Unix.st_gid
  }
;;

let tla_stamp_is_settled ~now stamp =
  now -. stamp.ts_mtime > 0.05 && now -. stamp.ts_ctime > 0.05
;;

let tla_lstat_kind expected path =
  match Unix.lstat path with
  | st when st.Unix.st_kind = expected -> Some (tla_stamp_of_stats st)
  | _st -> None
  | exception Unix.Unix_error _ -> None
;;

type tla_child_obs =
  | Tla_child_dir of tla_stat_stamp
  | Tla_child_reg of tla_stat_stamp

type tla_cfg_obs =
  | Tla_cfg_missing
  | Tla_cfg_reg of tla_stat_stamp

let observe_tla_child ~now path =
  match Unix.lstat path with
  | st ->
    (match st.Unix.st_kind with
     | Unix.S_DIR ->
       let stamp = tla_stamp_of_stats st in
       if tla_stamp_is_settled ~now stamp then Some (Tla_child_dir stamp) else None
     | Unix.S_REG ->
       let stamp = tla_stamp_of_stats st in
       if tla_stamp_is_settled ~now stamp then Some (Tla_child_reg stamp) else None
     | Unix.S_CHR | Unix.S_BLK | Unix.S_LNK | Unix.S_FIFO | Unix.S_SOCK -> None)
  | exception Unix.Unix_error _ -> None
;;

let equal_tla_child_obs a b =
  match a, b with
  | Tla_child_dir s1, Tla_child_dir s2 | Tla_child_reg s1, Tla_child_reg s2 ->
    equal_tla_stat_stamp s1 s2
  | Tla_child_dir _, Tla_child_reg _ | Tla_child_reg _, Tla_child_dir _ -> false
;;

let observe_tla_cfg ~now path =
  match Unix.lstat path with
  | st ->
    (match st.Unix.st_kind with
     | Unix.S_REG ->
       let stamp = tla_stamp_of_stats st in
       if tla_stamp_is_settled ~now stamp then Some (Tla_cfg_reg stamp) else None
     | Unix.S_DIR | Unix.S_CHR | Unix.S_BLK | Unix.S_LNK | Unix.S_FIFO | Unix.S_SOCK ->
       None)
  | exception Unix.Unix_error ((Unix.ENOENT | Unix.ENOTDIR), _, _) -> Some Tla_cfg_missing
  | exception Unix.Unix_error _ -> None
;;

let equal_tla_cfg_obs a b =
  match a, b with
  | Tla_cfg_missing, Tla_cfg_missing -> true
  | Tla_cfg_reg s1, Tla_cfg_reg s2 -> equal_tla_stat_stamp s1 s2
  | Tla_cfg_missing, Tla_cfg_reg _ | Tla_cfg_reg _, Tla_cfg_missing -> false
;;

type specs_dir_stamp =
  { sds_root_stamp : tla_stat_stamp
  ; sds_children : (string * tla_child_obs) list
  ; sds_tla_files : (string * tla_stat_stamp) list
  ; sds_cfg_files : (string * tla_cfg_obs) list
  }

let specs_cache_max_entries = 8
let specs_cache_max_files = 512
let specs_cache_mu = Stdlib.Mutex.create ()

let specs_cache : (string, specs_dir_stamp * spec_entry list) Hashtbl.t =
  Hashtbl.create 4
;;

let specs_dir_stamp_matches ~now ~root (stamp : specs_dir_stamp) =
  match tla_lstat_kind Unix.S_DIR root with
  | Some cur_root
    when tla_stamp_is_settled ~now cur_root
         && equal_tla_stat_stamp cur_root stamp.sds_root_stamp ->
    List.for_all
      (fun (path, expected) ->
         match observe_tla_child ~now path with
         | Some actual -> equal_tla_child_obs expected actual
         | None -> false)
      stamp.sds_children
    && List.for_all
         (fun (path, expected) ->
            match tla_lstat_kind Unix.S_REG path with
            | Some actual ->
              tla_stamp_is_settled ~now actual && equal_tla_stat_stamp expected actual
            | None -> false)
         stamp.sds_tla_files
    && List.for_all
         (fun (path, expected) ->
            match observe_tla_cfg ~now path with
            | Some actual -> equal_tla_cfg_obs expected actual
            | None -> false)
         stamp.sds_cfg_files
  | Some _ | None -> false
;;

let observe_children ~now ~root =
  let child_names = readdir_safe root |> List.sort String.compare in
  if List.length child_names > specs_cache_max_files
  then None
  else (
    let rec gather acc = function
      | [] -> Some (List.rev acc)
      | name :: rest ->
        let path = Filename.concat root name in
        (match observe_tla_child ~now path with
         | None -> None
         | Some obs -> gather ((path, obs) :: acc) rest)
    in
    gather [] child_names)
;;

let equal_children_list a b =
  List.equal
    (fun (p1, o1) (p2, o2) -> String.equal p1 p2 && equal_tla_child_obs o1 o2)
    a
    b
;;

let capture_specs_dir_stamp ~now ~root (entries : spec_entry list) =
  if List.length entries > specs_cache_max_files
  then None
  else (
    match tla_lstat_kind Unix.S_DIR root with
    | Some root_stamp when tla_stamp_is_settled ~now root_stamp ->
      let cfg_present = function
        | Tla_cfg_reg _ -> true
        | Tla_cfg_missing -> false
      in
      let rec gather_tla acc_tla acc_cfg = function
        | [] -> Some (List.rev acc_tla, List.rev acc_cfg)
        | (entry : spec_entry) :: rest ->
          let tla_path = Filename.concat root entry.path in
          let dir = Filename.dirname tla_path in
          let clean_cfg, buggy_cfg = companion_paths ~directory:dir entry.name in
          (match
             tla_lstat_kind Unix.S_REG tla_path
           , observe_tla_cfg ~now clean_cfg
           , observe_tla_cfg ~now buggy_cfg
           with
           | Some tla_st, Some clean_obs, Some buggy_obs
             when tla_stamp_is_settled ~now tla_st
                  && Float.equal entry.mtime tla_st.ts_mtime
                  && Bool.equal entry.has_clean_cfg (cfg_present clean_obs)
                  && Bool.equal entry.has_buggy_cfg (cfg_present buggy_obs) ->
             gather_tla
               ((tla_path, tla_st) :: acc_tla)
               ((buggy_cfg, buggy_obs) :: (clean_cfg, clean_obs) :: acc_cfg)
               rest
           | (Some _ | None), (Some _ | None), (Some _ | None) -> None)
      in
      (match observe_children ~now ~root with
       | None -> None
       | Some sds_children ->
         (match gather_tla [] [] entries with
          | None -> None
          | Some (sds_tla_files, sds_cfg_files) ->
            Some
              { sds_root_stamp = root_stamp
              ; sds_children
              ; sds_tla_files
              ; sds_cfg_files
              }))
    | Some _ | None -> None)
;;

let scan_specs_uncached root =
  if not (is_directory_safe root)
  then []
  else
    readdir_safe root
    |> List.concat_map (fun sub -> scan_subdir ~root sub)
    |> List.sort (fun (a : spec_entry) (b : spec_entry) ->
      match String.compare a.category b.category with
      | 0 -> String.compare a.name b.name
      | c -> c)
;;

let list_specs () =
  let root = specs_dir () in
  let now_before = Unix.gettimeofday () in
  let cached =
    Stdlib.Mutex.protect specs_cache_mu (fun () -> Hashtbl.find_opt specs_cache root)
  in
  match cached with
  | Some (stamp, entries) when specs_dir_stamp_matches ~now:now_before ~root stamp ->
    entries
  | Some _ | None ->
    let before_root = tla_lstat_kind Unix.S_DIR root in
    let before_children =
      match before_root with
      | Some br when tla_stamp_is_settled ~now:now_before br ->
        observe_children ~now:now_before ~root
      | Some _ | None -> None
    in
    let entries = scan_specs_uncached root in
    let now_after = Unix.gettimeofday () in
    (match
       before_root
     , before_children
     , capture_specs_dir_stamp ~now:now_after ~root entries
     with
     | Some br, Some bc, Some after_stamp
       when equal_tla_stat_stamp br after_stamp.sds_root_stamp
            && equal_children_list bc after_stamp.sds_children ->
       Stdlib.Mutex.protect specs_cache_mu (fun () ->
         if
           Hashtbl.length specs_cache >= specs_cache_max_entries
           && not (Hashtbl.mem specs_cache root)
         then Hashtbl.clear specs_cache;
         Hashtbl.replace specs_cache root (after_stamp, entries))
     | (Some _ | None), (Some _ | None), (Some _ | None) -> ());
    entries
;;

type specs_snapshot = {
  specs_dir : string option;
  entries : spec_entry list;
}

let specs_snapshot () : specs_snapshot =
  let root = specs_dir () in
  { specs_dir =
      (if not (file_exists_safe root)
       then None
       else (
         try Some (Unix.realpath root) with
         | Unix.Unix_error _ -> Some root))
  ; entries = list_specs ()
  }
;;

let read_file_safe path =
  try Some (Fs_compat.load_file path) with
  | Sys_error _ | End_of_file -> None
;;

let normalize_int s =
  Stdlib.String.to_seq s
  |> Stdlib.Seq.filter (fun c -> not (Char.equal c ','))
  |> String.of_seq
  |> Stdlib.int_of_string_opt
;;



let split_lines text = String.split_on_char '\n' text |> List.map String.trim

let digit_token_to_int token =
  let cleaned =
    token
    |> Stdlib.String.to_seq
    |> Stdlib.Seq.filter (function
      | '0' .. '9' | ',' -> true
      | _ -> false)
    |> String.of_seq
  in
  if String.equal cleaned "" then None else normalize_int cleaned
;;

let ints_in_line line =
  line |> String.split_on_char ' ' |> List.filter_map digit_token_to_int
;;

let violation_line text =
  split_lines text
  |> List.find_opt (fun line ->
    String_util.contains_substring line " is violated"
    || String_util.contains_substring line "Temporal properties were violated"
    || (String_util.contains_substring line "Invariant " && String_util.contains_substring line "violated"))
  |> Option.map String.trim
;;

let status_of_log text =
  if String_util.contains_substring text "Model checking completed. No error has been found."
  then Tlc_passed
  else if Option.is_some (violation_line text)
  then Tlc_violated
  else if
    String_util.contains_substring text "Error:"
    || String_util.contains_substring text "Exception"
    || String_util.contains_substring text "Parsing failed"
  then Tlc_error
  else Tlc_running
;;

let metrics_of_log text =
  let state_pair =
    split_lines text
    |> List.find_map (fun line ->
      if
        String_util.contains_substring line "states generated"
        && String_util.contains_substring line "distinct states"
      then (
        match ints_in_line line with
        | a :: b :: _ -> Some (a, b)
        | _ -> None)
      else None)
  in
  let states_explored, distinct_states =
    match state_pair with
    | Some (a, b) -> Some a, Some b
    | None -> None, None
  in
  let diameter =
    split_lines text
    |> List.find_map (fun line ->
      if String_util.contains_substring line "depth of the complete state graph search"
      then (
        match ints_in_line line with
        | value :: _ -> Some value
        | [] -> None)
      else None)
  in
  states_explored, distinct_states, diameter
;;

let cfg_entries_for_spec (entry : spec_entry) =
  let clean = if entry.has_clean_cfg then [ entry.name ^ ".cfg", entry.name ] else [] in
  let buggy =
    if entry.has_buggy_cfg
    then [ entry.name ^ "-buggy.cfg", entry.name ^ "-buggy" ]
    else []
  in
  clean @ buggy
;;

let log_path_for_cfg ~results_dir cfg_stem =
  Filename.concat results_dir ("tlc-" ^ cfg_stem ^ ".log")
;;

type parsed_tlc_log =
  { ptl_status : tlc_status
  ; ptl_states_explored : int option
  ; ptl_distinct_states : int option
  ; ptl_diameter : int option
  ; ptl_violation : string option
  }

let tlc_log_cache_max_entries = 128
let tlc_log_cache_mu = Stdlib.Mutex.create ()

let tlc_log_cache : (string, tla_stat_stamp * parsed_tlc_log) Hashtbl.t =
  Hashtbl.create 32
;;

let read_parsed_tlc_log log_path =
  let now_before = Unix.gettimeofday () in
  let before = tla_lstat_kind Unix.S_REG log_path in
  let cached =
    match before with
    | Some stamp when tla_stamp_is_settled ~now:now_before stamp ->
      Stdlib.Mutex.protect tlc_log_cache_mu (fun () ->
        match Hashtbl.find_opt tlc_log_cache log_path with
        | Some (cached_stamp, parsed) when equal_tla_stat_stamp cached_stamp stamp ->
          Some (parsed, stamp.ts_mtime)
        | Some _ | None -> None)
    | Some _ | None -> None
  in
  match cached with
  | Some result -> Some result
  | None ->
    (match read_file_safe log_path with
     | None -> None
     | Some text ->
       let states_explored, distinct_states, diameter = metrics_of_log text in
       let parsed =
         { ptl_status = status_of_log text
         ; ptl_states_explored = states_explored
         ; ptl_distinct_states = distinct_states
         ; ptl_diameter = diameter
         ; ptl_violation = violation_line text
         }
       in
       let mtime =
         match before, tla_lstat_kind Unix.S_REG log_path with
         | Some s1, Some s2
           when tla_stamp_is_settled ~now:now_before s1
                && equal_tla_stat_stamp s1 s2
                && tla_stamp_is_settled ~now:(Unix.gettimeofday ()) s2 ->
           Stdlib.Mutex.protect tlc_log_cache_mu (fun () ->
             if
               Hashtbl.length tlc_log_cache >= tlc_log_cache_max_entries
               && not (Hashtbl.mem tlc_log_cache log_path)
             then Hashtbl.clear tlc_log_cache;
             Hashtbl.replace tlc_log_cache log_path (s2, parsed));
           s2.ts_mtime
         | (Some _ | None), (Some _ | None) -> safe_stat_mtime log_path
       in
       Some (parsed, mtime))
;;

let result_for_cfg ~results_dir (spec : spec_entry) (cfg_name, cfg_stem) =
  let log_path = log_path_for_cfg ~results_dir cfg_stem in
  match read_parsed_tlc_log log_path with
  | None ->
    { spec_name = spec.name
    ; cfg_name
    ; category = spec.category
    ; status = Tlc_not_run
    ; states_explored = None
    ; distinct_states = None
    ; diameter = None
    ; last_run_at = None
    ; violation = None
    ; log_path = None
    }
  | Some (parsed, last_run_at) ->
    { spec_name = spec.name
    ; cfg_name
    ; category = spec.category
    ; status = parsed.ptl_status
    ; states_explored = parsed.ptl_states_explored
    ; distinct_states = parsed.ptl_distinct_states
    ; diameter = parsed.ptl_diameter
    ; last_run_at = Some last_run_at
    ; violation = parsed.ptl_violation
    ; log_path = Some log_path
    }
;;

let list_tlc_results () =
  let results_dir = tlc_results_dir () in
  list_specs ()
  |> List.concat_map (fun spec ->
    cfg_entries_for_spec spec |> List.map (result_for_cfg ~results_dir spec))
;;


type tlc_results_snapshot = {
  results_dir : string option;
  entries : tlc_result_entry list;
}

let tlc_results_snapshot () =
  let results_dir = tlc_results_dir () in
  { results_dir =
      (if is_directory_safe results_dir
       then (
         try Some (Unix.realpath results_dir) with
         | Unix.Unix_error _ -> Some results_dir)
       else None)
  ; entries = list_tlc_results ()
  }
;;

type source_inventory = {
  specs_directory : string;
  results_directory : string;
  spec_directories : string list;
  spec_files : string list;
  cfg_files : string list;
  expected_log_files : string list;
}

type scan_error = { path : string; error : Unix.error }

let observation_source_inventory () =
  let stat path =
    match Unix.stat path with
    | status -> Some status
    | exception Unix.Unix_error ((Unix.ENOENT | Unix.ENOTDIR), _, _) -> None
  in
  let is_dir path = match stat path with Some status -> status.Unix.st_kind = Unix.S_DIR | None -> false in
  let names directory =
    if not (is_dir directory) then []
    else
      let channel = Unix.opendir directory in
      Fun.protect ~finally:(fun () -> Unix.closedir channel) (fun () ->
        let rec read acc =
          match Unix.readdir channel with
          | "." | ".." -> read acc
          | name -> read (name :: acc)
          | exception End_of_file -> List.sort String.compare acc
        in
        read [])
  in
  match
    let specs_directory = specs_dir () in
    let results_directory = tlc_results_dir () in
    let children = names specs_directory in
    let subdirs = children
        |> List.filter (fun name -> is_dir (Filename.concat specs_directory name)) in
    let watch_subdirs = children |> List.filter (fun name ->
      let path = Filename.concat specs_directory name in
      match Unix.lstat path with
      | status -> status.st_kind = Unix.S_LNK || status.st_kind = Unix.S_DIR
      | exception Unix.Unix_error ((Unix.ENOENT | Unix.ENOTDIR), _, _) -> false) in
    let entries = subdirs |> List.concat_map (fun sub ->
      names (Filename.concat specs_directory sub)
      |> List.filter is_tla_file
      |> List.map (entry_for_file ~root:specs_directory ~sub
          ~exists:(fun path -> Option.is_some (stat path))
          ~mtime:(fun path -> match stat path with Some status -> status.st_mtime | None -> 0.0))) in
    let cfgs = entries |> List.concat_map (fun (spec : spec_entry) ->
      cfg_entries_for_spec spec |> List.map (fun (name, stem) ->
        Filename.concat (Filename.concat specs_directory (Filename.dirname spec.path)) name,
        log_path_for_cfg ~results_dir:results_directory stem)) in
    Ok {
      specs_directory; results_directory;
      spec_directories = List.map (Filename.concat specs_directory) watch_subdirs;
      spec_files = List.map (fun (spec : spec_entry) -> Filename.concat specs_directory spec.path) entries;
      cfg_files = entries |> List.concat_map (fun (spec : spec_entry) ->
        let directory = Filename.concat specs_directory (Filename.dirname spec.path) in
        let clean, buggy = companion_paths ~directory spec.name in
        [ clean; buggy ]);
      expected_log_files = List.map snd cfgs |> List.sort_uniq String.compare;
    }
  with
  | result -> result
  | exception Unix.Unix_error (error, _, path) -> Error { path; error }
;;
