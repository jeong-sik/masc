open Json_decode_fields
open Wire_common
open Result.Syntax

type outcome =
  | Removed of string
  | Not_declared
  | Absent
  | Already_detached
  | Another_instance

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
         | _ -> Error "Unknown reason the Add-on declaration was kept")
    | _ -> Error "Unknown Add-on declaration outcome"
