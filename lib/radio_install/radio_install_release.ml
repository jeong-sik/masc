module Directory = Fs_compat_internal.Directory_descriptor
module Keys = Radio_install_keys
module Options = Radio_install_options
module Plan = Radio_install_plan
module Programs = Radio_install_programs
module Publish = Radio_install_publish
module Retention = Radio_install_retention
module Source = Radio_install_source
module Table = Radio_station.Table

open Result.Syntax

let ( / ) = Filename.concat
let declaration (home : Options.location) = home.config_dir / "lane-addons" / (home.installation ^ ".toml")
let layout (home : Options.location) =
  Publish.layout ~workspace:home.workspace ~installation:home.installation ~declaration:(declaration home)
let releases home = (layout home).releases
let patch (home : Options.location) = home.config_dir / "patches" / (home.installation ^ ".toml")

let recover home ~dry_run =
  Publish.recover ~declaration:(declaration home) ~patch:(patch home) ~dry_run

type t = {
  digest : string;
  source_commit : string option;
  receipt : Publish.receipt;
  changes : string;
  report : Yojson.Safe.t;
}

let summary result = Yojson.Safe.pretty_to_string result.report
let changed result = result.receipt.changed
let publish_id result = result.receipt.publish_id
let short result = String.sub result.digest 0 12
let unchanged_message result = Printf.sprintf "The installed radio is this one already (%s)." (short result)
let published_message result =
  match result.source_commit with
  | None -> Error "The station has only been previewed"
  | Some commit ->
    let changes = match result.changes with
      | "" -> ""
      | description -> " Its webhooks follow station.toml: " ^ description ^ "." in
    Ok (Printf.sprintf "Published the radio of %s (%s).%s" (String.sub commit 0 11) (short result) changes)

let report ~(options : Options.t) ~(plan : Plan.t) ~manifest_path ~digest ~source_commit
    ~(receipt : Publish.receipt) ~preserved ~routes ~gc =
  let home = options.location in
  let review = Options.review_name (Options.presenter_review options) in
  let strings values = `List (List.map (fun value -> `String value) values) in
  let report = `Assoc ([
    "installation", `String home.installation; "digest", `String digest;
    "source_commit", (match source_commit with Some commit -> `String commit | None -> `Null);
    "publish_id", `String receipt.publish_id; "changed", `Bool receipt.changed;
    "manifest_path", `String manifest_path; "declaration_path", `String (declaration home);
    "receiver_packages", `String (releases home);
    "patch_path", `String (patch home); "patch_preserved", `Bool preserved;
    "added_cables", plan.added_cables; "removed_cables", plan.removed_cables;
    "webhook_changes", `String plan.webhook_changes;
    "presenter_review", `String review; "presenter_routes", routes;
    "channels", strings plan.channels; "webhooks", strings plan.bindings ]
    @ match gc with None -> [] | Some summary -> [ "gc", summary ]) in
  { digest; source_commit; receipt; changes = plan.webhook_changes; report }

let bounded kind text =
  let limit = Radio_station.Config.most_bytes in
  if String.length text <= limit then Ok ()
  else Table.error "Radio %s exceeds the %d byte configuration limit" kind limit

let write staging (name, text) =
  let* () = bounded name text in
  Result.map_error Fs_compat.atomic_replace_failure_to_string
    (Fs_compat.create_file_atomic_staged (staging / name) text)

let stage ~staging ~options ~root ~previous ~declaration:installed ~patch ~replacing =
  let* source = Source.stage ~root ~staging in
  let* () = match previous with
    | None -> Ok ()
    | Some (prior : Plan.previous) ->
      let* included = Source.contains ~root ~descendant:(Source.head source) ~commit:prior.commit in
      if included then Ok ()
      else Table.error "The installed radio has changes that this checkout lacks (%s)." (String.sub prior.commit 0 11) in
  let* programs = Programs.stage ~source:(Source.source source) ~staging ~options in
  let* plan, service = Programs.with_checked programs (fun () ->
    Plan.make ~options ~staging ~source:(Source.manifest source) ~previous ~declaration:installed ~patch ~replacing) in
  let documents = [
    "lane.toml", plan.manifest;
    "radio-ports.toml", plan.ports;
    Publish.retention_record ~declaration:(declaration options.location) ] @ Option.to_list service in
  let* () = Masc_result_list.iter (write staging) documents in
  let generated = Programs.names programs @ List.map fst documents in
  let+ digest = Source.stamp source ~generated in
  source, plan, programs, digest

