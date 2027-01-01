open Masc_tui_core
open Masc_tui_protocol

module String_map = Map.Make (String)
module String_set = Set.Make (String)

module Folder_key = struct
  type t = {
    keeper : string;
    folder : string;
  }

  let compare a b =
    match String.compare a.keeper b.keeper with
    | 0 -> String.compare a.folder b.folder
    | c -> c

  let equal a b =
    String.equal a.keeper b.keeper && String.equal a.folder b.folder
end

module Folder_map = Map.Make (Folder_key)

type 'a slot_entry = {
  slot : 'a Observed.t;
  generation : int;
}

type checkouts_entry = Wire_keeper_git_changes.work_folders slot_entry

type changes_entry = Wire_keeper_git_changes.folder_changes slot_entry

type keeper_ui_state = {
  opened_folders : String_set.t;
  auto_opened : bool;
  selected_index : int;
}

type t = {
  checkouts : checkouts_entry String_map.t;
  changes : changes_entry Folder_map.t;
  ui : keeper_ui_state String_map.t;
  epoch_generation_floor : int;
  max_generation : int;
}

type apply_result =
  | Applied of t
  | Stale_ignored of t

type list_row =
  | Row_folder of {
      folder : Wire_keeper_git_changes.work_folder;
      opened : bool;
    }
  | Row_uncommitted_file of {
      folder : string;
      file : Wire_keeper_git_changes.uncommitted_kind Wire_keeper_git_changes.changed_file;
    }
  | Row_committed_file of {
      folder : string;
      default_branch : string;
      fork : string;
      file : Wire_keeper_git_changes.change_kind Wire_keeper_git_changes.changed_file;
    }

type checkouts_view_state =
  | Checkouts_pending
  | Checkouts_absent
  | Checkouts_failed of Observed.failure
  | Checkouts_empty_complete
  | Checkouts_empty_incomplete
  | Checkouts_listed of Wire_keeper_git_changes.work_folders

type file_section =
  | Sec_uncommitted
  | Sec_committed

type row_identity =
  | Id_folder of string
  | Id_file of {
      folder : string;
      section : file_section;
      path : string;
    }

let empty_ui =
  {
    opened_folders = String_set.empty;
    auto_opened = false;
    selected_index = 0;
  }

let empty =
  {
    checkouts = String_map.empty;
    changes = Folder_map.empty;
    ui = String_map.empty;
    epoch_generation_floor = 0;
    max_generation = 0;
  }

let ui_for ~keeper t =
  match String_map.find_opt keeper t.ui with
  | Some u -> u
  | None -> empty_ui

let checkouts_for ~keeper t =
  match String_map.find_opt keeper t.checkouts with
  | Some entry -> entry.slot
  | None -> Observed.unreported

let checkouts_view_state ~keeper t =
  match checkouts_for ~keeper t with
  | Observed.Loading _ | Observed.Unreported -> Checkouts_pending
  | Observed.Absent -> Checkouts_absent
  | Observed.Failed failure -> Checkouts_failed failure
  | Observed.Value { data = wf; _ } -> (
      match wf.folders with
      | [] ->
          if wf.complete then Checkouts_empty_complete
          else Checkouts_empty_incomplete
      | _ :: _ -> Checkouts_listed wf)

let changes_for ~keeper ~folder t =
  match Folder_map.find_opt { Folder_key.keeper; folder } t.changes with
  | Some entry -> entry.slot
  | None -> Observed.unreported

let opened_folders_for ~keeper t =
  let ui = ui_for ~keeper t in
  match Observed.to_option (checkouts_for ~keeper t) with
  | Some wf ->
      List.filter_map
        (fun (f : Wire_keeper_git_changes.work_folder) ->
          if String_set.mem f.path ui.opened_folders then Some f.path else None)
        wf.folders
  | None -> String_set.elements ui.opened_folders

let is_folder_open ~keeper ~folder t =
  String_set.mem folder (ui_for ~keeper t).opened_folders

let selected_index_for ~keeper t = (ui_for ~keeper t).selected_index

let next_checkouts_generation ~keeper t =
  let base =
    match String_map.find_opt keeper t.checkouts with
    | Some entry -> Int.max t.epoch_generation_floor entry.generation
    | None -> t.epoch_generation_floor
  in
  base + 1

let next_changes_generation ~keeper ~folder t =
  let base =
    match Folder_map.find_opt { Folder_key.keeper; folder } t.changes with
    | Some entry -> Int.max t.epoch_generation_floor entry.generation
    (* Checkouts can disappear for one scan and come back while a read
       from before pruning is still in flight. *)
    | None -> t.max_generation
  in
  base + 1

