type offset = int

let parse_offset ~detailed ~named query =
  let invalid = Error "offset must be one nonnegative decimal integer for a detailed roster without name" in
  match List.filter (fun (key, _) -> String.equal key "offset") query with
  | [] -> Ok None
  | [ (_, [ raw ]) ] when detailed && not named
      && String.for_all (function '0' .. '9' -> true | _ -> false) raw ->
      (match int_of_string_opt raw with
       | Some n when n >= 0 -> Ok (Some n)
       | Some _ | None -> invalid)
  | _ -> invalid

type t =
  { names : string list
  ; total : int
  ; truncated : bool
  ; fields : (string * Yojson.Safe.t) list
  }

let digest json =
  Agent_core_sha256.(to_hex (digest_string (Yojson.Safe.to_string json)))

let select ~offset ~limit all_names =
  let start = Option.value offset ~default:0 in
  let total = List.length all_names in
  let names = List.take limit (List.drop start all_names) in
  let next = start + List.length names in
  let truncated = next < total in
  let fields =
    if Option.is_none offset && not truncated then []
    else
      let revision = digest (`List (List.map (fun name -> `String name) all_names)) in
      [ "offset", `Int start; "roster_revision", `String revision ]
      @ if truncated then [ "next_offset", `Int next ] else []
  in
  { names; total; truncated; fields }

let bind_projection ~instance ~admin ~authz_head fields =
  match List.assoc_opt "roster_revision" fields with
  | Some (`String revision) ->
      let head = match authz_head with Some n -> `Int n | None -> `Null in
      let scoped = digest (`List [ `String instance; `Bool admin; head; `String revision ]) in
      ("roster_revision", `String scoped) :: List.remove_assoc "roster_revision" fields
  | _ -> fields
