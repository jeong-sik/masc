open Result.Syntax
open Keeper_tool_filesystem_runtime_shared
open Keeper_tool_filesystem_runtime_write_types
open Keeper_tool_filesystem_runtime_write_target
module Place = Keeper_host_write_place

type content =
  { source : Keeper_write_content.t
  ; bytes : string
  }

let with_parents (place : Place.t) ~mode ~prepared ~args consume =
  match prepared with
  | Some prepared ->
    Keeper_prepared_file.Write.with_parents
      ~operation:mode
      ~config:place.caller.config
      ~meta:place.caller.meta
      ~args
      ~confined:place.confined
      prepared
      consume
  | None -> with_confined_write_parent place.confined consume
;;

let written (place : Place.t) ~mode ~evidence { source = _; bytes } =
  let mode = fs_write_mode_to_string mode in
  Log.Keeper.info
    "WRITE_AUDIT: keeper=%s fs_edit path=%s mode=%s bytes=%d"
    (Place.keeper_name place)
    place.target
    mode
    (String.length bytes);
  Write_succeeded
    { payload =
        `Assoc
          ([ "ok", `Bool true
           ; "path", `String place.shown
           ; "mode", `String mode
           ; "bytes_written", `Int (String.length bytes)
           ]
           @ Place.via_fields place)
    ; file_change_evidence = evidence
    ; file_target = Keeper_file_target.changed place.confined evidence
    }
;;

let publish (place : Place.t) ~mode ~evidence ~gate_effect content write =
  let input =
    Keeper_tool_filesystem_runtime_write_gate.file_write_gate_input
      ~effect_json:(Keeper_alerting_path.path_effect_to_yojson gate_effect)
      ~requested_target:place.target
      ~content_source:content.source
      ~content:content.bytes
      ()
  in
  Keeper_host_write_gate.when_allowed place ~input
  @@ fun () ->
  Keeper_host_write_commit.publish place write ~written:(fun () ->
    written place ~mode ~evidence content)
;;

(* The directories that are missing are made first, inside the same recovery
   lane as the file. *)
let below_made_parents (place : Place.t) ~parent_dir ~missing_parents put =
  Recovery_guarded
    (fun recovery ->
      Keeper_tool_filesystem_runtime_created_directory.with_created_parent_directories
        ~on_interrupted:
          (Keeper_tool_filesystem_runtime_created_directory_report
           .observe_created_directory_commit
             ~keeper_name:(Place.keeper_name place)
             ~target:place.target)
        ~permissions:created_directory_permissions
        parent_dir
        missing_parents
      @@ fun ~created_parents parent ->
      put ~recovery ~parent
      |> Result.map_error (fun error -> Content_write_capability { error; created_parents }))
;;

let overwrite caller ~raw_path ~prepared ~args content =
  Place.at caller ~endpoint:Keeper_alerting_path.Lexical_entry ~raw_path
  @@ fun place ->
  with_parents place ~mode:Overwrite ~prepared ~args
  @@ fun ~root_dir:_ ~parent_dir ~parent_components ~missing_parents ~leaf ->
  let* parent = Place.parent_scope ~parent_dir ~parent_components ~missing_parents in
  let* result_file_permissions =
    match missing_parents with
    | [] -> replacement_file_permissions ~parent_dir ~leaf
    | _ :: _ -> Ok created_file_permissions
  in
  let* replacement =
    Keeper_alerting_path.atomic_replace_effect
      ~parent
      ~result_file_permissions
      place.confined
    |> Place.projected
  in
  let target = Keeper_alerting_path.capability_publication_target replacement in
  Ok
    (publish
       place
       ~mode:Overwrite
       ~evidence:(Some (Keeper_file_change_evidence.written content.bytes))
       ~gate_effect:(Keeper_alerting_path.publication_gate_effect replacement)
       content
       (below_made_parents place ~parent_dir ~missing_parents (fun ~recovery ~parent ->
          Fs_compat.replace_capability_file ~recovery ~parent ~target content.bytes)))
;;

let publish_append place = publish place ~mode:Append ~evidence:None

(* The file to append to is not there: the write makes it, and fails if somebody
   else made it first. *)
let append_to_a_new_file
      (place : Place.t)
      content
      ~parent_dir
      ~parent_components
      ~missing_parents
  =
  let* parent = Place.parent_scope ~parent_dir ~parent_components ~missing_parents in
  let* creation =
    Keeper_alerting_path.create_entry_exclusive_effect
      ~parent
      ~result_file_permissions:created_file_permissions
      place.confined
    |> Place.projected
  in
  let target = Keeper_alerting_path.capability_publication_target creation in
  Ok
    (publish_append
       place
       ~gate_effect:(Keeper_alerting_path.publication_gate_effect creation)
       content
       (below_made_parents place ~parent_dir ~missing_parents (fun ~recovery ~parent ->
          Fs_compat.create_capability_file_exclusive ~recovery ~parent ~target content.bytes)))
;;

let append_to_the_open_file (place : Place.t) content file =
  let stat = Fs_compat.capability_append_file_stat file in
  if stat.kind <> `Regular_file
  then Error "filesystem append target is not a regular file"
  else
    let* gate_effect =
      Keeper_alerting_path.append_pinned_resource_effect place.confined stat
      |> Place.projected
    in
    Ok
      (publish_append
         place
         ~gate_effect
         content
         (Recovery_independent
            (fun () ->
              Keeper_tool_filesystem_runtime_append.append_capability
                ~on_cancelled:
                  (Keeper_tool_filesystem_runtime_append.observe_append_write_outcome
                     ~keeper_name:(Place.keeper_name place)
                     ~target:place.target)
                file
                content.bytes)))
;;

let not_opened (place : Place.t) error =
  Keeper_tool_filesystem_runtime_append.observe_capability_append_open_error
    ~keeper_name:(Place.keeper_name place)
    ~target:place.target
    error;
  Write_failed
    { payload =
        Keeper_tool_filesystem_runtime_append.capability_append_open_error_payload
          ~target:place.shown
          error
    ; class_ = Tool_result.Runtime_failure
    }
;;

let append caller ~raw_path ~prepared ~args content =
  Place.at caller ~endpoint:Keeper_alerting_path.Follow_referent ~raw_path
  @@ fun place ->
  with_parents place ~mode:Append ~prepared ~args
  @@ fun ~root_dir ~parent_dir ~parent_components ~missing_parents ~leaf:_ ->
  let to_a_new_file () =
    append_to_a_new_file place content ~parent_dir ~parent_components ~missing_parents
  in
  let endpoint = Keeper_alerting_path.confined_endpoint_components place.confined in
  match missing_parents, Keeper_pinned_directory.split_leaf endpoint with
  | _ :: _, _ -> to_a_new_file ()
  | [], None -> Error "filesystem append endpoint has no writable leaf"
  | [], Some (components, leaf) ->
    with_open_directory_components
      ~on_missing:(fun () -> Error "filesystem append endpoint parent does not exist")
      root_dir
      components
    @@ fun parent ->
    Eio.Switch.run
    @@ fun sw ->
    (match Fs_compat.open_capability_append_file ~sw ~parent ~leaf with
     | Ok file -> append_to_the_open_file place content file
     | Error Fs_compat.Capability_append_open_missing -> to_a_new_file ()
     | Error
         (( Fs_compat.Capability_append_open_invalid_leaf _
          | Fs_compat.Capability_append_open_failed _ ) as error) ->
       Ok (not_opened place error))
;;