let reserve_checkouts ~keeper ~generation ~read t =
  if generation <= t.epoch_generation_floor then t
  else
    let current = String_map.find_opt keeper t.checkouts in
    let prev_gen =
      match current with
      | Some entry -> entry.generation
      | None -> t.epoch_generation_floor
    in
    if generation <= prev_gen then t
    else
      let slot =
        match current with
        | Some entry -> Observed.supersede read entry.slot
        | None -> Observed.reserve read Observed.unreported
      in
      {
        t with
        checkouts = String_map.add keeper { slot; generation } t.checkouts;
        max_generation = Int.max t.max_generation generation;
      }

let reserve_changes ~keeper ~folder ~generation ~read t =
  if generation <= t.epoch_generation_floor then t
  else
    let key = { Folder_key.keeper; folder } in
    let current = Folder_map.find_opt key t.changes in
    let prev_gen =
      match current with
      | Some entry -> entry.generation
      | None -> t.epoch_generation_floor
    in
    if generation <= prev_gen then t
    else
      let slot =
        match current with
        | Some entry -> Observed.supersede read entry.slot
        | None -> Observed.reserve read Observed.unreported
      in
      {
        t with
        changes = Folder_map.add key { slot; generation } t.changes;
        max_generation = Int.max t.max_generation generation;
      }

let target_matches ~active_keeper ~keeper =
  Option.equal String.equal active_keeper (Some keeper)

let known_folder ~keeper ~folder t =
  match Observed.to_option (checkouts_for ~keeper t) with
  | Some wf ->
      List.exists
        (fun (f : Wire_keeper_git_changes.work_folder) ->
          String.equal f.path folder)
        wf.folders
  | None -> true

let awaiting_reply t generation entry =
  generation > t.epoch_generation_floor
  && Int.equal entry.generation generation
  &&
  match entry.slot with
  | Observed.Loading _ | Observed.Value { reading = Reading _; _ } -> true
  | Observed.Absent | Observed.Unreported | Observed.Failed _
  | Observed.Value { reading = Idle | Read_failed _; _ } -> false

let is_current_checkouts ~active_keeper ~keeper ~generation t =
  target_matches ~active_keeper ~keeper
  &&
  match String_map.find_opt keeper t.checkouts with
  | Some entry -> awaiting_reply t generation entry
  | None -> false

let is_current_changes ~active_keeper ~keeper ~folder ~generation t =
  target_matches ~active_keeper ~keeper
  && is_folder_open ~keeper ~folder t
  && known_folder ~keeper ~folder t
  &&
  match Folder_map.find_opt { Folder_key.keeper; folder } t.changes with
  | Some entry -> awaiting_reply t generation entry
  | None -> false

let release_stale_checkouts ~active_keeper ~keeper ~generation t =
  if is_current_checkouts ~active_keeper ~keeper ~generation t then t
  else
    match String_map.find_opt keeper t.checkouts with
    | Some entry when awaiting_reply t generation entry ->
        let slot = Observed.settle Observed.answer_not_ready entry.slot in
        { t with checkouts = String_map.add keeper { entry with slot } t.checkouts }
    | Some _ | None -> t

let release_stale_changes ~active_keeper ~keeper ~folder ~generation t =
  if is_current_changes ~active_keeper ~keeper ~folder ~generation t then t
  else
    let key = { Folder_key.keeper; folder } in
    match Folder_map.find_opt key t.changes with
    | Some entry when awaiting_reply t generation entry ->
        let slot = Observed.settle Observed.answer_not_ready entry.slot in
        { t with changes = Folder_map.add key { entry with slot } t.changes }
    | Some _ | None -> t

let list_rows ~keeper t =
  match Observed.to_option (checkouts_for ~keeper t) with
  | None -> []
  | Some wf ->
      let ui = ui_for ~keeper t in
      List.concat_map
        (fun (folder : Wire_keeper_git_changes.work_folder) ->
          let opened = String_set.mem folder.path ui.opened_folders in
          let head_row = Row_folder { folder; opened } in
          if not opened then [ head_row ]
          else
            match Observed.to_option (changes_for ~keeper ~folder:folder.path t) with
            | None -> [ head_row ]
            | Some fc ->
                let uncommitted_rows =
                  List.map
                    (fun file ->
                      Row_uncommitted_file { folder = folder.path; file })
                    fc.uncommitted.files
                in
                let committed_rows =
                  match fc.committed with
                  | Wire_keeper_git_changes.Since_fork
                      { default_branch; fork; changes } ->
                      List.map
                        (fun file ->
                          Row_committed_file
                            { folder = folder.path; default_branch; fork; file })
                        changes.files
                  | Wire_keeper_git_changes.Nothing_shared _
                  | Wire_keeper_git_changes.Fork_not_fetched _
                  | Wire_keeper_git_changes.Since_unknown ->
                      []
                in
                (head_row :: uncommitted_rows) @ committed_rows)
        wf.folders