let check ~options ~package ~digest =
  let info = Unix.lstat package in
  if not (Retention.managed_directory ~owner_uid:(Unix.geteuid ()) info)
  then Error ("Existing package directory has unsafe permissions: " ^ package)
  else
    let* programs = Programs.check ~package ~options in
    let* actual = Source.digest package in
    if String.equal actual digest then Ok programs
    else Table.error "Existing package directory %s does not match expected digest" digest

let using fd work = Fun.protect ~finally:(fun () -> Unix.close fd) (fun () -> work fd)

let promote ~staging ~releases ~digest =
  using (Directory.open_root (Filename.dirname staging)) (fun from ->
    using (Directory.open_root releases) (fun target ->
      match Directory.rename_noreplace from (Filename.basename staging) target digest with
      | () -> Unix.fsync target; Unix.fsync from
      | exception Unix.Unix_error (Unix.EEXIST, _, _) -> ()))

(* A routes query runs the packaged worker, which can affect more than
   its own executable. Validate both the bytes it saw and the roster on
   return. Invitation review runs no subprocess. *)
let review_routes ~programs ~(options : Options.t) ~package ~digest ~replacing =
  let* routes = Programs.with_checked programs (fun () -> Plan.review_routes ~options ~package ~replacing) in
  let* () = match Options.presenter_review options with
    | Invitation -> Ok ()
    | Patch ->
      let* actual = Source.digest package in
      if String.equal actual digest then Ok ()
      else Error "Radio package changed while checking review routes. Preview again." in
  let* station = Options.station_text options in
  if String.equal station options.station then Ok routes
  else Error "The station roster changed during preparation. Preview again."

let prepare ~random ~scratch ~staging ~(options : Options.t) ~digest ~routes ~replacing ~bindings () =
  let home = options.location in
  let workspace = home.workspace and installation = home.installation in
  let releases = releases home and declaration = declaration home in
  let package = releases / digest in
  let* () = Publish.stage_publication ~workspace ~installation ~releases ~declaration in
  let* () = match Unix.lstat package with
    | _ -> Ok ()
    | exception Unix.Unix_error (Unix.ENOENT, _, _) ->
      let* actual = Source.digest staging in
      if not (String.equal actual digest) then Error "Radio package changed during preparation. Preview again."
      else (promote ~staging ~releases ~digest; Ok ()) in
  let* programs = check ~options ~package ~digest in
  let* () = Keys.provision ~random ~scratch ~workspace ~installation ~bindings in
  let* current = review_routes ~programs ~options ~package ~digest ~replacing in
  if Yojson.Safe.equal routes current then Ok ()
  else Error "The presenter review patch changed during preparation. Preview again."

let retire_public home =
  match (layout home).public with
  | None -> Ok ()
  | Some public ->
    Result.map_error (fun reason ->
      "Radio published, but branch staging could not be retired. Keep other installers stopped and rerun this publisher. " ^ reason)
      (Publish.retire_branch_staging ~public)

(* The declaration may already be live when the process stops before
   exchanging the public directory. Complete only that final operation,
   while this declaration still names the package the preview checked. *)
let finish_unchanged ~(location : Options.location) ~(previous : Plan.previous) result =
  let declaration = declaration location and releases = releases location in
  Publish.with_publication_lock ~config_dir:location.config_dir ~dry_run:false (fun () ->
    let* () = Publish.require_settled ~declaration in
    let* installed = Publish.installed_text declaration in
    if result.receipt.changed || installed <> Some previous.declaration
    then Error "The radio installation changed while preparing the upgrade."
    else
      let* manifest = Publish.declared_manifest ~declaration ~installed:previous.declaration in
      if not (String.equal manifest (releases / result.digest / "lane.toml"))
      then Error "The installed radio no longer names the previewed package."
      else
        let* () = Publish.stage_publication ~workspace:location.workspace
            ~installation:location.installation ~releases ~declaration in
        let+ () = retire_public location in
        unchanged_message result)

