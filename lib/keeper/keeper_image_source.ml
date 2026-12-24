let lane_fields = [ "instance_id"; "seq"; "evidence_uri" ]

let sandbox_path input =
  let absent name = Option.is_none (Json_util.assoc_member_opt name input) in
  match Json_util.assoc_member_opt "path" input with
  | Some (`String path)
    when String.trim path <> "" && List.for_all absent ("artifact" :: "attachment_id" :: lane_fields)
    ->
    Some path
  | Some
      ( `Assoc (_ : (string * Yojson.Safe.t) list)
      | `Bool (_ : bool)
      | `Float (_ : float)
      | `Int (_ : int)
      | `Intlit (_ : string)
      | `List (_ : Yojson.Safe.t list)
      | `Null
      | `String (_ : string) )
  | None ->
    None
;;
