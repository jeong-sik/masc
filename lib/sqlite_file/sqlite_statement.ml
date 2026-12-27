open Result.Syntax

type step =
  | Row
  | Done
  | Failed of Sqlite3.Rc.t

let step stmt =
  let rc = Sqlite3.step stmt in
  if rc = Sqlite3.Rc.ROW then Row else if rc = Sqlite3.Rc.DONE then Done else Failed rc
;;

let finalize stmt =
  match Sqlite3.finalize stmt with
  | (_ : Sqlite3.Rc.t) -> ()
  | exception (Sqlite3.Error _ | Sqlite3.SqliteError _) -> ()
;;

type transaction =
  | Read
  | Write

module type Error = sig
  type t

  val sqlite : operation:string -> detail:string -> t
end

module type S = sig
  type error

  val failure : Sqlite3.db -> operation:string -> Sqlite3.Rc.t -> error
  val exec : Sqlite3.db -> operation:string -> string -> (unit, error) result

  val prepare : Sqlite3.db -> operation:string -> string -> (Sqlite3.stmt, error) result

  val with_statement
    :  Sqlite3.db
    -> operation:string
    -> string
    -> (Sqlite3.stmt -> ('a, error) result)
    -> ('a, error) result

  val bind
    :  Sqlite3.db
    -> operation:string
    -> Sqlite3.stmt
    -> Sqlite3.Data.t list
    -> (unit, error) result

  val finish : Sqlite3.db -> operation:string -> Sqlite3.stmt -> (unit, error) result

  val run
    :  Sqlite3.db
    -> operation:string
    -> string
    -> Sqlite3.Data.t list
    -> (unit, error) result

  val run_prepared
    :  Sqlite3.db
    -> operation:string
    -> Sqlite3.stmt
    -> Sqlite3.Data.t list
    -> (unit, error) result

  val run_each
    :  Sqlite3.db
    -> operation:string
    -> string
    -> Sqlite3.Data.t list Seq.t
    -> (unit, error) result

  val fold
    :  Sqlite3.db
    -> operation:string
    -> string
    -> Sqlite3.Data.t list
    -> init:'acc
    -> ('acc -> Sqlite3.stmt -> ('acc, error) result)
    -> ('acc, error) result

  val rows
    :  Sqlite3.db
    -> operation:string
    -> string
    -> Sqlite3.Data.t list
    -> (Sqlite3.stmt -> ('a, error) result)
    -> ('a list, error) result

  val first
    :  Sqlite3.db
    -> operation:string
    -> string
    -> Sqlite3.Data.t list
    -> (Sqlite3.stmt -> ('a, error) result)
    -> ('a option, error) result

  val int64 : Sqlite3.db -> operation:string -> string -> (int64, error) result
  val table_exists : Sqlite3.db -> string -> (bool, error) result

  val transaction
    :  Sqlite3.db
    -> transaction
    -> (unit -> ('a, error) result)
    -> ('a, error) result
end

module Make (E : Error) = struct
  (* The extended code distinguishes failing syscalls that share IOERR. *)
  let failure db ~operation rc =
    E.sqlite ~operation
      ~detail:
        (Printf.sprintf
           "%s (%d): %s"
           (Sqlite3.Rc.to_string rc)
           (Sqlite3.extended_errcode_int db)
           (Sqlite3.errmsg db))
  ;;

  let check db ~operation rc =
    if Sqlite3.Rc.is_success rc then Ok () else Error (failure db ~operation rc)
  ;;

  let caught ~operation act =
    match act () with
    | answer -> answer
    | exception (Sqlite3.Error detail | Sqlite3.SqliteError detail) ->
      Error (E.sqlite ~operation ~detail)
  ;;

  let exec db ~operation sql =
    caught ~operation (fun () -> check db ~operation (Sqlite3.exec db sql))
  ;;

  let prepare db ~operation sql = caught ~operation (fun () -> Ok (Sqlite3.prepare db sql))

  let with_statement db ~operation sql body =
    let* stmt = prepare db ~operation sql in
    Fun.protect
      ~finally:(fun () -> finalize stmt)
      (fun () -> caught ~operation (fun () -> body stmt))
  ;;

  let bind db ~operation stmt values =
    check db ~operation (Sqlite3.bind_values stmt values)
  ;;

  let finish db ~operation stmt =
    match step stmt with
    | Done -> Ok ()
    | Row -> Error (failure db ~operation Sqlite3.Rc.ROW)
    | Failed rc -> Error (failure db ~operation rc)
  ;;

  let bound db ~operation sql values body =
    with_statement db ~operation sql (fun stmt ->
      let* () = bind db ~operation stmt values in
      body stmt)
  ;;

  let run db ~operation sql values = bound db ~operation sql values (finish db ~operation)

  (* Reset repeats the code of a failed step, which [finish] has reported. *)
  let run_prepared db ~operation stmt values =
    let answer =
      let* () = bind db ~operation stmt values in
      finish db ~operation stmt
    in
    ignore (Sqlite3.reset stmt : Sqlite3.Rc.t);
    answer
  ;;

  let run_each db ~operation sql each =
    with_statement db ~operation sql (fun stmt ->
      let rec next each =
        match Seq.uncons each with
        | None -> Ok ()
        | Some (values, rest) ->
          let* () = run_prepared db ~operation stmt values in
          next rest
      in
      next each)
  ;;

  let fold db ~operation sql values ~init read =
    bound db ~operation sql values (fun stmt ->
      let rec next acc =
        match step stmt with
        | Done -> Ok acc
        | Failed rc -> Error (failure db ~operation rc)
        | Row ->
          let* acc = read acc stmt in
          next acc
      in
      next init)
  ;;

  let rows db ~operation sql values read =
    let+ found =
      fold db ~operation sql values ~init:[] (fun found stmt ->
        let+ row = read stmt in
        row :: found)
    in
    List.rev found
  ;;

  let first db ~operation sql values read =
    bound db ~operation sql values (fun stmt ->
      match step stmt with
      | Done -> Ok None
      | Failed rc -> Error (failure db ~operation rc)
      | Row -> Result.map Option.some (read stmt))
  ;;

  let int64 db ~operation sql =
    let* found = first db ~operation sql [] (fun stmt -> Ok (Sqlite3.column_int64 stmt 0)) in
    Option.to_result found ~none:(E.sqlite ~operation ~detail:"the query gave no row")
  ;;

  let table_exists db name =
    let+ found =
      first db ~operation:"look for a table"
        "SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = ?1"
        [ Sqlite3.Data.TEXT name ]
        (fun (_ : Sqlite3.stmt) -> Ok ())
    in
    Option.is_some found
  ;;

  let begin_sql = function
    | Read -> "BEGIN"
    | Write -> "BEGIN IMMEDIATE"
  ;;

  let transaction db kind body =
    let* () = exec db ~operation:"begin transaction" (begin_sql kind) in
    let roll_back () =
      ignore (exec db ~operation:"roll back transaction" "ROLLBACK" : (unit, E.t) result)
    in
    let body_and_commit () =
      let* value = body () in
      let+ () = exec db ~operation:"commit transaction" "COMMIT" in
      value
    in
    match body_and_commit () with
    | Ok _ as committed -> committed
    | Error _ as failed ->
      roll_back ();
      failed
    | exception exn ->
      let backtrace = Printexc.get_raw_backtrace () in
      roll_back ();
      Printexc.raise_with_backtrace exn backtrace
  ;;
end

module Text = Make (struct
    type t = string

    let sqlite ~operation ~detail = operation ^ ": " ^ detail
  end)
