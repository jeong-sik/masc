open Result.Syntax

type t =
  | Host_list
  | To_host of { path : string; name : string }
  | From_host of { path : string; name : string; digest : Keeper_peer_artifact_ref.t option }
  | Export of { path : string }
  | Materialize of {
      path : string;
      artifact : Keeper_peer_artifact_ref.t;
    }

let relative_path path =
  path <> ""
  && Filename.is_relative path
  && List.for_all
       (fun part -> part <> ".." && part <> "" && part <> ".")
       (String.split_on_char '/' path)
;;

let of_json = function
  | `Assoc ["action", `String "host_list"] -> Ok Host_list
  | `Assoc fields -> (
      match List.assoc_opt "path" fields with
      | Some (`String path) when relative_path path -> (
          let name () =
            let name = match List.assoc_opt "name" fields with
              | None -> Some (Filename.basename path)
              | Some (`String value) -> Some value
              | Some _ -> None in
            match name with
            | Some value when Keeper_host_exchange.valid_leaf value -> Ok value
            | _ -> Error "name must be a single file name"
          in
          match List.assoc_opt "action" fields with
          | Some (`String "to_host") ->
              let* name = name () in Ok (To_host { path; name })
          | Some (`String "from_host") ->
              let* name = name () in
              let* digest = match List.assoc_opt "sha256" fields with
                | Some json -> Result.map Option.some (Keeper_peer_artifact_ref.of_json json)
                | None -> Ok None
              in
              Ok (From_host { path; name; digest })
          | Some (`String "export") -> (
              match List.assoc_opt "artifact" fields with
              | None -> Ok (Export { path })
              | Some _ -> Error "Export takes a path and no artifact")
          | Some (`String "materialize") -> (
              match List.assoc_opt "artifact" fields with
              | Some json ->
                let* artifact = Keeper_peer_artifact_ref.of_json json in
                Ok (Materialize { path; artifact })
              | None -> Error "Materialize requires an artifact")
          | _ -> Error "unknown artifact transfer action")
      | _ -> Error "path must be a nonempty relative sandbox path")
  | _ -> Error "Artifact request must be an object"
;;
