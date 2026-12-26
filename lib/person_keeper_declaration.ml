(* The declaration of a person's Keeper (RFC a-persons-keeper-runs-on-the-
   engine, S2 / stack A3-2). The .mli says what each value is for; this file
   only spells them, renders them and writes them. *)

module Persistence = Keeper_turn_up_config_persistence
module Profile = Keeper_types_profile

open Result.Syntax

type activation_mode =
  | On_demand
  | Autonomous

let default_activation_mode = On_demand

let engine_mode = function
  | On_demand -> Keeper_activation_mode.On_demand
  | Autonomous -> Keeper_activation_mode.Autonomous
;;

let activation_mode_of_string text =
  match Keeper_activation_mode.of_string text with
  | Some Keeper_activation_mode.On_demand -> Some On_demand
  | Some Keeper_activation_mode.Autonomous -> Some Autonomous
  | Some Keeper_activation_mode.Manual | None -> None
;;

let sandbox_profile = "docker"
let sandbox_image = "base"
let network_mode = "inherit"

let default_instructions =
  {|너는 이 사람의 Keeper 다. 주인이 보낸 메시지에 답한다.
주인은 너를 자기 계정의 Runtime 으로 돌린다. MASC 도구도, 파일·명령·웹 도구도 없다.
답할 수 없으면 답할 수 없다고 말한다. 없는 근거를 지어내지 않는다.|}
;;

(* The engine tells the model its engine name, which its owner never chose. *)
let named keeper_id instructions =
  Printf.sprintf
    "주인이 지은 너의 이름은 `%s` 다.\n\n%s"
    (Authz_types.Keeper_id.to_string keeper_id)
    instructions
;;

type choice =
  { activation_mode : activation_mode option
  ; instructions : string option
  }

type t =
  { choice : choice
  ; content : string
  ; loaded : Profile.keeper_profile_defaults
  }

let written_for_a_person content =
  match Keeper_toml_loader.parse_toml content with
  | Ok doc ->
    Keeper_toml_loader.toml_bool_opt doc (Keeper_toml_key.full_name Owned_by_person)
    |> Option.value ~default:false
  | Error _ -> false
;;

let render ~keeper_id { activation_mode; instructions } =
  let activation_mode =
    engine_mode (Option.value activation_mode ~default:default_activation_mode)
  in
  let instructions =
    named keeper_id (Option.value instructions ~default:default_instructions)
  in
  Otoml.Printer.to_string
    (Otoml.TomlTable
       [ ( "keeper"
         , Otoml.TomlTable
             [ snd (Keeper_toml_key.table_and_key Owned_by_person), Otoml.TomlBoolean true
             ; ( "activation_mode"
               , Otoml.TomlString (Keeper_activation_mode.to_string activation_mode) )
             ; "sandbox_profile", Otoml.TomlString sandbox_profile
             ; "sandbox_image", Otoml.TomlString sandbox_image
             ; "network_mode", Otoml.TomlString network_mode
             ; "instructions", Otoml.TomlString instructions
             (* The subtable goes last: a TOML key printed after a subtable
                header belongs to that subtable, so [instructions] above would
                otherwise be read as [keeper.tools.instructions]. *)
             ; ( "tools"
               , Otoml.TomlTable
                   [ ( "native"
                     , Otoml.TomlString
                         (Runtime_native_tools.to_string Runtime_native_tools.Native_none) )
                   ; "masc_enabled", Otoml.TomlBoolean false
                   ] )
             ] ) ])
;;

(* The log draws the file's name later, and the loader only asks that the name
   and the file agree. *)
let unnamed_path = "person-keeper.toml"

let make ~keeper_id choice =
  let content = render ~keeper_id choice in
  match Profile.materialization_defaults_of_content ~path:unnamed_path content with
  | Ok loaded -> Ok { choice; content; loaded }
  | Error { Profile.detail; keeper_path = _; failing_path = _; kind = _ } -> Error detail
;;

let content declaration = declaration.content

(* --- writing it ------------------------------------------------------- *)

type outcome =
  | Created
  | Already_present

type error =
  | Name_not_a_file_component of string
  | Path_unreadable of { path : string; reason : string }
  | Path_escapes_base_path of { path : string; base_path : string }
  | Read_failed of { path : string; reason : string }
  | Other_values_present of { path : string }
  | Write_failed of { path : string; reason : string }

let error_message = function
  | Name_not_a_file_component name ->
    Printf.sprintf "%S is not a single path component" name
  | Path_unreadable { path; reason } ->
    Printf.sprintf "cannot resolve %s: %s" path reason
  | Path_escapes_base_path { path; base_path } ->
    Printf.sprintf "%s is outside %s" path base_path
  | Read_failed { path; reason } ->
    Printf.sprintf "cannot read %s: %s" path reason
  | Other_values_present { path } ->
    Printf.sprintf "%s has other values than the owner chose" path
  | Write_failed { path; reason } -> Printf.sprintf "writing %s failed: %s" path reason
;;

let name_is_a_component name =
  String.trim name = name
  && (not (String.equal name ""))
  && (not (String.equal name "."))
  && (not (String.equal name ".."))
  && (not (String.contains name '/'))
  && not (String.contains name '\\')
  && not (String.contains name '\000')
