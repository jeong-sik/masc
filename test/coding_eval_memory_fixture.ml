(** Ordinary Memory imported into an isolated Keeper before its first boot.
    The production fact constructor, change calculator and snapshot codec own
    the persisted representation. Input on stdin is a JSON array of claims. *)
module Facts = Masc.Keeper_memory_os_types
module Codec = Masc.Keeper_memory_os_snapshot_codec

let ( let* ) = Result.bind

let read_claims () =
  match Yojson.Safe.from_channel stdin with
  | `List (_ :: _ as values) ->
      List.fold_left
        (fun result value ->
          let* claims = result in
          match value with
          | `String claim when String.trim claim <> "" -> Ok (claim :: claims)
          | _ -> Error "fixture claims must be nonblank strings")
        (Ok []) values
      |> Result.map List.rev
  | _ -> Error "expected a nonempty array of fixture claims"
  | exception Yojson.Json_error reason -> Error reason
;;

let prior_snapshot = function
  | None -> Ok None
  | Some path ->
      (match Yojson.Safe.from_file path with
       | value ->
           Codec.of_json value |> Result.map Option.some
           |> Result.map_error Codec.snapshot_rejection_to_string
       | exception (Sys_error reason | Yojson.Json_error reason) -> Error reason)
;;

let emit ~trace ~timestamp ~previous =
  let* at =
    match float_of_string_opt timestamp with
    | Some value when Float.is_finite value && value >= 0. -> Ok value
    | Some _ | None -> Error "invalid fixture timestamp"
  in
  let* previous = prior_snapshot previous in
  let* claims = read_claims () in
  let origin : Facts.origin = { kind = Injected; trace_id = trace } in
  let facts = List.map (fun claim -> Facts.observed ~claim ~category:Fact ~now:at ~origin) claims in
  let* snapshot =
    Masc.Keeper_memory_os_support_core.make_snapshot ~previous ~now:at
      ~source:{ kind = Explicit_write; trace_id = trace } ~facts ()
  in
  let* checked =
    Codec.of_json (Codec.to_json snapshot) |> Result.map_error Codec.snapshot_rejection_to_string
  in
  print_string (Codec.snapshot_bytes checked);
  Ok ()
;;
