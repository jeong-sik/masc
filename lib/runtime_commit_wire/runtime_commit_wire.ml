open Result.Syntax

type config_source_revision = Config_source_revision of Agent_core_sha256.t
type config_commit_order = Config_commit_order of int64

type config_durability =
  | Durable
  | Durability_unconfirmed of { detail : string }

type config_lock_warning =
  | Config_lock_release_unconfirmed of string

let config_source_revision_to_string (Config_source_revision digest) = Agent_core_sha256.to_hex digest

let config_source_revision_of_hex text =
  Agent_core_sha256.of_hex text |> Result.map (fun digest -> Config_source_revision digest)

let equal_config_source_revision (Config_source_revision left) (Config_source_revision right) =
  Agent_core_sha256.equal left right

let config_commit_order_to_string (Config_commit_order order) = Int64.to_string order
let compare_config_commit_order (Config_commit_order left) (Config_commit_order right) =
  Int64.compare left right
;;

let config_source_revision_of_text source_text =
  Config_source_revision
    (Agent_core_sha256.digest_string ("runtime_config_source\x00" ^ source_text))

let next_config_commit_order = function
  | None -> Config_commit_order 1L
  | Some (Config_commit_order previous) -> Config_commit_order (Int64.succ previous)

let lock_release_unconfirmed_code = "runtime_config_lock_release_unconfirmed"

let config_lock_warning_code = function
  | Config_lock_release_unconfirmed _ -> lock_release_unconfirmed_code
;;

let config_lock_warning_to_yojson warning =
  match warning with
  | Config_lock_release_unconfirmed detail ->
    `Assoc
      [ "code", `String (config_lock_warning_code warning)
      ; "detail", `String detail
      ]
;;

(* The fields of one answer object, refused when a name is missing, repeated
   or unknown: the server writes exactly [expected]. The answer is a lookup
   into fields that passed that check. *)
let exact_wire_fields ~what expected = function
  | `Assoc fields ->
    if List.sort String.compare (List.map fst fields)
       = List.sort String.compare expected
    then
      Ok
        (fun name ->
          match List.assoc_opt name fields with
          | Some value -> Ok value
          | None -> Error (Printf.sprintf "%s has no %s" what name))
    else Error (what ^ " has missing, repeated or unknown fields")
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
    Error (what ^ " must be an object")
;;

let wire_detail ~what = function
  | `String detail when String.trim detail <> "" -> Ok detail
  | `String _ | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `List _ | `Assoc _ ->
    Error (what ^ " must be a non-blank string")
;;

let config_lock_warning_of_yojson json =
  let* field = exact_wire_fields ~what:"a runtime.toml lock warning" [ "code"; "detail" ] json in
  let* code = field "code" in
  let* detail = field "detail" in
  match code with
  | `String code when String.equal code lock_release_unconfirmed_code ->
    let* detail = wire_detail ~what:"a lock warning detail" detail in
    Ok (Config_lock_release_unconfirmed detail)
  | `String _ | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `List _ | `Assoc _ ->
    Error "a runtime.toml lock warning names an unknown code"
;;

