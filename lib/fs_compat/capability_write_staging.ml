open Capability_write_model
open Capability_write_step

type path = Eio.Fs.dir_ty Eio.Path.t

type file =
  { entry : path
  ; mutable identity : resource_identity option
  }

type staged_directory =
  { root : path
  ; root_identity : resource_identity
  ; inside : path
  ; captured : directory_payload
  ; seal : Eio.File.ro_ty Eio.Resource.t
  ; mutable files : file list
  }

type staged =
  | Staged_file of file
  | Staged_directory of staged_directory

type progress =
  | Prepared of Recovery.prepared
  | Binding
  | Bound of
      { bound : Recovery.bound
      ; staged : staged option
      }
  | Discharging

type directory =
  { path : path
  ; leaf : string
  ; handle : Eio.File.ro_ty Eio.Resource.t option ref
  ; mutable identity : resource_identity option
  ; mutable progress : progress
  ; mutable gone : bool
  ; mutable parent_synced : bool
  }

type stage =
  | Unnamed
  | Named of
      { path : path
      ; prepared : Recovery.prepared
      }
  | Made of directory

type t =
  { before_stage : capability_write_stage -> unit
  ; sw : Eio.Switch.t
  ; parent : path
  ; target : capability_publication_target
  ; publication : Recovery.publication
  ; payload : publication_payload
  ; store : Recovery.store
  ; target_effect : capability_write_target_effect ref
  ; mutable stage : stage
  ; writer : Eio.File.rw_ty Eio.Resource.t option ref
  ; sealer : Eio.File.ro_ty Eio.Resource.t option ref
  }

let create ~before_stage ~sw ~parent ~target ~publication ~payload ~store ~target_effect =
  { before_stage
  ; sw
  ; parent
  ; target
  ; publication
  ; payload
  ; store
  ; target_effect
  ; stage = Unnamed
  ; writer = ref None
  ; sealer = ref None
  }
;;

let staged t =
  match t.stage with
  | Made { progress = Bound { staged; _ }; _ } -> staged
  | Made { progress = Prepared _ | Binding | Discharging; _ } | Unnamed | Named _ -> None
;;

let note_gone (directory : directory) = directory.gone <- true
let note_parent_synced (directory : directory) = directory.parent_synced <- true

let transition t ~stage ~recovery_phase operation =
  run_recovery_transition ~before_stage:t.before_stage ~stage ~recovery_phase operation
;;

(* {1 The stage directory} *)