;;

let path_for ~base_path ~engine_name =
  if not (name_is_a_component engine_name)
  then Error (Name_not_a_file_component engine_name)
  else Ok (Config_dir_resolver.keeper_toml_path_for_base_path ~base_path engine_name)
;;

(* An engine name comes from the authorization log. A link must not make
   that name read a different Keeper's instructions into a person's chat. *)
let read ~base_path path =
  let failed reason = Error (Read_failed { path; reason }) in
  match Fs_compat.load_owned_regular_file_with_snapshot ~single_link:true ~ownership_root:base_path path with
  | Error error -> failed (Fs_compat.owned_regular_file_read_error_to_string error)
  | Ok None -> failed "no declaration"
  | Ok (Some file) ->
    (match Profile.materialization_defaults_of_content ~path file.content with
     | Ok defaults -> Ok defaults
     | Error error -> failed (Keeper_types_profile_toml.keeper_toml_error_kind_to_string error.kind))
;;

let instructions ~base_path ~engine_name =
  let* path = path_for ~base_path ~engine_name:(Authz_types.Engine_name.to_string engine_name) in
  let* defaults = read ~base_path path in
  match defaults.instructions with
  | Some text -> Ok text
  | None -> Error (Read_failed { path; reason = "missing Keeper instructions" })
;;

let make_directory path =
  let failed reason = Error (Write_failed { path; reason }) in
  match Fs_compat.mkdir_p (Filename.dirname path) with
  | () -> Ok ()
  | exception Sys_error reason -> failed reason
  | exception Unix.Unix_error (error, _, _) -> failed (Unix.error_message error)
;;

(* The resolved directory must be [base_path] itself or a directory below it.
   [Unix.realpath] is what makes this a check on the file system rather than on
   the string: a [keepers] directory that is a symlink out of the base path is
   refused here. *)
let inside_base_path ~base_path path =
  match Unix.realpath base_path, Unix.realpath (Filename.dirname path) with
  | exception Unix.Unix_error (error, _, _) ->
    Error (Path_unreadable { path; reason = Unix.error_message error })
  | exception Sys_error reason -> Error (Path_unreadable { path; reason })
  | base, dir ->
    let base_len = String.length base in
    if
      String.equal dir base
      || (String.length dir > base_len
          && String.equal (String.sub dir 0 base_len) base
          && Char.equal dir.[base_len] '/')
    then Ok ()
    else Error (Path_escapes_base_path { path; base_path })
;;

(* A value the owner did not choose accepts what the file has. *)
let has_the_choice_of { choice; loaded; content = _ } (held : Profile.keeper_profile_defaults) =
  (Option.is_none choice.activation_mode || held.activation_mode = loaded.activation_mode)
  && (Option.is_none choice.instructions
      || Option.equal String.equal held.instructions loaded.instructions)
;;

(* What is on disk decides. A commit that lost a race says what it found, and
   that is decided the same way. *)
let rec settle ~base_path ~engine_name ~path declaration (observed : Persistence.config_revision) =
  match observed.manifest with
  | Persistence.Sha256 (_ : string) ->
    (match read ~base_path path with
     | Error _ as error -> error
     | Ok held when has_the_choice_of declaration held -> Ok Already_present
     | Ok (_ : Profile.keeper_profile_defaults) -> Error (Other_values_present { path }))
  | Persistence.Missing ->
    (match
       Persistence.commit_declaration_at_base_path
         ~expected_revision:observed
         ~base_path
         ~keeper_name:engine_name
         ~content:declaration.content
         ~publish:(fun (_ : Persistence.outcome) (_ : Persistence.config_revision) -> ())
         ()
     with
     | Ok { Persistence.value = (); warnings } ->
       List.iter
         (fun warning ->
            Log.Keeper.warn
              "the declaration of %s was written with a warning: %s"
              engine_name
              (Yojson.Safe.to_string (Persistence.warning_to_yojson warning)))
         warnings;
       Ok Created
     | Error
         (Persistence.Configuration_error
           (Persistence.Revision_conflict { observed; expected = _ })) ->
       settle ~base_path ~engine_name ~path declaration observed
     | Error
         (( Persistence.Invalid_keeper_name _
          | Persistence.Invalid_declaration _
          | Persistence.Configuration_error
              ( Persistence.Io_error _
              | Persistence.Group_refused _
              | Persistence.Reconciliation_required _
              | Persistence.Composite_reconciliation_required _
              | Persistence.Publication_exception _ ) ) as error) ->
       Error (Write_failed { path; reason = Persistence.declaration_error_to_string error }))
;;

let commit ~base_path ~engine_name declaration =
  let* path = path_for ~base_path ~engine_name in
  let* () = make_directory path in
  let* () = inside_base_path ~base_path path in
  let* observed =
    Persistence.current_config_revision_at_base_path ~base_path ~keeper_name:engine_name
    |> Result.map_error (fun reason -> Read_failed { path; reason })
  in
  settle ~base_path ~engine_name ~path declaration observed
;;