module Commit = struct
  type t =
    { source_revision : config_source_revision
    ; order : config_commit_order
    ; durability : config_durability
    ; lock_warnings : config_lock_warning list
    }

  let make ~source_revision ~order ~durability ~lock_warnings =
    { source_revision; order; durability; lock_warnings }

  let attach_lock_warnings warnings t = { t with lock_warnings = t.lock_warnings @ warnings }

  let field_names =
    [ "source_revision"; "order"; "durability"; "durability_detail"; "warnings" ]
  ;;

  let to_yojson t =
    `Assoc
      [ "source_revision", `String (config_source_revision_to_string t.source_revision)
      ; "order", `String (config_commit_order_to_string t.order)
      ; ( "durability"
        , `String
            (match t.durability with
             | Durable -> "durable"
             | Durability_unconfirmed _ -> "unconfirmed") )
      ; ( "durability_detail"
        , (match t.durability with
           | Durable -> `Null
           | Durability_unconfirmed { detail } -> `String detail) )
      ; "warnings", `List (List.map config_lock_warning_to_yojson t.lock_warnings)
      ]
  ;;

  (* The server mints a revision only as a SHA-256 of the text and an order
     only by counting up from one, and writes the order in decimal; anything
     else did not come from {!to_yojson}. *)
  let source_revision_of_yojson =
    let refused = "the commit source_revision must be lowercase SHA-256 hex" in
    function
    | `String revision ->
      config_source_revision_of_hex revision
      |> Result.map_error (fun (_ : Agent_core_sha256.hex_error) -> refused)
    | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `List _ | `Assoc _ -> Error refused
  ;;

  let order_of_yojson = function
    | `String text ->
      (match Int64.of_string_opt text with
       | Some order
         when Int64.compare order Int64.zero > 0
              && String.equal (Int64.to_string order) text -> Ok (Config_commit_order order)
       | Some _ | None -> Error "the commit order must be a positive decimal int64")
    | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `List _ | `Assoc _ ->
      Error "the commit order must be a string"
  ;;

  let durability_of_yojson ~durability ~detail =
    match durability with
    | `String "durable" ->
      (match detail with
       | `Null -> Ok Durable
       | `String _ | `Bool _ | `Int _ | `Intlit _ | `Float _ | `List _ | `Assoc _ ->
         Error "a durable commit carries no durability_detail")
    | `String "unconfirmed" ->
      let* detail = wire_detail ~what:"an unconfirmed commit's durability_detail" detail in
      Ok (Durability_unconfirmed { detail })
    | `String _ | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `List _ | `Assoc _ ->
      Error "the commit durability is neither durable nor unconfirmed"
  ;;

  let list_of_yojson ~what decode = function
    | `List rows ->
      List.fold_right
        (fun row acc ->
           let* rest = acc in
           let* value = decode row in
           Ok (value :: rest))
        rows
        (Ok [])
    | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `Assoc _ ->
      Error (what ^ " must be a list")
  ;;

  let of_yojson json =
    let* field = exact_wire_fields ~what:"the runtime.toml commit" field_names json in
    let* source_revision = Result.bind (field "source_revision") source_revision_of_yojson in
    let* order = Result.bind (field "order") order_of_yojson in
    let* durability_json = field "durability" in
    let* detail_json = field "durability_detail" in
    let* durability = durability_of_yojson ~durability:durability_json ~detail:detail_json in
    let* lock_warnings =
      Result.bind
        (field "warnings")
        (list_of_yojson ~what:"the commit warnings" config_lock_warning_of_yojson)
    in
    Ok { source_revision; order; durability; lock_warnings }
  ;;
end

module Credential = struct
  type t =
    { source_revision : config_source_revision
    ; order : config_commit_order
    ; durability_unconfirmed : bool
    ; lock_release_unconfirmed : bool
    }

  let to_yojson ~provider_id ~expected_source_revision (commit : Commit.t) =
    let durability_unconfirmed =
      match commit.durability with Durable -> false | Durability_unconfirmed _ -> true
    in
    `Assoc
      [ "ok", `Bool true
      ; "configured", `Bool true
      ; "verification", `String "not_run"
      ; "provider_id", `String provider_id
      ; "expected_source_revision", `String (config_source_revision_to_string expected_source_revision)
      ; "source_revision", `String (config_source_revision_to_string commit.source_revision)
      ; "order", `String (config_commit_order_to_string commit.order)
      ; "durability_unconfirmed", `Bool durability_unconfirmed
      ; "lock_release_unconfirmed", `Bool (not (List.is_empty commit.lock_warnings))
      ]
  ;;

  let of_yojson ~provider_id ~expected_source_revision json =
    let* field = exact_wire_fields ~what:"credential save"
      [ "ok"; "configured"; "verification"; "provider_id"; "expected_source_revision"
      ; "source_revision"; "order"; "durability_unconfirmed"; "lock_release_unconfirmed"
      ] json in
    let flag key =
      let* value = field key in
      match value with
      | `Bool b -> Ok b
      | `Null | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ | `Assoc _ ->
          Error ("expected a boolean for " ^ key)
    in
    let* ok = flag "ok" in
    let* configured = flag "configured" in
    let* verification = field "verification" in
    let* provider = field "provider_id" in
    let* previous = Result.bind (field "expected_source_revision") Commit.source_revision_of_yojson in
    let* source_revision = Result.bind (field "source_revision") Commit.source_revision_of_yojson in
    let* order = Result.bind (field "order") Commit.order_of_yojson in
    let* durability_unconfirmed = flag "durability_unconfirmed" in
    let* lock_release_unconfirmed = flag "lock_release_unconfirmed" in
    if ok && configured && Yojson.Safe.equal verification (`String "not_run")
       && String.trim provider_id <> "" && Yojson.Safe.equal provider (`String provider_id)
       && String.equal (config_source_revision_to_string previous) expected_source_revision
       && not (equal_config_source_revision source_revision previous)
    then Ok { source_revision; order; durability_unconfirmed; lock_release_unconfirmed }
    else Error "The credential save did not match this account and revision"
  ;;
end