let selected_row ~keeper t =
  let rows = list_rows ~keeper t in
  List.nth_opt rows
    (Text_util.clamp_index (List.length rows) (selected_index_for ~keeper t))

let row_identity_of = function
  | Row_folder { folder; _ } -> Id_folder folder.path
  | Row_uncommitted_file { folder; file } ->
      Id_file { folder; section = Sec_uncommitted; path = file.path }
  | Row_committed_file { folder; file; _ } ->
      Id_file { folder; section = Sec_committed; path = file.path }

let equal_file_section a b =
  match a, b with
  | Sec_uncommitted, Sec_uncommitted | Sec_committed, Sec_committed -> true
  | Sec_uncommitted, Sec_committed | Sec_committed, Sec_uncommitted -> false

let equal_row_identity a b =
  match a, b with
  | Id_folder x, Id_folder y -> String.equal x y
  | Id_file x, Id_file y ->
      String.equal x.folder y.folder
      && equal_file_section x.section y.section
      && String.equal x.path y.path
  | Id_folder _, Id_file _ | Id_file _, Id_folder _ -> false

let relocate_selection ~keeper ~before t =
  let ui = ui_for ~keeper t in
  let rows = list_rows ~keeper t in
  let next_index =
    match Option.map row_identity_of (selected_row ~keeper before) with
    | None -> Text_util.clamp_index (List.length rows) ui.selected_index
    | Some prev_id -> (
        match
          List.find_index
            (fun row -> equal_row_identity (row_identity_of row) prev_id)
            rows
        with
        | Some idx -> idx
        | None -> (
            match prev_id with
            | Id_file { folder; _ } -> (
                match
                  List.find_index
                    (fun row ->
                      equal_row_identity (row_identity_of row) (Id_folder folder))
                    rows
                with
                | Some idx -> idx
                | None ->
                    Text_util.clamp_index (List.length rows) ui.selected_index)
            | Id_folder _ ->
                Text_util.clamp_index (List.length rows) ui.selected_index))
  in
  if Int.equal next_index ui.selected_index then t
  else
    { t with ui = String_map.add keeper { ui with selected_index = next_index } t.ui }

let apply_checkouts ~observed_at ~active_keeper ~keeper ~generation
    (wf : Wire_keeper_git_changes.work_folders) t =
  if not (is_current_checkouts ~active_keeper ~keeper ~generation t) then
    Stale_ignored
      (release_stale_checkouts ~active_keeper ~keeper ~generation t)
  else
    match String_map.find_opt keeper t.checkouts with
    | None -> Stale_ignored t
    | Some entry ->
        let slot =
          Observed.settle (Observed.answer ~observed_at wf) entry.slot
        in
        let by_path (folders : Wire_keeper_git_changes.work_folders) =
          List.fold_left
            (fun acc (f : Wire_keeper_git_changes.work_folder) ->
              String_map.add f.path f.head acc)
            String_map.empty folders.folders
        in
        let previous =
          Option.fold ~none:String_map.empty ~some:by_path
            (Observed.to_option entry.slot)
        in
        let listed = by_path wf in
        let prev_ui = ui_for ~keeper t in
        let pruned_open =
          String_set.filter (fun path -> String_map.mem path listed)
            prev_ui.opened_folders
        in
        (* A different branch at the same path retires both the cached
           rows and any read started against the old branch. The open
           folder will request its new rows when this answer lands. *)
        let changes =
          Folder_map.filter
            (fun (key : Folder_key.t) _ ->
              (not (String.equal key.keeper keeper))
              ||
              match String_map.find_opt key.folder previous,
                    String_map.find_opt key.folder listed with
              | Some old_head, Some head ->
                  Wire_keeper_git_changes.equal_work_folder_head old_head head
              | None, _ | Some _, None -> false)
            t.changes
        in
        let opened_folders, auto_opened =
          if prev_ui.auto_opened then (pruned_open, true)
          else
            match wf.folders with
            | [ single ] -> (String_set.singleton single.path, true)
            | [] -> (pruned_open, false)
            | _ :: _ :: _ -> (pruned_open, true)
        in
        let next_ui = { prev_ui with opened_folders; auto_opened } in
        let next =
          {
            t with
            checkouts = String_map.add keeper { entry with slot } t.checkouts;
            changes;
            ui = String_map.add keeper next_ui t.ui;
          }
          |> relocate_selection ~keeper ~before:t
        in
        Applied next

