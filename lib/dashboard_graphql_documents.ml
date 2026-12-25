(* See the interface. *)

let file_name = "persisted-documents.json"

type unavailable =
  | Unreadable of Web_dashboard.asset_load_error
  | Refused of Graphql_persisted_documents.refusal

let unreadable_to_string = function
  | Web_dashboard.Asset_not_manifested ->
      Printf.sprintf "the dashboard bundle has no %s" file_name
  | Web_dashboard.Asset_build_unavailable -> "this launch has no dashboard bundle"
  | Web_dashboard.Asset_binding_invalid (_ : Build_identity.dashboard_asset_invalid_reason) ->
      "the dashboard bundle bound to this launch is not valid"
  | Web_dashboard.Asset_installed_invalid (_ : Installed_dashboard.error) ->
      "the installed dashboard bundle is not valid"
  | Web_dashboard.Asset_exact_read_failed detail -> detail

let unavailable_to_string = function
  | Unreadable error -> unreadable_to_string error
  | Refused refusal ->
      Printf.sprintf "%s refused: %s" file_name
        (Graphql_persisted_documents.refusal_to_string refusal)

(* The verdict on one version of the file: a refused file is not read again
   until its version changes. *)
type held = {
  version : Web_dashboard.asset_version;
  documents :
    (Graphql_persisted_documents.t, Graphql_persisted_documents.refusal) result;
}

let held : held option Atomic.t = Atomic.make None

let verified (loaded : Web_dashboard.loaded_asset) =
  let verdict =
    {
      version = loaded.Web_dashboard.version;
      documents = Graphql_persisted_documents.of_file loaded.Web_dashboard.body;
    }
  in
  Atomic.set held (Some verdict);
  verdict

(* [Manifest_sha256] comes from a launch manifest or an install receipt,
   which the process selects once (Installed_dashboard: "Selection is frozen
   at server startup"; Build_identity.resolve_dashboard_asset: an immutable
   launch snapshot). [File_snapshot] comes from an unbound source tree. *)
let current_held () =
  match Atomic.get held with
  | None -> Result.map verified (Web_dashboard.load_dashboard_asset file_name)
  | Some ({ version = Web_dashboard.Manifest_sha256 _; documents = _ } as verdict) ->
      Ok verdict
  | Some ({ version = Web_dashboard.File_snapshot _ as version; documents = _ } as verdict)
    -> (
      match Web_dashboard.reload_dashboard_asset ~held:version file_name with
      | Ok Web_dashboard.Unchanged -> Ok verdict
      | Ok (Web_dashboard.Reloaded loaded) -> Ok (verified loaded)
      | Error _ as unreadable -> unreadable)

let current () =
  match current_held () with
  | Error error -> Error (Unreadable error)
  | Ok { documents = Error refusal; version = _ } -> Error (Refused refusal)
  | Ok { documents = Ok documents; version = _ } -> Ok documents

type lookup_error =
  | Unknown of Graphql_persisted_documents.unknown
  | Unavailable of unavailable

let find id =
  match current () with
  | Error unavailable -> Error (Unavailable unavailable)
  | Ok documents ->
      Result.map_error
        (fun unknown -> Unknown unknown)
        (Graphql_persisted_documents.find documents id)

let lookup_error_to_string = function
  | Unknown unknown -> Graphql_persisted_documents.unknown_to_string unknown
  | Unavailable unavailable ->
      "no document id is answered: " ^ unavailable_to_string unavailable

let log_startup () =
  match current () with
  | Ok documents ->
      Log.Dashboard.info "graphql documents: %d from %s, bundle %s"
        (Graphql_persisted_documents.count documents)
        file_name
        (Agent_core_sha256.to_hex (Graphql_persisted_documents.bundle_hash documents))
  | Error (Unreadable _ as unavailable) ->
      Log.Dashboard.warn "graphql documents: no document id is answered: %s"
        (unavailable_to_string unavailable)
  | Error (Refused _ as unavailable) ->
      Log.Dashboard.error "graphql documents: no document id is answered: %s"
        (unavailable_to_string unavailable)
