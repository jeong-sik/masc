module Database = Radio_store_database

type trouble = Refused of { code : string; reason : string } | Failed of string

let refused code reason = Error (Refused { code; reason })
let failed result = Result.map_error (fun reason -> Failed reason) result

let read db work =
  Result.join (failed (Database.snapshot db (fun reading -> Ok (work reading))))

let in_one_piece db ~now work =
  Result.join
    (failed
       (Database.transaction db (fun writing ->
          (* A wait for the writer can cross a programme boundary. *)
          let at = now () in
          match work writing ~now:at with
          | Ok answer -> Ok (Ok answer)
          | Error (Refused _ as why) -> Ok (Error why)
          | Error (Failed reason) -> Error reason)))