let fail_checkouts ~active_keeper ~keeper ~generation ~settle t =
  if not (is_current_checkouts ~active_keeper ~keeper ~generation t) then
    Stale_ignored
      (release_stale_checkouts ~active_keeper ~keeper ~generation t)
  else
    match String_map.find_opt keeper t.checkouts with
    | None -> Stale_ignored t
    | Some entry ->
        let slot = settle entry.slot in
        Applied
          {
            t with
            checkouts = String_map.add keeper { entry with slot } t.checkouts;
          }

let apply_changes ~observed_at ~active_keeper ~keeper ~folder ~generation
    (fc : Wire_keeper_git_changes.folder_changes) t =
  if not (is_current_changes ~active_keeper ~keeper ~folder ~generation t) then
    Ok
      (Stale_ignored
         (release_stale_changes ~active_keeper ~keeper ~folder ~generation t))
  else if not (String.equal fc.root folder) then
    Error "git changes: the answer names a different checkout"
  else
    let key = { Folder_key.keeper; folder } in
    match Folder_map.find_opt key t.changes with
    | None -> Ok (Stale_ignored t)
    | Some entry ->
        let slot =
          Observed.settle (Observed.answer ~observed_at fc) entry.slot
        in
        let next =
          {
            t with
            changes = Folder_map.add key { entry with slot } t.changes;
          }
          |> relocate_selection ~keeper ~before:t
        in
        Ok (Applied next)

let fail_changes ~active_keeper ~keeper ~folder ~generation ~settle t =
  if not (is_current_changes ~active_keeper ~keeper ~folder ~generation t) then
    Stale_ignored
      (release_stale_changes ~active_keeper ~keeper ~folder ~generation t)
  else
    let key = { Folder_key.keeper; folder } in
    match Folder_map.find_opt key t.changes with
    | None -> Stale_ignored t
    | Some entry ->
        let slot = settle entry.slot in
        Applied
          {
            t with
            changes = Folder_map.add key { entry with slot } t.changes;
          }

let toggle_folder ~keeper ~folder t =
  let ui = ui_for ~keeper t in
  let was_open = String_set.mem folder ui.opened_folders in
  let opened_folders =
    if was_open then String_set.remove folder ui.opened_folders
    else String_set.add folder ui.opened_folders
  in
  let changes, max_generation =
    if not was_open then (t.changes, t.max_generation)
    else
      let key = { Folder_key.keeper; folder } in
      match Folder_map.find_opt key t.changes with
      | None -> (t.changes, t.max_generation)
      | Some entry ->
          let next_gen =
            Int.max t.epoch_generation_floor entry.generation + 1
          in
          let slot = Observed.settle Observed.answer_not_ready entry.slot in
          ( Folder_map.add key { slot; generation = next_gen } t.changes
          , Int.max t.max_generation next_gen )
  in
  let next_ui = { ui with opened_folders; auto_opened = true } in
  let next =
    { t with changes; max_generation; ui = String_map.add keeper next_ui t.ui }
    |> relocate_selection ~keeper ~before:t
  in
  (next, not was_open)

let move_selection ~keeper ~delta t =
  let ui = ui_for ~keeper t in
  let len = List.length (list_rows ~keeper t) in
  let selected_index = Text_util.clamp_index len (ui.selected_index + delta) in
  { t with ui = String_map.add keeper { ui with selected_index } t.ui }

let mark_stale_all t =
  {
    t with
    checkouts =
      String_map.map
        (fun entry -> { entry with slot = Observed.invalidate entry.slot })
        t.checkouts;
    changes =
      Folder_map.map
        (fun entry -> { entry with slot = Observed.invalidate entry.slot })
        t.changes;
  }

let leave_old_epoch t =
  let floor = Int.max t.epoch_generation_floor (t.max_generation + 1) in
  {
    checkouts = String_map.empty;
    changes = Folder_map.empty;
    ui = String_map.empty;
    epoch_generation_floor = floor;
    max_generation = floor;
  }
