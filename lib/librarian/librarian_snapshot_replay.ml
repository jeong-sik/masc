module Digest = Agent_core.Checkpoint_objects

let same (a : Digest.digest) (b : Digest.digest) = String.equal (a :> string) (b :> string)

let verified ~previous (commit : Librarian_log.commit) =
  match Librarian_envelope.after ~previous commit with
  | Error _ | Ok Unchanged -> None
  | Ok (Rewritten { snapshot; bytes }) ->
    let named = commit.revision, commit.after in
    let rebuilt = snapshot.revision, Digest.digest_of_bytes bytes in
    if Librarian_recovery_laws.matches same named rebuilt
    then Some (snapshot, bytes)
    else None
;;
