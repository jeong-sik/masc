open Json_decode_fields
open Wire_common
open Result.Syntax

type outcome =
  | Removed of string
  | Not_declared
  | Absent
  | Already_detached
  | Another_instance
  | Changed_during_cleanup
  | Recheck_failed

let decode ~instance_id json =
  let* _, body = unwrap_v2_or_raw json in
  let* actual = required_nonblank_string body "instance_id" in
  if not (String.equal actual instance_id) then Error "Detach receipt names a different worker"
  else
    let* declaration = required_object_field body "declaration" in
    let* outcome = required_string_field declaration "outcome" in
    match outcome with
    | "not_declared" -> Ok Not_declared
    | "removed" ->
        let+ path = required_nonblank_string declaration "path" in
        Removed path
    | "absent" -> Ok Absent
    | "kept" ->
        let* reason = required_string_field declaration "reason" in
        (match reason with
         | "instance_already_detached" -> Ok Already_detached
         | "applied_by_another_instance" -> Ok Another_instance
         | "changed_during_cleanup" -> Ok Changed_during_cleanup
         | "recheck_failed" -> Ok Recheck_failed
         | _ -> Error "Unknown reason the Add-on declaration was kept")
    | _ -> Error "Unknown Add-on declaration outcome"

type file_outcome = Durable | Unconfirmed | Owner_recheck of { durable : bool }

let remove_body (file : Masc_tui_core.Nav.addon_file) =
  `Assoc [ "mode", `String "remove";
           "file_name", `String (Filename.basename file.source_path);
           "expected_source_revision", `String file.source_revision ]

let decode_removal (file : Masc_tui_core.Nav.addon_file) json =
  let* _, body = unwrap_v2_or_raw json in
  let* document = required_object_field body "document" in
  let* source_path = required_string_field document "source_path" in
  let* source_revision = required_string_field document "source_revision" in
  let* installation_id = required_string_field document "installation_id" in
  let* write = required_object_field body "write" in
  let* state = required_string_field write "state" in
  let* durability = required_string_field write "durability" in
  let* owner_check = optional_bool_field write "owner_recheck_required" in
  if not (String.equal installation_id file.installation_id
          && String.equal source_path file.source_path
          && String.equal source_revision file.source_revision
          && String.equal state "removed")
  then Error "The server did not confirm removing the selected declaration"
  else match durability with
    | "durable" when owner_check = Some true -> Ok (Owner_recheck {durable=true})
    | "unconfirmed" when owner_check = Some true -> Ok (Owner_recheck {durable=false})
    | "durable" -> Ok Durable
    | "unconfirmed" -> Ok Unconfirmed
    | _ -> Error "Unknown Add-on removal durability"