let retire ~(options : Options.t) ~digest ~upgrade ~dry_run =
  if dry_run then Ok None
  else
    let home = options.location in
    let workspace = home.workspace and installation = home.installation in
    let* () = retire_public home in
    (* Only a manual install specifies how many releases to keep. *)
    if upgrade then Ok None
    else Ok (Some (Retention.prune_after_promotion ~workspace ~installation ~releases:(releases home)
       ~declaration:(declaration home) ~active_digest:digest ~data_dir:options.data_dir
       ~keep_releases:options.keep_releases))

let transact ~root ~random ~scratch ~(options : Options.t) ~previous ~dry_run ~publish =
  let home = options.location in
  let declaration = declaration home and patch = patch home in
  let staging = scratch / "package" in
  Unix.mkdir staging 0o700;
  let* old_declaration = Publish.installed_text declaration in
  let* old_patch = Publish.installed_text patch in
  let upgrade_from = Option.map (fun (p : Plan.previous) -> p.declaration) previous in
  let upgrade = Option.is_some previous in
  let replacing = not upgrade && (Option.is_none old_patch || options.replace_patch) in
  let* () = if upgrade && old_declaration <> upgrade_from
    then Error "The radio installation changed while preparing the upgrade." else Ok () in
  let* source, plan, programs, digest = stage ~staging ~options ~root ~previous
      ~declaration:old_declaration ~patch:old_patch ~replacing in
  let package = releases home / digest in
  let manifest_path = package / "lane.toml" in
  let quote = Otoml_strings.quote in
  let next_declaration = Printf.sprintf
      "id = %s\nrun_id = %s\noperator_authority = true\nmanifest_path = %s\n%s\n[binding]\nsources = []\n"
      (quote home.installation) (quote home.installation) (quote manifest_path) plan.webhooks in
  let* () = bounded "declaration" next_declaration in
  let* () = match plan.patch with None -> Ok () | Some text -> bounded "patch" text in
  Publish.with_publication_lock ~config_dir:home.config_dir ~dry_run (fun () ->
    let* () = Publish.keep_clock_owner ~declaration ~station_socket:options.station_socket
        ~embedded_clock:options.embedded_clock in
    let* source_commit = if dry_run then Ok None else Result.map Option.some (Source.release source ~upgrade) in
    let* station = Options.station_text options in
    if not (String.equal station options.station) then Error "Station configuration changed while planning. Preview again."
    else
      let* routes = review_routes ~programs ~options ~package:staging ~digest ~replacing in
      let prepare = prepare ~random ~scratch ~staging ~options ~digest ~routes ~replacing ~bindings:plan.bindings in
      let* receipt = Publish.publish_pair ~declaration ~patch ~old_declaration ~old_patch ~next_declaration
          ~next_patch:plan.patch ~dry_run ~publish ~upgrade_from ~review_routes:routes ~prepare in
      let* () = if upgrade && dry_run && not receipt.changed
        then Result.map ignore (check ~options ~package ~digest) else Ok () in
      let+ gc = retire ~options ~digest ~upgrade ~dry_run in
      let preserved = not replacing && old_patch = plan.patch in
      report ~options ~plan ~manifest_path ~digest ~source_commit ~receipt ~preserved ~routes ~gc)

let run ~root ~random ~(options : Options.t) ~previous =
  let dry_run, publish = match options.mode with
    | Install -> false, None
    | Publish id -> false, Some id
    | Dry_run -> true, None in
  let temp_dir = if dry_run then Filename.get_temp_dir_name () else options.location.workspace in
  let scratch = Filename.temp_dir ~temp_dir:(Unix.realpath temp_dir) ~perms:0o700 ".stage-radio-" "" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree scratch) (fun () ->
    transact ~root ~random ~scratch ~options ~previous ~dry_run ~publish)
