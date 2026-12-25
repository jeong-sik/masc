module Record = Keeper_microvm_volume_record
module Names = Keeper_sandbox_microvm_work_volume

type claims =
  { paths : string list
  ; departed : string list
  }

type question =
  | Shared of
      { volume : string
      ; others : string list
      }
  | Moved of
      { volume : string
      ; from : string
      }
  | Removed_keeper of
      { volume : string
      ; must_copy : bool
      }
  | Copy_unfinished of
      { source : string
      ; source_present : bool
      ; can_keep : bool
      }

type decision =
  | Use of string
  | Make of string
  | Ask of question
  | Gone of string
  | Unknown of string

let answers = function
  | Shared _ -> [ Record.Copy; Record.Start_empty; Record.Keep ]
  | Moved _ | Removed_keeper { must_copy = true; _ } -> [ Record.Copy; Record.Start_empty ]
  | Removed_keeper { must_copy = false; _ } -> [ Record.Keep; Record.Start_empty ]
  | Copy_unfinished { source_present; can_keep; _ } ->
    if not source_present
    then [ Record.Start_empty ]
    else if can_keep
    then [ Record.Copy; Record.Start_empty; Record.Keep ]
    else [ Record.Copy; Record.Start_empty ]
;;

let mem volume = List.exists (String.equal volume)

(* Every volume the record knows of, whatever it says about it. *)
let recorded volume = function
  | None -> false
  | Some { Record.used; copying_to; leftovers; _ } ->
    Option.fold ~none:false ~some:(fun used -> String.equal used.Record.volume volume) used
    || Option.fold ~none:false ~some:(String.equal volume) copying_to
    || List.exists (fun row -> String.equal row.Record.left_volume volume) leftovers
;;

let new_volume ~base_path ~keeper_name ~listed =
  let open Result.Syntax in
  let free volume = not (mem volume listed) in
  let rec numbered number =
    let* volume = Names.numbered_work_volume_name ~base_path ~keeper_name ~number in
    if free volume then Ok volume else numbered (number + 1)
  in
  let* own = Names.scoped_work_volume_name ~base_path ~keeper_name in
  if free own then Ok own else numbered 1
;;

(* An empty volume, unless a version that does not read the record has already
   started this Keeper on the workspace's own one. *)
let own_or_new ~base_path ~keeper_name ~listed record =
  let open Result.Syntax in
  let* own = Names.scoped_work_volume_name ~base_path ~keeper_name in
  if mem own listed && not (Record.withheld record ~volume:own)
  then Ok (Use own)
  else
    let* volume = new_volume ~base_path ~keeper_name ~listed in
    Ok (Make volume)
;;

let on_legacy ~base_path ~legacy ~shared_with ~legacy_claims =
  match legacy_claims () with
  | Error detail -> Unknown detail
  | Ok { paths; departed } ->
    let known = Record.workspace_of ~base_path :: (departed @ shared_with) in
    (match List.filter (fun path -> not (mem path known)) paths with
     | [] -> Use legacy
     | others -> Ask (Shared { volume = legacy; others = List.sort_uniq String.compare others }))
;;

let on_recorded_volume
      ~base_path ~keeper_name ~created_at ~listed ~legacy ~legacy_claims
      record { Record.volume; keeper_created_at; state }
  =
  let present = mem volume listed in
  let is_legacy = String.equal volume legacy in
  (* The older name has no workspace in it, so it stays right after a move. *)
  let moved =
    (not is_legacy)
    && not (String.equal record.Record.workspace (Record.workspace_of ~base_path))
  in
  let own_or_new () = own_or_new ~base_path ~keeper_name ~listed (Some record) in
  if not (String.equal keeper_created_at created_at)
  then (
    let open Result.Syntax in
    if present
    then Ok (Ask (Removed_keeper { volume; must_copy = moved }))
    else
      (* The recorded volume is gone. One of this workspace's own name may still
         be the removed Keeper's, or this one's from an older version. *)
      let* own = Names.scoped_work_volume_name ~base_path ~keeper_name in
      if mem own listed && not (Record.left_behind (Some record) ~volume:own)
      then Ok (Ask (Removed_keeper { volume = own; must_copy = false }))
      else own_or_new ())
  else
    match record.Record.copying_to, state with
    | Some _, (Record.Making | Record.In_use) ->
      if moved && present
      then Ok (Ask (Moved { volume; from = record.Record.workspace }))
      else
        Ok
          (Ask
             (Copy_unfinished
                { source = volume; source_present = present; can_keep = not moved }))
    | None, Record.Making when not present ->
      if moved then own_or_new () else Ok (Make volume)
    | None, Record.In_use when not present -> Ok (Gone volume)
    | None, (Record.Making | Record.In_use) ->
      if moved
      then Ok (Ask (Moved { volume; from = record.Record.workspace }))
      else if is_legacy
      then Ok (on_legacy ~base_path ~legacy ~shared_with:record.Record.shared_with ~legacy_claims)
      else Ok (Use volume)
;;

let decide ~base_path ~keeper_name ~created_at ~record ~listed ~legacy_claims =
  let open Result.Syntax in
  let decided =
    let* record = record in
    let* listed = listed in
    let* legacy = Names.work_volume_name ~keeper_name in
    match
      List.find_opt
        (fun volume ->
           Names.is_copy_work_volume_name ~base_path ~keeper_name volume
           && not (recorded volume record))
        listed
    with
    | Some volume ->
      Error
        (Printf.sprintf
           "volume %s is a copy made for this Keeper, and its record does not name it" volume)
    | None ->
      (match record, Record.of_this_folder ~base_path record with
       | None, (Some _ | None) ->
         let* own = Names.scoped_work_volume_name ~base_path ~keeper_name in
         if mem own listed
         then Ok (Use own)
         else if mem legacy listed
         then Ok (on_legacy ~base_path ~legacy ~shared_with:[] ~legacy_claims)
         else Ok (Make own)
       (* A copied folder: every volume its record names is the original's. *)
       | Some _, None -> own_or_new ~base_path ~keeper_name ~listed None
       | Some _, Some record ->
         (match record.Record.removal, record.Record.used with
          (* Its removal stopped before this Keeper was gone. *)
          | Record.Unfinished, Some used when String.equal used.Record.keeper_created_at created_at ->
            on_recorded_volume ~base_path ~keeper_name ~created_at ~listed ~legacy
              ~legacy_claims { record with Record.removal = Record.Settled } used
          | Record.Unfinished, (Some _ | None) | Record.Settled, None ->
            own_or_new ~base_path ~keeper_name ~listed (Some record)
          | Record.Settled, Some used ->
            on_recorded_volume ~base_path ~keeper_name ~created_at ~listed ~legacy
              ~legacy_claims record used))
  in
  match decided with
  | Ok decision -> decision
  | Error detail -> Unknown detail
;;
