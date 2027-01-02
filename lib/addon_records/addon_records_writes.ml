module Law = Lane_action_laws

type t = { mutable transfer : Law.transfer; fsync : Unix.file_descr -> unit }

let observe ?(fsync = Unix.fsync) f =
  let writes = { transfer = Law.Not_attempted; fsync } in
  let answer = f writes in
  writes.transfer, answer

let sync_staged = function
  | None -> Unix.fsync
  | Some writes -> writes.fsync

let perform writes write =
  match writes with
  | None -> write ~fsync:Unix.fsync
  | Some { transfer = Started; fsync } -> write ~fsync
  | Some ({ transfer = Not_attempted | Completed; fsync } as observed) ->
    observed.transfer <- Started;
    let result = write ~fsync in
    if Result.is_ok result then observed.transfer <- Completed;
    result