let require_directory ~stage (stat : Eio.File.Stat.t) =
  if stat.kind <> `Directory then raise_failure stage (Unexpected_resource_kind stat.kind)
;;

let preserve_collision t prepared path =
  let found =
    run_stage ~before_stage:t.before_stage Inspect_staging_directory (fun () ->
      Eio.Path.stat ~follow:false path)
  in
  let stage_identity = recovery_identity_of_stat ~stage:Inspect_staging_directory found in
  let (_ : Recovery.forensic) =
    transition
      t
      ~stage:Preserve_unbound_recovery_obligation
      ~recovery_phase:Recovery_preserve_unbound
      (fun () ->
         Recovery.preserve_unbound ~store:t.store ~prepared ~kind:found.kind ~stage_identity)
  in
  ()
;;

type made =
  { directory : directory
  ; made_identity : resource_identity
  ; prepared : Recovery.prepared
  }

(* [None] when the name is taken. The caller keeps a cancellation from coming
   between the mkdir and the look at what it made: without its identity the
   cleanup cannot tell the directory from another and has to leave it. *)
let make_named_directory t prepared ~path ~leaf =
  let before_stage = t.before_stage in
  let mkdir () =
    match Eio.Path.mkdir ~perm:staging_directory_permissions path with
    | () ->
      let directory =
        { path
        ; leaf
        ; handle = ref None
        ; identity = None
        ; progress = Prepared prepared
        ; gone = false
        ; parent_synced = false
        }
      in
      t.stage <- Made directory;
      Some directory
    | exception Eio.Io (Eio.Fs.E (Eio.Fs.Already_exists _), _) -> None
  in
  run_stage ~before_stage Create_staging_directory mkdir
  |> Option.map (fun directory ->
    let made_identity =
      run_stage ~before_stage Inspect_staging_directory (fun () ->
        let found = Eio.Path.stat ~follow:false path in
        require_directory ~stage:Inspect_staging_directory found;
        resource_identity_of_stat found)
    in
    directory.identity <- Some made_identity;
    { directory; made_identity; prepared })
;;

(* The record names the directory, so a name that is taken needs a new record.
   The old one is kept as evidence of what was found there. *)
let rec make_directory t ~locator =
  let prepared =
    transition
      t
      ~stage:Prepare_recovery_obligation
      ~recovery_phase:Recovery_prepare
      (fun () ->
         Recovery.prepare
           ~publication:t.publication
           ~store:t.store
           ~locator
           ~permissions:t.target.permissions)
  in
  let leaf = Recovery.stage_name (Recovery.prepared_operation_id prepared) in
  let path = Eio.Path.(t.parent / leaf) in
  t.stage <- Named { path; prepared };
  match Eio.Cancel.protect (fun () -> make_named_directory t prepared ~path ~leaf) with
  | Some made ->
    Eio.Fiber.check ();
    made
  | None ->
    preserve_collision t prepared path;
    t.stage <- Unnamed;
    Eio.Fiber.check ();
    make_directory t ~locator
;;

type opened =
  { within : path
  ; handle_file : Eio.File.ro_ty Eio.Resource.t
  ; opened_identity : resource_identity
  }

let open_directory t { directory; made_identity = identity; _ } =
  let before_stage = t.before_stage in
  let within, file =
    run_stage ~before_stage Acquire_staging_directory (fun () ->
      let within : path = Eio.Path.open_dir ~sw:t.sw directory.path in
      let file = Eio.Path.open_in ~sw:t.sw Eio.Path.(within / ".") in
      directory.handle := Some file;
      let opened = Eio.File.stat file in
      require_directory ~stage:Acquire_staging_directory opened;
      if not (same_resource_identity identity (resource_identity_of_stat opened))
      then raise_failure Acquire_staging_directory Resource_identity_changed;
      within, file)
  in
  set_open_directory_permissions ~before_stage file;
  verify_path_identity
    ~before_stage
    ~stage:Verify_staging_directory_identity
    ~expected_kind:`Directory
    directory.path
    (Some identity);
  { within; handle_file = file; opened_identity = identity }
;;

(* From here the record also says which directory it is. *)
let bind t { directory; prepared; _ } opened =
  directory.progress <- Binding;
  let bound =
    transition t ~stage:Bind_recovery_obligation ~recovery_phase:Recovery_bind (fun () ->
      Recovery.bind
        ~store:t.store
        ~prepared
        ~stage_identity:
          (recovery_identity ~stage:Bind_recovery_obligation opened.opened_identity))
  in
  directory.progress <- Bound { bound; staged = None };
  bound
;;

(* {1 The payload} *)

let payload_leaf = "payload"

let verify_file ~before_stage ~stage (file : file) =
  verify_path_identity
    ~before_stage
    ~stage
    ~expected_kind:`Regular_file
    file.entry
    file.identity
;;

(* [own] notes the file. A cancellation cannot come between the open and the
   note. *)
let write_file t ~own ~permissions entry bytes =
  let before_stage = t.before_stage in
  let file = { entry; identity = None } in
  let writer =
    Eio.Cancel.protect (fun () ->
      run_stage ~before_stage Create_staging_entry (fun () ->
        let writer = Eio.Path.open_out ~sw:t.sw ~create:(`Exclusive 0o600) entry in
        t.writer := Some writer;
        own file;
        file.identity <- Some (identity_of_open_file ~before_stage writer);
        writer))
  in
  Eio.Fiber.check ();
  write_open_file_payload ~before_stage writer bytes;
  set_open_file_permissions ~before_stage writer (Recovery.permissions_to_int permissions);
  run_stage ~before_stage Sync_payload (fun () -> Eio.File.sync writer);
  close_open_resource ~before_stage ~stage:Close_payload t.writer;
  file
;;

let set_final_directory_mode ~before_stage t seal =
  set_open_file_permissions
    ~before_stage
    seal
    (Recovery.permissions_to_int t.target.permissions);
  sync_open_directory_file ~before_stage ~stage:Sync_payload seal
;;

