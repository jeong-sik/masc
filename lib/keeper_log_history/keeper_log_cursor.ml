type stamp = { size : int; modified : float; changed : float }

type t =
  { scope : string
  ; inventory : string
  ; active : stamp option
  ; generation : int option
  ; before : int
  }

let hash json =
  Agent_core_sha256.(digest_string (Yojson.Safe.to_string json) |> to_hex)

let scope ~current_path ~trace_id ~turn_id ~limit =
  hash (`List [`String current_path; `String trace_id;
               (match turn_id with None -> `Null | Some turn -> `Int turn); `Int limit])

let stamp stats =
  { size = stats.Unix.st_size; modified = stats.Unix.st_mtime; changed = stats.Unix.st_ctime }

let stamp_json value = `List [`Int value.size; `Float value.modified; `Float value.changed]

let inventory files =
  files |> List.map (fun ((segment : Keeper_log_rotation.segment), stats) ->
    `List [`String segment.filename; `Int stats.Unix.st_dev; `Int stats.Unix.st_ino;
           (match segment.backup with None -> `Null | Some _ -> stamp_json (stamp stats))])
  |> fun rows -> hash (`List rows)

let still_current previous current =
  match previous, current with
  | None, None -> true
  | Some prior, Some stats ->
    stats.Unix.st_size > prior.size || stamp stats = prior
  | Some _, None | None, Some _ -> false

let make ~scope ~inventory ~active ~generation ~before = { scope; inventory; active; generation; before }

let encode c =
  let fields = `List [`String "runtime-trace/v1"; `String c.scope; `String c.inventory;
                      (match c.active with None -> `Null | Some st -> stamp_json st);
                      (match c.generation with None -> `Null | Some n -> `Int n); `Int c.before] in
  Base64.encode_string ~pad:false ~alphabet:Base64.uri_safe_alphabet (Yojson.Safe.to_string fields)

let decode encoded =
  let ( let* ) = Option.bind in
  let digest s = String.length s = 64
                 && String.for_all (function '0'..'9' | 'a'..'f' -> true | _ -> false) s in
  let* raw = Result.to_option (Base64.decode ~pad:false ~alphabet:Base64.uri_safe_alphabet encoded) in
  match Yojson.Safe.from_string raw with
  | `List [`String "runtime-trace/v1"; `String scope; `String inventory; active; generation; `Int before]
    when digest scope && digest inventory && before >= 0 ->
    let* active = match active with
      | `Null -> Some None
      | `List [`Int size; `Float modified; `Float changed]
        when size >= 0 && Float.is_finite modified && Float.is_finite changed ->
        Some (Some { size; modified; changed })
      | _ -> None in
    let* generation = match generation with
      | `Null -> Some None | `Int n when n > 0 -> Some (Some n) | _ -> None in
    let c = { scope; inventory; active; generation; before } in
    if String.equal encoded (encode c) then Some c else None
  | _ | exception Yojson.Json_error _ -> None
