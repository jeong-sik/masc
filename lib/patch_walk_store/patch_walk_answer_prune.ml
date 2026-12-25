module A = Patch_walk_answer_store
module E = Patch_walk_store_error
module Io = Patch_walk_receipt_io
module R = Patch_walk_receipt_record
module Lock = Patch_walk_store_lock

let ( let* ) = Result.bind

let seconds_per_day = 86_400.

type report =
  { removed : Agent_core_sha256.t list
  ; unread : (Agent_core_sha256.t * E.t) list
  }

type verdict =
  | Keep
  | Remove

let past ~now ~retention since = if now -. since >= retention then Remove else Keep

let decide ~masc_dir ~now ~retention ~key_digest =
  let* receipt = Io.read_by_digest ~masc_dir key_digest in
  match receipt with
  | Some { R.stage = (R.Claimed _ | R.Settled _); _ } -> Ok Keep
  | Some { R.stage = R.Emitted { emitted_at; _ }; _ } ->
    Ok (past ~now ~retention emitted_at)
  | None ->
    let path = A.key_dir ~masc_dir ~key_digest in
    E.guard_io ~path (fun () ->
        Ok (past ~now ~retention (Unix.lstat path).Unix.st_mtime))

let prune_key ~masc_dir ~now ~retention key_digest =
  Lock.with_store (fun () ->
      let* verdict = decide ~masc_dir ~now ~retention ~key_digest in
      match verdict with
      | Keep -> Ok Keep
      | Remove ->
        let path = A.key_dir ~masc_dir ~key_digest in
        E.guard_io ~path (fun () ->
            Fs_compat.remove_tree path;
            Ok Remove))

let prune ~masc_dir ~now ~retention_days =
  let* () = Io.check_time ~what:"prune time" now in
  (* Zero days would remove an emitted answer at the moment it is emitted. *)
  if retention_days < 1
  then Error (E.Bad_input "walk answer retention_days must be at least 1")
  else
    let retention = float_of_int retention_days *. seconds_per_day in
    let* names = E.list_dir ~path:(A.answers_dir ~masc_dir) in
    let removed, unread =
      List.fold_left
        (fun (removed, unread) key_digest ->
          match prune_key ~masc_dir ~now ~retention key_digest with
          | Ok Remove -> (key_digest :: removed, unread)
          | Ok Keep -> (removed, unread)
          | Error e -> (removed, (key_digest, e) :: unread))
        ([], [])
        (List.filter_map
           (fun name -> Result.to_option (Agent_core_sha256.of_hex name))
           names)
    in
    Ok { removed = List.rev removed; unread = List.rev unread }