let write_directory t directory ~note opened captured =
  let before_stage = t.before_stage in
  let staged =
    Eio.Cancel.protect (fun () ->
      run_stage ~before_stage Create_staging_entry (fun () ->
        let seal = Eio.Path.open_in ~sw:t.sw Eio.Path.(opened.within / ".") in
        t.sealer := Some seal;
        let root_identity =
          identity_of_open_resource
            ~before_stage
            ~stage:Inspect_open_resource
            ~expected_kind:`Directory
            seal
        in
        if not (same_resource_identity root_identity opened.opened_identity)
        then raise_failure Inspect_open_resource Resource_identity_changed;
        let staged =
          { root = directory.path
          ; root_identity
          ; inside = opened.within
          ; captured
          ; seal
          ; files = []
          }
        in
        note (Staged_directory staged);
        set_open_directory_permissions ~before_stage seal;
        staged))
  in
  Eio.Fiber.check ();
  let own file = staged.files <- file :: staged.files in
  List.iter
    (fun { captured_leaf; captured_content; captured_permissions } ->
       let entry = Eio.Path.(opened.within / Capability_leaf.to_string captured_leaf) in
       write_file t ~own ~permissions:captured_permissions entry captured_content
       |> verify_file ~before_stage ~stage:Verify_entry_identity)
    captured;
  set_final_directory_mode ~before_stage t staged.seal;
  staged
;;

let write_payload t directory opened bound =
  let note staged = directory.progress <- Bound { bound; staged = Some staged } in
  match t.payload with
  | File_payload content ->
    let own file = note (Staged_file file) in
    let entry = Eio.Path.(opened.within / payload_leaf) in
    Staged_file (write_file t ~own ~permissions:t.target.permissions entry content)
  | Directory_payload captured ->
    Staged_directory (write_directory t directory ~note opened captured)
;;

let verify_staged ~before_stage ~stage = function
  | Staged_file file -> verify_file ~before_stage ~stage file
  | Staged_directory staged ->
    verify_path_identity
      ~before_stage
      ~stage
      ~expected_kind:`Directory
      staged.root
      (Some staged.root_identity)
;;

(* A rename moves whatever the directory holds. It must hold what was captured,
   and nothing else, at the last moment before it. The final mode may be one
   that keeps even its owner out, so it is lifted for the look and set again. *)
let check_sealed t staged =
  let before_stage = no_stage in
  verify_staged ~before_stage ~stage:Verify_entry_identity (Staged_directory staged);
  set_open_directory_permissions ~before_stage staged.seal;
  let expected =
    List.map (fun file -> Capability_leaf.to_string file.captured_leaf) staged.captured
  in
  let actual = Eio.Path.read_dir staged.inside in
  if List.sort String.compare expected <> List.sort String.compare actual
  then raise_failure Verify_entry_identity Resource_identity_changed;
  List.iter (verify_file ~before_stage ~stage:Verify_entry_identity) staged.files;
  set_final_directory_mode ~before_stage t staged.seal
;;

(* {1 After the rename} *)

let remove_empty_directory t directory opened =
  let before_stage = t.before_stage in
  sync_open_directory_file ~before_stage ~stage:Sync_staging_directory opened.handle_file;
  verify_path_identity
    ~before_stage
    ~stage:Verify_staging_directory_identity
    ~expected_kind:`Directory
    directory.path
    directory.identity;
  run_stage ~before_stage Remove_staging_directory (fun () ->
    Eio.Path.rmdir directory.path);
  note_gone directory
;;

let settle t staged directory opened bound =
  let before_stage = t.before_stage in
  (match staged with
   | Staged_file _ -> remove_empty_directory t directory opened
   | Staged_directory _ ->
     note_gone directory;
     close_open_resource ~before_stage ~stage:Close_payload t.sealer);
  close_open_resource ~before_stage ~stage:Close_staging_directory directory.handle;
  sync_parent_capability ~before_stage ~stage:Sync_parent ~sw:t.sw t.parent;
  note_parent_synced directory;
  directory.progress <- Discharging;
  let (_ : Recovery.discharge_outcome) =
    transition
      t
      ~stage:Discharge_bound_recovery_obligation
      ~recovery_phase:Recovery_discharge_bound
      (fun () -> Recovery.discharge_bound ~store:t.store ~bound)
  in
  ()
;;
